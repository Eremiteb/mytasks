#!/usr/bin/env python3
"""Делает одинаковые блоки двух файлов общими на диске (reflink: XFS, Btrfs). Содержимое файлов не меняется.

Блоки объединяет ядро (ioctl FIDEDUPERANGE): оно само сверяет байты под блокировкой и отказывает, если они различаются.
"""

from __future__ import annotations

import argparse
import errno
import fcntl
import os
import stat
import struct
import sys
import time
from pathlib import Path

FIDEDUPERANGE = 0xC0189436
RANGE_DIFFERS = 1
MAX_RANGE = 16 << 20  # больше ядро за один вызов не гарантирует
MIN_RANGE = 64 << 10  # мельче не делить: выигрыш мал, а файл дробится
PAGE = 4096
HEADER = struct.Struct("=QQHHI")
INFO = struct.Struct("=qQQiI")
PROGRESS_SECS = 20.0


def share(src: int, dst: int, offset: int, length: int) -> int:
    """Объединить диапазон, при различии делить его пополам до MIN_RANGE. Возвращает число общих байт."""
    done = 0
    while length:
        request = bytearray(HEADER.pack(offset, length, 1, 0, 0) + INFO.pack(dst, offset, 0, 0, 0))
        fcntl.ioctl(src, FIDEDUPERANGE, request)
        _, _, got, status, _ = INFO.unpack_from(request, HEADER.size)
        if status < 0:
            raise OSError(-status, os.strerror(-status))
        if status == RANGE_DIFFERS:
            if length <= MIN_RANGE:
                return done
            half = max(length // 2 // MIN_RANGE * MIN_RANGE, MIN_RANGE)
            return done + share(src, dst, offset, half) + share(src, dst, offset + half, length - half)
        if got == 0:
            return done
        done, offset, length = done + got, offset + got, length - got
    return done


def compare(src: int, dst: int, offset: int, length: int) -> int:
    """Сколько байт диапазона совпадает блоками по MIN_RANGE. Файлы только читаются."""
    left, right = os.pread(src, length, offset), os.pread(dst, length, offset)
    if left == right:
        return len(left)
    blocks = range(0, length, MIN_RANGE)
    return sum(len(left[i:i + MIN_RANGE]) for i in blocks if left[i:i + MIN_RANGE] == right[i:i + MIN_RANGE])


def run(source: Path, target: Path, dry_run: bool) -> tuple[int, int]:
    """Обойти файлы; возвращает (общих байт, проверено байт)."""
    with source.open("rb") as src, target.open("rb" if dry_run else "r+b") as dst:
        infos = [os.fstat(f.fileno()) for f in (src, dst)]
        if not all(stat.S_ISREG(i.st_mode) for i in infos):
            raise ValueError("нужны обычные файлы")
        if os.path.samestat(*infos):
            raise ValueError("это один и тот же файл")
        size = min(i.st_size for i in infos) // PAGE * PAGE
        total, start = 0, time.monotonic()
        shown = start
        for offset in range(0, size, MAX_RANGE):
            length = min(MAX_RANGE, size - offset)
            # Сначала чтение порции в кэш: сама сверка в ядре читает с диска по странице, 30 МБ/с.
            matched = compare(src.fileno(), dst.fileno(), offset, length)
            total += matched if dry_run or not matched else share(src.fileno(), dst.fileno(), offset, length)
            now = time.monotonic()
            if now - shown >= PROGRESS_SECS:
                shown, speed = now, (offset + MAX_RANGE) / (now - start)
                print(f"{offset * 100 // size}%, совпало {total / 1e9:.1f} ГБ, {speed / 1e6:.0f} МБ/с, "
                      f"осталось ~{(size - offset) / speed / 60:.0f} мин", flush=True)
    return total, size


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("-n", "--dry-run", action="store_true", help="только посчитать совпадающие блоки")
    parser.add_argument("source", type=Path, help="файл, чьи блоки останутся")
    parser.add_argument("target", type=Path, help="файл на том же разделе, который на них сошлётся")
    args = parser.parse_args()
    try:
        total, size = run(args.source, args.target, args.dry_run)
    except (OSError, ValueError) as exc:
        unsupported = isinstance(exc, OSError) and exc.errno in {errno.EOPNOTSUPP, errno.ENOTTY, errno.EXDEV, errno.EINVAL}
        hint = " (нужен один раздел XFS или Btrfs с reflink)" if unsupported else ""
        print(f"ошибка: {exc}{hint}", file=sys.stderr)
        return 1
    verb = "[dry-run] можно сделать общими" if args.dry_run else "общих блоков"
    print(f"{verb}: {total / 1e9:.2f} из {size / 1e9:.2f} ГБ")
    return 0


if __name__ == "__main__":
    sys.exit(main())
