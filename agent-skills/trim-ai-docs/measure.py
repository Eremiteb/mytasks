#!/usr/bin/env python3
"""Вес md-инструкций для ИИ (знаки × загрузки) и сверка потерь после сокращения. Файлы не меняет."""

from __future__ import annotations

import argparse
import json
import re
import sys
from collections import Counter
from collections.abc import Iterator
from pathlib import Path

# Эти файлы агент получает в начале каждой сессии, вызова инструмента в журнале нет.
ALWAYS_LOADED = {"CLAUDE.md", "AGENTS.md", "GEMINI.md", "MEMORY.md"}
SKILL_FILES = {"SKILL.md", "claude.SKILL.md"}
SKIP_DIRS = {".git", "node_modules", "graphify-out", "venv", "__pycache__"}
CODE = re.compile(r"`([^`\n]+)`")
FENCE = re.compile(r"^\s*```[^\n]*\n(.*?)^\s*```", re.DOTALL | re.MULTILINE)
NUMBER = re.compile(r"(?<![\w.])\d+(?:[.,:]\d+)*")
RULE_WORDS = re.compile(
    r"\b(не|нельзя|никогда|только|запрещ\w*|обязател\w*|всегда|never|must|only|always|not)\b", re.IGNORECASE)


def markdown_files(paths: list[Path]) -> list[Path]:
    found: dict[Path, None] = {}
    for path in paths:
        if path.is_dir():
            for item in sorted(path.rglob("*.md")):
                if not SKIP_DIRS.intersection(item.parts):
                    found[item.resolve()] = None
        elif path.is_file():
            found[path.resolve()] = None
        else:
            raise FileNotFoundError(f"нет файла или каталога: {path}")
    return list(found)


def tool_calls(journal: Path) -> Iterator[tuple[str, dict[str, object]]]:
    with journal.open(encoding="utf-8", errors="replace") as lines:
        for line in lines:
            if '"tool_use"' not in line:
                continue
            try:
                message = json.loads(line).get("message")
            except (ValueError, AttributeError):
                continue  # оборванная строка журнала
            content = message.get("content") if isinstance(message, dict) else None
            for item in content if isinstance(content, list) else []:
                if isinstance(item, dict) and item.get("type") == "tool_use" and isinstance(item.get("input"), dict):
                    yield str(item.get("name")), item["input"]


def count_loads(files: list[Path], projects: Path) -> tuple[Counter[Path], int]:
    loads: Counter[Path] = Counter()
    by_skill: dict[str, list[Path]] = {}
    for path in files:
        if path.name in SKILL_FILES:
            by_skill.setdefault(path.parent.name, []).append(path)
    tails = {path: f"{path.parent.name}/{path.name}" for path in files}
    sessions = 0
    for journal in projects.rglob("*.jsonl"):
        sessions += 1
        for name, data in tool_calls(journal):
            if name == "Skill":
                loads.update(by_skill.get(str(data.get("skill", "")).rsplit(":", 1)[-1], []))
            elif name in {"Read", "Bash"}:
                text = str(data.get("file_path") or data.get("command") or "")
                if ".md" in text:
                    loads.update(path for path, tail in tails.items() if tail in text)
    for path in files:
        if path.name in ALWAYS_LOADED:
            loads[path] = sessions
    return loads, sessions


def report(paths: list[Path], projects: Path) -> int:
    files = markdown_files(paths)
    loads, sessions = count_loads(files, projects)
    rows = [(len(path.read_text(encoding="utf-8")), loads[path], path) for path in files]
    rows.sort(key=lambda row: (row[0] * row[1], row[0]), reverse=True)
    print(f"Журналов: {sessions}. Загрузки — оценка по вызовам Skill, Read и Bash.")
    print(f"{'вес, тыс.':>10} {'знаков':>8} {'загрузок':>9}  файл")
    for size, count, path in rows:
        print(f"{size * count / 1000:>10.0f} {size:>8} {count:>9}  {path}")
    return 0


def facts(text: str) -> set[str]:
    """Команды, имена, пути и числа — то, что при сокращении теряться не должно."""
    found = {line.strip() for block in FENCE.findall(text) for line in block.splitlines() if line.strip()}
    prose = FENCE.sub("", text)
    found.update(token.strip() for token in CODE.findall(prose))
    found.update(NUMBER.findall(CODE.sub("", prose)))
    return found


def compare(old_path: Path, new_path: Path) -> int:
    old, new = old_path.read_text(encoding="utf-8"), new_path.read_text(encoding="utf-8")
    if not old:
        raise ValueError(f"пустой файл: {old_path}")
    print(f"Знаков: {len(old)} → {len(new)} ({(len(new) - len(old)) * 100 / len(old):+.0f} %)")
    print(f"Слов-ограничений: {len(RULE_WORDS.findall(old))} → {len(RULE_WORDS.findall(new))}")
    # Числа сверяются целиком: «5» внутри «15» — это потеря, а не совпадение.
    new_numbers = set(NUMBER.findall(new))
    lost = sorted(fact for fact in facts(old)
                  if (fact not in new_numbers if NUMBER.fullmatch(fact) else fact not in new))
    if not lost:
        print("Команды, имена и числа на месте. Смысл правил сверить чтением.")
        return 0
    print(f"Пропало ({len(lost)}):")
    for fact in lost:
        print(f"  {fact}")
    return 1


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("paths", nargs="+", type=Path, help="файлы и каталоги с .md; с --compare — старый и новый файл")
    parser.add_argument("--compare", action="store_true", help="показать, что пропало в новом файле (код 1 — есть потери)")
    parser.add_argument("--projects", type=Path, default=Path.home() / ".claude/projects", help="каталог журналов сессий")
    args = parser.parse_args()
    if args.compare and len(args.paths) != 2:
        parser.error("--compare требует ровно два файла: старый и новый")
    try:
        return compare(*args.paths) if args.compare else report(args.paths, args.projects)
    except (OSError, ValueError) as error:
        print(f"Ошибка: {error}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main())
