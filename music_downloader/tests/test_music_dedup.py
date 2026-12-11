import hashlib
import importlib.util
import json
import os
import sqlite3
import struct
import sys
from contextlib import closing
from pathlib import Path

import pytest
from mutagen.id3 import ID3, TALB, TIT2, TPE1, TRCK

MODULE_PATH = Path(__file__).resolve().parents[1] / "music_dedup.py"
SPEC = importlib.util.spec_from_file_location("music_dedup", MODULE_PATH)
assert SPEC is not None and SPEC.loader is not None
music_dedup = importlib.util.module_from_spec(SPEC)
# Регистрация до exec_module: dataclass с `from __future__ import annotations` ищет модуль в sys.modules.
sys.modules[SPEC.name] = music_dedup
SPEC.loader.exec_module(music_dedup)

SEC = 10**9


def _audio(seed: int, size: int = 3000) -> bytes:
    """Синтетический «MP3»: фиксированный заголовок кадра и детерминированные байты."""
    return b"\xff\xfb\x90\x00" + bytes((i * 31 + seed) % 256 for i in range(size))


def _syncsafe_bytes(value: int) -> bytes:
    return bytes((value >> shift) & 0x7F for shift in (21, 14, 7, 0))


def _raw_id3v2(body: bytes, footer: bool = False) -> bytes:
    flags = 0x10 if footer else 0
    head = b"ID3\x04\x00" + bytes([flags]) + _syncsafe_bytes(len(body))
    tail = b"3DI\x04\x00" + bytes([flags]) + _syncsafe_bytes(len(body)) if footer else b""
    return head + body + tail


def _id3v1() -> bytes:
    return b"TAG" + b"Title".ljust(125, b"\0")


def _ape(with_header: bool) -> bytes:
    item = struct.pack("<II", 4, 0) + b"Test\0" + b"data"
    tag_size = len(item) + 32
    footer_flags = 0x80000000 if with_header else 0
    footer = struct.pack("<8sIIII8s", b"APETAGEX", 2000, tag_size, 1, footer_flags, b"\0" * 8)
    header = struct.pack("<8sIIII8s", b"APETAGEX", 2000, tag_size, 1, 0xA0000000, b"\0" * 8) if with_header else b""
    return header + item + footer


def _lyrics3(body: bytes = b"LYRICSBEGIN some lyrics") -> bytes:
    return body + b"%06d" % len(body) + b"LYRICS200"


def _write(path: Path, data: bytes, mtime_s: int | None = None) -> Path:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(data)
    if mtime_s is not None:
        os.utime(path, ns=(mtime_s * SEC, mtime_s * SEC))
    return path


def _write_tags(
    path: Path,
    artist: str | None = None,
    title: str | None = None,
    album: str | None = None,
    track: str | None = None,
) -> None:
    """Добавляет к файлу ID3v2 через mutagen только переданные поля."""
    tags = ID3()
    if artist is not None:
        tags.add(TPE1(encoding=3, text=[artist]))
    if title is not None:
        tags.add(TIT2(encoding=3, text=[title]))
    if album is not None:
        tags.add(TALB(encoding=3, text=[album]))
    if track is not None:
        tags.add(TRCK(encoding=3, text=[track]))
    tags.save(path)


def _set_mtime(path: Path, seconds: int) -> None:
    os.utime(path, ns=(seconds * SEC, seconds * SEC))


def _args(root: Path, quarantine: Path, tmp_path: Path, *extra: str) -> list[str]:
    return [
        "--root",
        str(root),
        "--quarantine",
        str(quarantine),
        "--cache",
        str(tmp_path / "cache" / "dedup.sqlite"),
        "--report-dir",
        str(tmp_path / "reports"),
        *extra,
    ]


def _load_report(tmp_path: Path) -> dict:
    reports = sorted((tmp_path / "reports").glob("music_dedup-*.json"))
    assert reports, "отчёт не создан"
    return json.loads(reports[-1].read_text(encoding="utf-8"))


def test_audio_hash_ignores_tags_and_matches_plain_sha256(tmp_path: Path) -> None:
    audio = _audio(1)
    plain = _write(tmp_path / "plain.mp3", audio)
    assert music_dedup.audio_hash(plain) == hashlib.sha256(audio).hexdigest()

    v2 = _write(tmp_path / "v2.mp3", _raw_id3v2(b"\x00" * 40) + audio)
    v1 = _write(tmp_path / "v1.mp3", audio + _id3v1())
    ape = _write(tmp_path / "ape.mp3", audio + _ape(with_header=False))
    ape_header = _write(tmp_path / "ape_header.mp3", audio + _ape(with_header=True))
    mutagen_file = _write(tmp_path / "mutagen.mp3", audio)
    _write_tags(mutagen_file, artist="Artist", title="Song", album="Album", track="1")
    mutagen_file.write_bytes(mutagen_file.read_bytes() + _id3v1() + _ape(with_header=False))

    expected = music_dedup.audio_hash(plain)
    for path in (v2, v1, ape, ape_header, mutagen_file):
        assert music_dedup.audio_hash(path) == expected, path.name


def test_different_audio_gives_different_hash(tmp_path: Path) -> None:
    first = _write(tmp_path / "a.mp3", _audio(1))
    second = _write(tmp_path / "b.mp3", _audio(2))
    assert music_dedup.audio_hash(first) != music_dedup.audio_hash(second)


def test_hash_reads_in_blocks_with_same_result(tmp_path: Path, monkeypatch) -> None:
    audio = _audio(3, size=5000)
    path = _write(tmp_path / "blocks.mp3", _raw_id3v2(b"\x01" * 20) + audio)
    monkeypatch.setattr(music_dedup, "HASH_BLOCK_SIZE", 97)
    assert music_dedup.audio_hash(path) == hashlib.sha256(audio).hexdigest()


def test_id3v2_footer_and_two_tags_in_a_row_are_skipped(tmp_path: Path) -> None:
    audio = _audio(4)
    tag_footer = _raw_id3v2(b"\x00" * 30, footer=True)
    tag_second = _raw_id3v2(b"\x02" * 12)
    path = _write(tmp_path / "tags.mp3", tag_footer + tag_second + audio)
    start, end = music_dedup.audio_range(path)
    assert start == len(tag_footer) + len(tag_second)
    assert end == start + len(audio)
    assert music_dedup.audio_hash(path) == hashlib.sha256(audio).hexdigest()


def test_lyrics3_tail_is_skipped(tmp_path: Path) -> None:
    audio = _audio(5)
    path = _write(tmp_path / "lyrics.mp3", audio + _lyrics3())
    assert music_dedup.audio_range(path) == (0, len(audio))
    assert music_dedup.audio_hash(path) == hashlib.sha256(audio).hexdigest()


def test_tags_only_file_raises_value_error(tmp_path: Path) -> None:
    path = _write(tmp_path / "tags_only.mp3", _raw_id3v2(b"\x00" * 20))
    with pytest.raises(ValueError, match="нет звуковых данных"):
        music_dedup.audio_hash(path)


def test_tags_only_file_goes_to_errors_and_work_continues(tmp_path: Path) -> None:
    root = tmp_path / "lib"
    quarantine = tmp_path / "quarantine"
    _write(root / "tags_only.mp3", _raw_id3v2(b"\x00" * 20))
    _write(root / "a" / "x.mp3", _audio(6))
    _write(root / "b" / "x.mp3", _audio(6))

    assert music_dedup.main(_args(root, quarantine, tmp_path, "-n")) == 0

    report = _load_report(tmp_path)
    assert [item["path"] for item in report["errors"]] == [str(root / "tags_only.mp3")]
    assert len(report["groups"]) == 1


def test_dry_run_changes_nothing_and_reports_plan(tmp_path: Path) -> None:
    root = tmp_path / "lib"
    quarantine = tmp_path / "quarantine"
    keep = _write(root / "a" / "song.mp3", _audio(7), mtime_s=1_000)
    dup = _write(root / "b" / "song.mp3", _audio(7), mtime_s=2_000)
    before = dup.read_bytes()

    assert music_dedup.main(_args(root, quarantine, tmp_path, "--dry-run")) == 0

    assert dup.read_bytes() == before
    assert keep.exists()
    assert not quarantine.exists()
    report = _load_report(tmp_path)
    assert report["dry_run"] is True
    assert report["moved"] == 0
    assert len(report["groups"]) == 1
    group = report["groups"][0]
    assert group["keep"] == str(keep)
    assert [move["src"] for move in group["moves"]] == [str(dup)]
    assert group["moves"][0]["dst"] == str(quarantine / "duplicate" / "b" / "song.mp3")


def test_real_run_moves_copy_and_removes_empty_dir(tmp_path: Path) -> None:
    root = tmp_path / "lib"
    quarantine = tmp_path / "quarantine"
    keep = _write(root / "a" / "song.mp3", _audio(8), mtime_s=1_000)
    dup = _write(root / "b" / "song.mp3", _audio(8), mtime_s=2_000)
    dup_bytes = dup.read_bytes()

    assert music_dedup.main(_args(root, quarantine, tmp_path)) == 0

    assert keep.exists()
    assert not (root / "b").exists()
    assert root.is_dir()
    moved = quarantine / "duplicate" / "b" / "song.mp3"
    assert moved.read_bytes() == dup_bytes
    report = _load_report(tmp_path)
    assert report["moved"] == 1
    assert report["moved_bytes"] == len(dup_bytes)


def test_destination_collision_gets_numbered_name(tmp_path: Path) -> None:
    root = tmp_path / "lib"
    quarantine = tmp_path / "quarantine"
    _write(root / "a" / "x.mp3", _audio(9), mtime_s=1_000)
    _write(root / "b" / "x.mp3", _audio(9), mtime_s=2_000)
    _write(quarantine / "duplicate" / "b" / "x.mp3", b"occupied")

    assert music_dedup.main(_args(root, quarantine, tmp_path)) == 0

    assert (quarantine / "duplicate" / "b" / "x (1).mp3").read_bytes() == _audio(9)
    assert (quarantine / "duplicate" / "b" / "x.mp3").read_bytes() == b"occupied"


def test_file_changed_before_move_is_skipped(tmp_path: Path, monkeypatch) -> None:
    root = tmp_path / "lib"
    quarantine = tmp_path / "quarantine"
    keep = _write(root / "a" / "x.mp3", _audio(10), mtime_s=1_000)
    dup = _write(root / "b" / "x.mp3", _audio(10), mtime_s=2_000)

    original_plan = music_dedup.plan_duplicates

    def plan_then_modify(files, quarantine_dir):
        groups = original_plan(files, quarantine_dir)
        with dup.open("ab") as handle:
            handle.write(b"changed")
        return groups

    monkeypatch.setattr(music_dedup, "plan_duplicates", plan_then_modify)

    assert music_dedup.main(_args(root, quarantine, tmp_path)) == 0

    assert keep.exists()
    assert dup.exists()
    assert not (quarantine / "duplicate").exists()
    report = _load_report(tmp_path)
    assert report["moved"] == 0
    assert [item["path"] for item in report["errors"]] == [str(dup)]


def test_keeper_prefers_file_outside_cloud(tmp_path: Path) -> None:
    root = tmp_path / "lib"
    cloud = _write(root / "_cloud" / "x.mp3", _audio(11), mtime_s=1_000)
    plain = _write(root / "x.mp3", _audio(11), mtime_s=2_000)

    assert music_dedup.main(_args(root, tmp_path / "q", tmp_path, "-n")) == 0

    group = _load_report(tmp_path)["groups"][0]
    assert group["keep"] == str(plain)
    assert [move["src"] for move in group["moves"]] == [str(cloud)]


def test_keeper_prefers_more_tags(tmp_path: Path) -> None:
    root = tmp_path / "lib"
    audio = _audio(12)
    tagged = _write(root / "tagged.mp3", audio)
    _write_tags(tagged, artist="Artist", title="Song", album="Album", track="1")
    _set_mtime(tagged, 2_000)
    plain = _write(root / "plain.mp3", audio, mtime_s=1_000)

    assert music_dedup.main(_args(root, tmp_path / "q", tmp_path, "-n")) == 0

    group = _load_report(tmp_path)["groups"][0]
    assert group["keep"] == str(tagged)
    assert [move["src"] for move in group["moves"]] == [str(plain)]


def test_keeper_prefers_older_when_tags_equal(tmp_path: Path) -> None:
    root = tmp_path / "lib"
    old = _write(root / "old.mp3", _audio(13), mtime_s=1_000)
    new = _write(root / "new.mp3", _audio(13), mtime_s=2_000)

    assert music_dedup.main(_args(root, tmp_path / "q", tmp_path, "-n")) == 0

    group = _load_report(tmp_path)["groups"][0]
    assert group["keep"] == str(old)
    assert [move["src"] for move in group["moves"]] == [str(new)]


def test_second_run_uses_cache_and_drops_removed_files(tmp_path: Path, monkeypatch) -> None:
    root = tmp_path / "lib"
    quarantine = tmp_path / "q"
    _write(root / "a.mp3", _audio(14))
    removed = _write(root / "b.mp3", _audio(15))
    cache = tmp_path / "cache" / "dedup.sqlite"

    calls: list[Path] = []
    original_hash = music_dedup.audio_hash

    def counting_hash(path: Path) -> str:
        calls.append(path)
        return original_hash(path)

    monkeypatch.setattr(music_dedup, "audio_hash", counting_hash)

    assert music_dedup.main(_args(root, quarantine, tmp_path, "-n")) == 0
    assert len(calls) == 2

    calls.clear()
    assert music_dedup.main(_args(root, quarantine, tmp_path, "-n")) == 0
    assert calls == []

    removed.unlink()
    assert music_dedup.main(_args(root, quarantine, tmp_path, "-n")) == 0
    with closing(sqlite3.connect(cache)) as conn:
        paths = [row[0] for row in conn.execute("SELECT path FROM files").fetchall()]
    assert paths == [str(root / "a.mp3")]


def test_quarantine_inside_root_returns_2(tmp_path: Path, capsys) -> None:
    root = tmp_path / "lib"
    root.mkdir()
    assert music_dedup.main(_args(root, root / "q", tmp_path, "-n")) == 2
    assert "карантин" in capsys.readouterr().err


def test_root_containing_quarantine_returns_2(tmp_path: Path, capsys) -> None:
    root = tmp_path / "lib"
    root.mkdir()
    assert music_dedup.main(_args(root, tmp_path, tmp_path, "-n")) == 2
    assert "карантин" in capsys.readouterr().err


def test_missing_root_returns_2(tmp_path: Path, capsys) -> None:
    assert music_dedup.main(_args(tmp_path / "absent", tmp_path / "q", tmp_path, "-n")) == 2
    assert "не найден" in capsys.readouterr().err


def test_folder_match_beats_more_tags(tmp_path: Path) -> None:
    root = tmp_path / "lib"
    audio = _audio(20)
    matching = _write(root / "Anna Grey" / "Anna Grey - Song.mp3", audio)
    _write_tags(matching, artist="Anna Grey")
    _set_mtime(matching, 2_000)
    other = _write(root / "Other" / "x.mp3", audio)
    _write_tags(other, artist="Anna Grey", title="Song", album="Album", track="1")
    _set_mtime(other, 1_000)

    assert music_dedup.main(_args(root, tmp_path / "q", tmp_path, "-n")) == 0

    group = _load_report(tmp_path)["groups"][0]
    assert group["keep"] == str(matching)
    assert [move["src"] for move in group["moves"]] == [str(other)]


def test_underscore_copy_loses_when_rest_is_equal(tmp_path: Path) -> None:
    root = tmp_path / "lib"
    audio = _audio(21)
    underscored = _write(root / "a_b.mp3", audio, mtime_s=1_000)
    plain = _write(root / "a b c.mp3", audio, mtime_s=1_000)

    assert music_dedup.main(_args(root, tmp_path / "q", tmp_path, "-n")) == 0

    group = _load_report(tmp_path)["groups"][0]
    assert group["keep"] == str(plain)
    assert [move["src"] for move in group["moves"]] == [str(underscored)]


def test_copies_in_different_albums_are_not_moved(tmp_path: Path, capsys) -> None:
    root = tmp_path / "lib"
    quarantine = tmp_path / "q"
    audio = _audio(22)
    first = _write(root / "Artist A" / "Album 1" / "x.mp3", audio, mtime_s=1_000)
    second = _write(root / "Artist A" / "Album 2" / "x.mp3", audio, mtime_s=2_000)

    assert music_dedup.main(_args(root, quarantine, tmp_path)) == 0

    assert first.exists()
    assert second.exists()
    assert not quarantine.exists()
    assert "оставлено в альбомах 1" in capsys.readouterr().out
    # Переносить нечего — отчёт не пишется, иначе он появлялся бы каждую ночь.
    assert not list((tmp_path / "reports").glob("music_dedup-*.json"))

    loose = _write(root / "Artist A" / "x.mp3", audio, mtime_s=3_000)
    assert music_dedup.main(_args(root, quarantine, tmp_path)) == 0

    group = _load_report(tmp_path)["groups"][0]
    assert group["keep"] == str(first)
    assert [move["src"] for move in group["moves"]] == [str(loose)]
    assert group["kept_in_albums"] == [str(second)]


def test_artist_root_copy_moved_when_keep_is_in_album(tmp_path: Path) -> None:
    root = tmp_path / "lib"
    quarantine = tmp_path / "q"
    audio = _audio(23)
    artist_copy = _write(root / "Artist A" / "x.mp3", audio, mtime_s=2_000)
    album_keep = _write(root / "Artist A" / "Album 1" / "x.mp3", audio, mtime_s=1_000)

    assert music_dedup.main(_args(root, quarantine, tmp_path)) == 0

    assert album_keep.exists()
    assert not artist_copy.exists()
    assert (quarantine / "duplicate" / "Artist A" / "x.mp3").read_bytes() == audio


def test_album_copy_moved_when_keep_is_in_root(tmp_path: Path) -> None:
    root = tmp_path / "lib"
    quarantine = tmp_path / "q"
    audio = _audio(24)
    root_keep = _write(root / "x.mp3", audio, mtime_s=1_000)
    album_copy = _write(root / "Artist A" / "Album 1" / "x.mp3", audio, mtime_s=2_000)

    assert music_dedup.main(_args(root, quarantine, tmp_path)) == 0

    assert root_keep.exists()
    assert not album_copy.exists()
    assert not (root / "Artist A").exists()
    assert (quarantine / "duplicate" / "Artist A" / "Album 1" / "x.mp3").read_bytes() == audio
