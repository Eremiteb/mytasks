"""Поиск дубликатов MP3 по звуковой части.

Сравниваются только аудиоданные: ID3v2 (в том числе несколько подряд и с футером), ID3v1,
APEv2 и Lyrics3v2 в расчёт не входят, имя файла тоже. Из каждой группы одинаковых файлов
один оставляется, остальные переносятся в карантин (не удаляются).
"""

from __future__ import annotations

import argparse
import errno
import hashlib
import json
import os
import shutil
import sqlite3
import struct
import sys
import tempfile
import unicodedata
from collections import defaultdict
from contextlib import closing
from dataclasses import dataclass
from datetime import datetime
from pathlib import Path

from mutagen import MutagenError
from mutagen.id3 import ID3, ID3NoHeaderError

PROJECT_ROOT = Path(__file__).resolve().parent.parent
DEFAULT_CACHE = PROJECT_ROOT / "state" / "music_dedup_cache.sqlite"
DEFAULT_REPORT_DIR = PROJECT_ROOT / "state"

CLOUD_DIRNAME = "_cloud"
QUARANTINE_SUBDIR = "duplicate"
HASH_BLOCK_SIZE = 1024 * 1024
MIB = 1024 * 1024

ID3V2_HEADER_SIZE = 10
ID3V2_FOOTER_SIZE = 10
ID3V2_FOOTER_FLAG = 0x10
ID3V1_SIZE = 128
APE_FOOTER_SIZE = 32
APE_PREAMBLE = b"APETAGEX"
APE_HEADER_FLAG = 0x80000000
LYRICS_END = b"LYRICS200"
LYRICS_SIZE_DIGITS = 6
LYRICS_TAIL_SIZE = LYRICS_SIZE_DIGITS + len(LYRICS_END)

CACHE_SCHEMA = (
    "CREATE TABLE IF NOT EXISTS files ("
    "path TEXT PRIMARY KEY, size INTEGER, mtime_ns INTEGER, audio_hash TEXT)"
)
CACHE_UPSERT = (
    "INSERT INTO files (path, size, mtime_ns, audio_hash) VALUES (?, ?, ?, ?) "
    "ON CONFLICT(path) DO UPDATE SET size = excluded.size, "
    "mtime_ns = excluded.mtime_ns, audio_hash = excluded.audio_hash"
)
CACHE_DELETE = "DELETE FROM files WHERE path = ?"


@dataclass(frozen=True)
class AudioFile:
    """Файл библиотеки с хешем звуковой части и параметрами, по которым его сверяют."""

    path: Path
    rel: str
    size: int
    mtime_ns: int
    audio_hash: str


@dataclass(frozen=True)
class PlannedMove:
    """Перенос лишней копии в карантин; `keep` — файл, который остаётся на месте."""

    source: AudioFile
    keep: AudioFile
    dst: Path


@dataclass(frozen=True)
class DuplicateGroup:
    audio_hash: str
    keep: AudioFile
    moves: tuple[PlannedMove, ...]
    # Копии в альбомах другого исполнителя/альбома: оставлены на месте, а не перенесены.
    kept_in_albums: tuple[AudioFile, ...]


@dataclass(frozen=True)
class TagInfo:
    score: int
    artist: str | None


@dataclass(frozen=True)
class ScanResult:
    files: list[AudioFile]
    scanned: int
    hashed: int
    cached: int


@dataclass(frozen=True)
class Options:
    root: Path
    quarantine: Path
    cache: Path
    report_dir: Path
    dry_run: bool


def _syncsafe(raw: bytes) -> int:
    """Целое из байтов syncsafe: в каждом байте используются только младшие 7 бит."""
    value = 0
    for byte in raw:
        value = (value << 7) | (byte & 0x7F)
    return value


def _read_at(handle, offset: int, length: int) -> bytes:
    handle.seek(offset)
    return handle.read(length)


def _skip_id3v2(handle, size: int) -> int:
    """Возвращает смещение после всех ID3v2 в начале файла (их может быть несколько подряд)."""
    start = 0
    while start + ID3V2_HEADER_SIZE <= size:
        header = _read_at(handle, start, ID3V2_HEADER_SIZE)
        if header[:3] != b"ID3":
            break
        tag_size = _syncsafe(header[6:10])
        footer = ID3V2_FOOTER_SIZE if header[5] & ID3V2_FOOTER_FLAG else 0
        start += ID3V2_HEADER_SIZE + tag_size + footer
    return start


def _ape_cut(footer: bytes) -> int:
    """Сколько байт занимает APEv2-тег по его футеру; 0, если футера нет."""
    if footer[:8] != APE_PREAMBLE:
        return 0
    tag_size = struct.unpack_from("<I", footer, 12)[0]
    flags = struct.unpack_from("<I", footer, 20)[0]
    return tag_size + (APE_FOOTER_SIZE if flags & APE_HEADER_FLAG else 0)


def _lyrics_cut(handle, end: int) -> int:
    """Сколько байт занимает Lyrics3v2 в конце файла; 0, если его нет."""
    tail = _read_at(handle, end - LYRICS_TAIL_SIZE, LYRICS_TAIL_SIZE)
    if tail[LYRICS_SIZE_DIGITS:] != LYRICS_END:
        return 0
    digits = tail[:LYRICS_SIZE_DIGITS]
    if not digits.isdigit():
        return 0
    return int(digits) + LYRICS_TAIL_SIZE


def _trailing_cut(handle, end: int, start: int) -> int:
    """Размер одного тега в конце файла (ID3v1, APEv2 или Lyrics3v2); 0, если тега нет."""
    if end - ID3V1_SIZE >= start and _read_at(handle, end - ID3V1_SIZE, 3) == b"TAG":
        return ID3V1_SIZE
    if end - APE_FOOTER_SIZE >= start:
        cut = _ape_cut(_read_at(handle, end - APE_FOOTER_SIZE, APE_FOOTER_SIZE))
        if cut:
            return cut
    if end - LYRICS_TAIL_SIZE >= start:
        cut = _lyrics_cut(handle, end)
        if cut:
            return cut
    return 0


def _strip_trailing_tags(handle, size: int, start: int) -> int:
    """Снимает теги с конца файла по одному, пока есть что снимать; возвращает конец звука."""
    end = size
    while True:
        cut = _trailing_cut(handle, end, start)
        if cut == 0:
            return end
        if end - cut < start:
            raise ValueError("повреждённый тег в конце файла")
        end -= cut


def audio_range(path: Path) -> tuple[int, int]:
    """Границы звуковых данных (start, end) без тегов. Бросает ValueError, если звука нет."""
    with path.open("rb") as handle:
        size = handle.seek(0, os.SEEK_END)
        start = _skip_id3v2(handle, size)
        end = _strip_trailing_tags(handle, size, start)
    if end <= start:
        raise ValueError("нет звуковых данных")
    return start, end


def audio_hash(path: Path) -> str:
    """SHA-256 звуковой части файла; читается блоками, весь файл в память не загружается."""
    start, end = audio_range(path)
    digest = hashlib.sha256()
    remaining = end - start
    with path.open("rb") as handle:
        handle.seek(start)
        while remaining > 0:
            chunk = handle.read(min(HASH_BLOCK_SIZE, remaining))
            if not chunk:
                raise OSError("файл стал короче во время чтения")
            digest.update(chunk)
            remaining -= len(chunk)
    return digest.hexdigest()


def _has_text(tags: ID3, key: str) -> bool:
    return any(str(frame).strip() for frame in tags.getall(key))


def tag_info(path: Path) -> TagInfo:
    """Число заполненных полей (исполнитель, название, альбом, трек, год, обложка) и исполнитель.

    Ошибка чтения ID3 даёт пустой результат: файл не выигрывает выбор, но работа не прерывается.
    """
    try:
        tags = ID3(path)
    except ID3NoHeaderError:
        return TagInfo(score=0, artist=None)
    except (MutagenError, OSError):
        return TagInfo(score=0, artist=None)
    score = sum(1 for key in ("TPE1", "TIT2", "TALB", "TRCK") if _has_text(tags, key))
    if _has_text(tags, "TDRC") or _has_text(tags, "TYER"):
        score += 1
    if any(getattr(frame, "data", None) for frame in tags.getall("APIC")):
        score += 1
    artist = next((text for text in (str(frame).strip() for frame in tags.getall("TPE1")) if text), None)
    return TagInfo(score=score, artist=artist)


def _normalize_name(text: str) -> str:
    """Сравнение имён без регистра, Unicode-форм и разделителей: «Вася & Петя» == «васяпетя»."""
    folded = unicodedata.normalize("NFKC", text).casefold()
    return "".join(char for char in folded if char.isalnum())


def _folder_matches(rel: str, artist: str | None) -> bool:
    """Верхняя папка библиотеки совпадает с исполнителем из тега; файл в корне root — нет."""
    parts = rel.split("/")
    if len(parts) < 2 or not artist:
        return False
    folder = _normalize_name(parts[0])
    tag = _normalize_name(artist)
    # Вхождение покрывает и равенство: папка «Вася» должна совпасть с тегом «Вася, Петя».
    return bool(folder) and folder in tag


def _in_album(rel: str) -> bool:
    """Файл в альбоме: путь исполнитель/альбом/файл, то есть не меньше трёх частей."""
    return len(rel.split("/")) >= 3


def _album_conflict(item: AudioFile, keep: AudioFile) -> bool:
    """Копия и оставляемый файл лежат в разных альбомах — перенос запрещён (сборники, переиздания)."""
    return (
        _in_album(item.rel)
        and _in_album(keep.rel)
        and item.rel.rsplit("/", 1)[0] != keep.rel.rsplit("/", 1)[0]
    )


def iter_mp3_files(root: Path) -> list[Path]:
    """Все .mp3 под root; скрытые каталоги и симлинки пропускаются."""
    found: list[Path] = []
    for dirpath, dirnames, filenames in os.walk(root, followlinks=False):
        base = Path(dirpath)
        dirnames[:] = [name for name in dirnames if not name.startswith(".") and not (base / name).is_symlink()]
        for name in filenames:
            path = base / name
            if path.suffix.lower() != ".mp3" or path.is_symlink():
                continue
            found.append(path)
    return sorted(found)


def open_cache(cache_path: Path) -> sqlite3.Connection:
    cache_path.parent.mkdir(parents=True, exist_ok=True)
    conn = sqlite3.connect(cache_path)
    conn.execute(CACHE_SCHEMA)
    return conn


def _load_cache(conn: sqlite3.Connection) -> dict[str, tuple[int, int, str]]:
    rows = conn.execute("SELECT path, size, mtime_ns, audio_hash FROM files").fetchall()
    return {path: (size, mtime_ns, digest) for path, size, mtime_ns, digest in rows}


def _error(path: Path, exc: Exception) -> dict[str, str]:
    return {"path": str(path), "error": str(exc)}


def scan_library(root: Path, conn: sqlite3.Connection, errors: list[dict[str, str]]) -> ScanResult:
    """Считает хеши файлов; для неизменившихся (размер и mtime) берёт их из кэша."""
    cached_rows = _load_cache(conn)
    found = iter_mp3_files(root)
    files: list[AudioFile] = []
    hashed = 0
    cached = 0
    for path in found:
        try:
            st = path.stat()
        except OSError as exc:
            errors.append(_error(path, exc))
            continue
        key = str(path)
        row = cached_rows.get(key)
        if row is not None and row[0] == st.st_size and row[1] == st.st_mtime_ns:
            digest = row[2]
            cached += 1
        else:
            try:
                digest = audio_hash(path)
            except (OSError, ValueError) as exc:
                errors.append(_error(path, exc))
                continue
            conn.execute(CACHE_UPSERT, (key, st.st_size, st.st_mtime_ns, digest))
            hashed += 1
        files.append(AudioFile(path, path.relative_to(root).as_posix(), st.st_size, st.st_mtime_ns, digest))

    found_keys = {str(path) for path in found}
    conn.executemany(CACHE_DELETE, [(key,) for key in cached_rows if key not in found_keys])
    conn.commit()
    return ScanResult(files=files, scanned=len(found), hashed=hashed, cached=cached)


def _cached_tag_info(item: AudioFile, infos: dict[Path, TagInfo]) -> TagInfo:
    """ID3 читается один раз на файл за время планирования."""
    info = infos.get(item.path)
    if info is None:
        info = tag_info(item.path)
        infos[item.path] = info
    return info


def _keeper_key(item: AudioFile, infos: dict[Path, TagInfo]) -> tuple[bool, bool, int, int, int, int, str]:
    """Меньший ключ — файл, который остаётся.

    Порядок: не в _cloud; папка совпадает с исполнителем; больше тегов; меньше «_» в имени
    (версия с «Feat._Dan_» проигрывает «ft Dan»); старше; короче путь.
    """
    info = _cached_tag_info(item, infos)
    in_cloud = item.rel.startswith(f"{CLOUD_DIRNAME}/")
    underscores = Path(item.rel).name.count("_")
    return (
        in_cloud,
        not _folder_matches(item.rel, info.artist),
        -info.score,
        underscores,
        item.mtime_ns,
        len(item.rel),
        item.rel,
    )


def _quarantine_destination(quarantine: Path, rel: str, reserved: set[Path]) -> Path:
    """Путь в карантине вида duplicate/<rel>; при занятом имени — «имя (1).mp3», «имя (2).mp3»…"""
    base = quarantine / QUARANTINE_SUBDIR / rel
    dst = base
    counter = 1
    while dst in reserved or dst.exists():
        dst = base.with_name(f"{base.stem} ({counter}){base.suffix}")
        counter += 1
    if not dst.resolve().is_relative_to(quarantine.resolve()):
        raise ValueError(f"назначение вне карантина: {dst}")
    reserved.add(dst)
    return dst


def plan_duplicates(files: list[AudioFile], quarantine: Path) -> list[DuplicateGroup]:
    """Группы файлов с одинаковым хешем звука и план переносов для каждой группы."""
    by_hash: dict[str, list[AudioFile]] = defaultdict(list)
    for item in files:
        by_hash[item.audio_hash].append(item)

    infos: dict[Path, TagInfo] = {}
    reserved: set[Path] = set()
    groups: list[DuplicateGroup] = []
    for digest in sorted(by_hash):
        members = sorted(by_hash[digest], key=lambda item: item.rel)
        if len(members) < 2:
            continue
        keep = min(members, key=lambda item: _keeper_key(item, infos))
        moves: list[PlannedMove] = []
        kept_in_albums: list[AudioFile] = []
        for item in members:
            if item is keep:
                continue
            if _album_conflict(item, keep):
                kept_in_albums.append(item)
                continue
            moves.append(
                PlannedMove(source=item, keep=keep, dst=_quarantine_destination(quarantine, item.rel, reserved))
            )
        groups.append(
            DuplicateGroup(
                audio_hash=digest,
                keep=keep,
                moves=tuple(moves),
                kept_in_albums=tuple(kept_in_albums),
            )
        )
    return groups


def _ensure_unchanged(item: AudioFile) -> None:
    """Файл не должен измениться с момента сканирования: иначе хеш уже не соответствует содержимому."""
    if not item.path.exists():
        raise ValueError("файл исчез после сканирования")
    st = item.path.stat()
    if st.st_size != item.size or st.st_mtime_ns != item.mtime_ns:
        raise ValueError("файл изменился после сканирования")


def _move_file(src: Path, dst: Path) -> None:
    dst.parent.mkdir(parents=True, exist_ok=True)
    try:
        os.rename(src, dst)
    except OSError as exc:
        if exc.errno != errno.EXDEV:
            raise
        # Карантин на другой файловой системе: rename невозможен, копируем и удаляем.
        shutil.move(str(src), str(dst))


def _remove_empty_dirs(start: Path, root: Path) -> None:
    """Удаляет опустевшие каталоги от start вверх, не выходя за root; непустой каталог — стоп."""
    current = start
    while current != root and current.is_relative_to(root):
        try:
            current.rmdir()
        except OSError:
            return
        current = current.parent


def execute_move(move: PlannedMove, root: Path) -> None:
    _ensure_unchanged(move.source)
    if not move.keep.path.exists():
        raise ValueError("оставляемый файл не найден")
    if move.dst.exists():
        raise ValueError("место назначения уже занято")
    _move_file(move.source.path, move.dst)
    _remove_empty_dirs(move.source.path.parent, root)


def write_report(report_dir: Path, payload: dict[str, object], started: datetime) -> Path:
    """Атомарная запись JSON-отчёта: временный файл в том же каталоге и os.replace."""
    report_dir.mkdir(parents=True, exist_ok=True)
    target = report_dir / f"music_dedup-{started.strftime('%Y-%m-%d-%H-%M-%S')}.json"
    with tempfile.NamedTemporaryFile(
        "w", encoding="utf-8", dir=report_dir, prefix=".music_dedup-", suffix=".tmp", delete=False
    ) as tmp:
        tmp_path = Path(tmp.name)
        try:
            json.dump(payload, tmp, ensure_ascii=False, indent=2)
            tmp.write("\n")
        except Exception:
            tmp.close()
            tmp_path.unlink(missing_ok=True)
            raise
    try:
        os.replace(tmp_path, target)
    except Exception:
        tmp_path.unlink(missing_ok=True)
        raise
    return target


def _mib(value: int) -> str:
    return f"{value / MIB:.1f}"


def run(options: Options) -> int:
    started = datetime.now()
    errors: list[dict[str, str]] = []

    with closing(open_cache(options.cache)) as conn:
        scan = scan_library(options.root, conn, errors)
    groups = plan_duplicates(scan.files, options.quarantine)
    planned = [move for group in groups for move in group.moves]

    moved: list[PlannedMove] = []
    for move in planned:
        if options.dry_run:
            print(f"[dry-run] будет: перенос {move.source.path} -> {move.dst} (оставлен {move.keep.path})")
            continue
        try:
            execute_move(move, options.root)
        except (OSError, ValueError) as exc:
            errors.append(_error(move.source.path, exc))
            print(f"ошибка: {move.source.path}: {exc}", file=sys.stderr)
            continue
        moved.append(move)
        print(f"перенос {move.source.path} -> {move.dst} (оставлен {move.keep.path})")

    finished = datetime.now()
    payload: dict[str, object] = {
        "dry_run": options.dry_run,
        "root": str(options.root),
        "quarantine": str(options.quarantine),
        "started": started.isoformat(timespec="seconds"),
        "finished": finished.isoformat(timespec="seconds"),
        "scanned": scan.scanned,
        "hashed": scan.hashed,
        "cached": scan.cached,
        "errors": errors,
        "groups": [
            {
                "hash": group.audio_hash,
                "keep": str(group.keep.path),
                "moves": [
                    {"src": str(move.source.path), "dst": str(move.dst), "size": move.source.size}
                    for move in group.moves
                ],
                "kept_in_albums": [str(item.path) for item in group.kept_in_albums],
            }
            for group in groups
        ],
        "moved": len(moved),
        "moved_bytes": sum(move.source.size for move in moved),
    }
    # Шаг идёт каждую ночь: отчёт без переносов и ошибок не пишем, иначе state/ копит по файлу
    # в сутки (группы только с kept_in_albums остаются навсегда).
    report_path = write_report(options.report_dir, payload, started) if planned or errors else None

    planned_bytes = sum(move.source.size for move in planned)
    moved_bytes = sum(move.source.size for move in moved)
    if options.dry_run:
        action = f"к переносу {len(planned)} ({_mib(planned_bytes)} МиБ)"
    else:
        action = f"перенесено {len(moved)} ({_mib(moved_bytes)} МиБ)"
    kept_total = sum(len(group.kept_in_albums) for group in groups)
    kept_note = f", оставлено в альбомах {kept_total}" if kept_total else ""
    errors_note = f", ошибок {len(errors)}" if errors else ""
    print(
        f"Итог дубликатов: файлов {scan.scanned} (новых хешей {scan.hashed}), "
        f"групп {len(groups)}, {action}{kept_note}{errors_note}"
    )
    if report_path is not None:
        print(f"Отчёт: {report_path}")
    return 0


def validate_paths(root: Path, quarantine: Path) -> str | None:
    """Текст ошибки для недопустимой пары путей или None, если пара корректна."""
    if not root.exists():
        return f"каталог библиотеки не найден: {root}"
    if not root.is_dir():
        return f"--root не является каталогом: {root}"
    if quarantine == root or quarantine.is_relative_to(root) or root.is_relative_to(quarantine):
        return "карантин не может совпадать с корнем библиотеки, лежать внутри него или содержать его"
    return None


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description="Поиск дубликатов MP3 по звуковой части; лишние копии переносятся в карантин."
    )
    parser.add_argument("--root", required=True, help="корень музыкальной библиотеки")
    parser.add_argument("--quarantine", required=True, help="каталог карантина (не внутри корня и не выше)")
    parser.add_argument("--cache", type=Path, default=DEFAULT_CACHE, help="файл кэша хешей (SQLite)")
    parser.add_argument("--report-dir", type=Path, default=DEFAULT_REPORT_DIR, help="каталог для JSON-отчёта")
    parser.add_argument("-n", "--dry-run", action="store_true", help="только показать план, ничего не переносить")
    return parser


def main(argv: list[str] | None = None) -> int:
    args = build_parser().parse_args(argv)
    root = Path(args.root).expanduser().resolve()
    quarantine = Path(args.quarantine).expanduser().resolve()
    problem = validate_paths(root, quarantine)
    if problem:
        print(f"Ошибка: {problem}", file=sys.stderr)
        return 2
    options = Options(
        root=root,
        quarantine=quarantine,
        cache=args.cache.expanduser().resolve(),
        report_dir=args.report_dir.expanduser().resolve(),
        dry_run=args.dry_run,
    )
    return run(options)


if __name__ == "__main__":
    sys.exit(main())
