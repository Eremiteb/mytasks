#!/usr/bin/env python3
"""Делит толстый md на файлы по темам: разделы переезжают целиком, ссылки пересчитываются, текст не меняется.

План — JSON:
{
  "source": "README.md",
  "before": "## Быстрый старт",
  "files": {"docs/api.md": {"title": "JSON API", "about": "эндпоинты и задания", "sections": ["JSON API"]}}
}
Пути считаются от каталога плана. sections — заголовки без «#»; раздел берётся вместе с подразделами, кроме тех,
что названы отдельно: их можно отправить в другой файл.
before — строка исходного файла, перед которой встанет «## Содержание». Если строка пропала или повторилась, ничего не пишется.
"""

from __future__ import annotations

import argparse
import json
import os
import re
import sys
import tempfile
from collections import Counter
from dataclasses import dataclass, field
from pathlib import Path

HEADING = re.compile(r"(#{1,6}) (.*)")
FENCE = re.compile(r"\s*(```|~~~)")
LINK = re.compile(r"(\]\()([^)\s]+)(\))")
EXTERNAL = re.compile(r"[a-zA-Z][a-zA-Z0-9+.-]*:|/")


@dataclass
class Section:
    level: int
    title: str
    lines: list[str] = field(default_factory=list)


def parse(text: str) -> list[Section]:
    """Разделы по порядку; у каждого только собственный текст до следующего заголовка."""
    sections, fenced = [Section(0, "")], False
    for line in text.splitlines():
        if FENCE.match(line):
            fenced = not fenced
        match = None if fenced else HEADING.fullmatch(line)
        if match:
            sections.append(Section(len(match[1]), match[2]))
        else:
            sections[-1].lines.append(line)
    if fenced:
        raise ValueError("незакрытый блок кода: границы разделов ненадёжны")
    return sections


def anchor(title: str) -> str:
    return re.sub(r"[^\w\- ]", "", re.sub(r"[`*]", "", title.strip().lower())).replace(" ", "-")


def content(texts: list[str]) -> Counter[str]:
    """Строки без заголовков; адреса ссылок не сравниваются — они пересчитаны."""
    return Counter(LINK.sub(r"\1\3", line.strip()) for text in texts for section in parse(text)
                   for line in section.lines if line.strip() and line.strip() != "---")


class Splitter:
    def __init__(self, source: Path, files: dict[str, dict[str, object]], before: str) -> None:
        self.source, self.files, self.before = source, files, before
        self.text = source.read_text(encoding="utf-8")
        self.sections = parse(self.text)
        self.home: dict[int, str] = {}
        chosen = [(self.find(title), name) for name, spec in files.items() for title in self.titles(spec)]
        # Сначала самые глубокие: названный отдельно подраздел важнее раздела, в котором он лежит.
        for start, name in sorted(chosen, key=lambda item: -self.sections[item[0]].level):
            for index in self.subtree(start):
                self.home.setdefault(index, name)
        self.anchors = {anchor(s.title): self.home.get(i) for i, s in enumerate(self.sections) if s.level}

    @staticmethod
    def titles(spec: dict[str, object]) -> list[str]:
        titles = spec.get("sections")
        if not isinstance(titles, list) or not titles or not spec.get("title"):
            raise ValueError("у каждого файла нужны title и непустой список sections")
        return [str(title) for title in titles]

    def find(self, title: str) -> int:
        found = [i for i, section in enumerate(self.sections) if section.level and section.title == title]
        if len(found) != 1:
            raise ValueError(f"заголовок {title!r} найден {len(found)} раз, нужен ровно один")
        return found[0]

    def subtree(self, start: int) -> list[int]:
        end = start + 1
        while end < len(self.sections) and self.sections[end].level > self.sections[start].level:
            end += 1
        return list(range(start, end))

    def relink(self, line: str, target: Path) -> str:
        def replace(match: re.Match[str]) -> str:
            path, _, fragment = match[2].partition("#")
            if EXTERNAL.match(match[2]):
                return match[0]
            suffix = f"#{fragment}" if fragment else ""
            if path:
                address = os.path.relpath(self.source.parent / path, target.parent) + ("/" if path.endswith("/") else "")
            elif fragment not in self.anchors:
                raise ValueError(f"ссылка #{fragment} не ведёт ни на один заголовок")
            else:
                home = self.anchors[fragment]
                destination = self.source.parent / home if home else self.source
                address = "" if destination == target else os.path.relpath(destination, target.parent)
            return f"{match[1]}{address}{suffix}{match[3]}"
        return LINK.sub(replace, line)

    def render(self, indexes: list[int], target: Path, top: int | None = None) -> str:
        """Текст разделов; top — новый уровень верхних заголовков (None — уровни не менять)."""
        output: list[str] = []
        parents: list[tuple[int, int]] = []
        fenced = False
        for index in indexes:
            section = self.sections[index]
            if section.level:
                while parents and parents[-1][0] >= section.level:
                    parents.pop()
                level = section.level if top is None else parents[-1][1] + 1 if parents else top
                parents.append((section.level, level))
                output.append("#" * level + " " + section.title)
            for line in section.lines:
                if FENCE.match(line):
                    fenced = not fenced
                output.append(line if fenced else self.relink(line, target))
        return "\n".join(output)

    def result(self) -> dict[Path, str]:
        pages: dict[Path, str] = {}
        moved: list[str] = []
        rows = ["## Содержание", "", "| Тема | Файл |", "|---|---|"]
        for name, spec in self.files.items():
            target = self.source.parent / name
            back = os.path.relpath(self.source, target.parent)
            parts, done = [], set[int]()
            for title in self.titles(spec):
                own = [i for i in self.subtree(self.find(title)) if self.home[i] == name and i not in done]
                done.update(own)
                if own:
                    parts.append(self.render(own, target, 2).rstrip().removesuffix("---").rstrip())
            moved.extend(parts)
            pages[target] = (f"# {spec['title']}\n\nОглавление — [{self.source.name}]({back}).\n\n" + "\n\n".join(parts) + "\n")
            about = f" — {spec['about']}" if spec.get("about") else ""
            rows.append(f"| {spec['title']}{about} | [{name}]({name}) |")
        rest = self.render([i for i in range(len(self.sections)) if i not in self.home], self.source)
        if rest.count(self.before) != 1:
            raise ValueError(f"строка before {self.before!r} встречается в остатке {rest.count(self.before)} раз")
        old, new = content([self.text]), content([rest, *moved])
        if old != new:
            wrong = next(iter((old - new) or (new - old)))
            raise ValueError(f"текст не совпал: пропало {(old - new).total()}, лишних {(new - old).total()}: {wrong[:120]!r}")
        rest = rest.replace(self.before, "\n".join(rows) + "\n\n" + self.before)
        pages[self.source] = re.sub(r"\n{3,}", "\n\n", rest).strip() + "\n"
        return pages


def write(path: Path, text: str) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    mode = path.stat().st_mode & 0o777 if path.exists() else 0o644
    descriptor, temporary = tempfile.mkstemp(dir=path.parent, prefix=f".{path.name}.")
    try:
        with os.fdopen(descriptor, "w", encoding="utf-8") as stream:
            stream.write(text)
        os.chmod(temporary, mode)
        os.replace(temporary, path)
    except OSError:
        os.unlink(temporary)
        raise


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("plan", type=Path, help="JSON-план разделения")
    parser.add_argument("-n", "--dry-run", action="store_true", help="показать размеры файлов, ничего не записывать")
    args = parser.parse_args()
    try:
        plan = json.loads(args.plan.read_text(encoding="utf-8"))
        source = args.plan.parent / plan["source"]
        splitter = Splitter(source, plan["files"], plan["before"])
        pages = splitter.result()
        taken = [str(path) for path in pages if path != source and path.exists()]
        if taken:
            raise ValueError(f"файлы уже есть, перезаписывать не буду: {', '.join(taken)}")
        print(f"{source}: было {len(splitter.text)} знаков")
        for path, text in pages.items():
            print(f"{'[dry-run] будет: ' if args.dry_run else ''}{path} — {len(text)} знаков")
            if not args.dry_run:
                write(path, text)
    except KeyError as error:
        print(f"Ошибка: в плане нет ключа {error}", file=sys.stderr)
        return 2
    except (OSError, ValueError) as error:
        print(f"Ошибка: {error}", file=sys.stderr)
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main())
