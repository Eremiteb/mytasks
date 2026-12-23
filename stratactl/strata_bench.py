#!/usr/bin/env python3
"""Замер скорости OpenAI-совместимого сервера по потоку ответа.

Использование: python3 -I strata_bench.py [--json] URL МОДЕЛЬ [метка]
  --json  одна строка JSON: code_tps, prose_tps, long_ttft_s, long_tps (и label)
Длинный промпт — сам файл stratactl/stratactl.sh рядом с этим скриптом.
Только стандартная библиотека.
"""

from __future__ import annotations

import json
import sys
import time
import urllib.error
import urllib.request
from dataclasses import dataclass, asdict
from pathlib import Path

SELF_DIR = Path(__file__).resolve().parent
LONG_SRC = SELF_DIR / "stratactl.sh"
CODE_PROMPT = (
    "Напиши на Bash функцию, которая проверяет доступность списка хостов через ping "
    "и печатает итог. Только код с русскими комментариями."
)
PROSE_PROMPT = (
    "Объясни подробно простым языком, чем отличаются RAID 5, RAID 6 и RAID 10 "
    "и какой выбрать для домашнего сервера на 4 диска."
)
REQUEST_TIMEOUT_SECS = 1200


@dataclass(frozen=True)
class RunResult:
    ttft_s: float
    tps: float
    tokens: int


@dataclass(frozen=True)
class BenchResult:
    label: str
    code_tps: float
    prose_tps: float
    long_ttft_s: float
    long_tps: float


def run_once(base: str, model: str, prompt: str, max_tokens: int) -> RunResult:
    """Один запрос с потоковым ответом: время до первого токена и скорость генерации."""
    body = json.dumps({
        "model": model,
        "stream": True,
        "stream_options": {"include_usage": True},
        "messages": [{"role": "user", "content": prompt}],
        "max_tokens": max_tokens,
        "temperature": 0,
        "chat_template_kwargs": {"enable_thinking": False},
    }).encode("utf-8")
    req = urllib.request.Request(
        f"{base}/v1/chat/completions", body, {"Content-Type": "application/json"}
    )
    start = time.monotonic()
    first = 0.0
    chunks = 0
    usage = 0
    with urllib.request.urlopen(req, timeout=REQUEST_TIMEOUT_SECS) as resp:
        for raw in resp:
            line = raw.decode("utf-8", "replace").strip()
            if not line.startswith("data:") or line == "data: [DONE]":
                continue
            data = json.loads(line[5:])
            if data.get("usage"):
                usage = int(data["usage"].get("completion_tokens") or 0)
            for choice in data.get("choices") or []:
                delta = choice.get("delta") or {}
                if delta.get("content") or delta.get("reasoning_content"):
                    if not first:
                        first = time.monotonic()
                    chunks += 1
    end = time.monotonic()
    tokens = usage or chunks
    rate = (tokens - 1) / (end - first) if first and end > first and tokens > 1 else 0.0
    ttft = first - start if first else -1.0
    return RunResult(ttft_s=ttft, tps=rate, tokens=tokens)


def bench(base: str, model: str, label: str) -> BenchResult:
    long_prompt = LONG_SRC.read_text(encoding="utf-8") + (
        "\n\nКратко опиши по пунктам, что делает этот скрипт."
    )
    run_once(base, model, CODE_PROMPT, 64)  # прогрев
    code = run_once(base, model, CODE_PROMPT, 512)
    prose = run_once(base, model, PROSE_PROMPT, 512)
    long = run_once(base, model, long_prompt, 256)
    return BenchResult(
        label=label,
        code_tps=code.tps,
        prose_tps=prose.tps,
        long_ttft_s=long.ttft_s,
        long_tps=long.tps,
    )


def main(argv: list[str]) -> int:
    as_json = bool(argv) and argv[0] == "--json"
    args = argv[1:] if as_json else argv
    if len(args) < 2:
        print("использование: python3 -I strata_bench.py [--json] URL МОДЕЛЬ [метка]", file=sys.stderr)
        return 2
    base = args[0].rstrip("/")
    model = args[1]
    label = args[2] if len(args) > 2 else model
    try:
        result = bench(base, model, label)
    except (urllib.error.URLError, OSError, json.JSONDecodeError, UnicodeDecodeError) as exc:
        print(f"ошибка замера: {exc}", file=sys.stderr)
        return 1
    if as_json:
        print(json.dumps(asdict(result), ensure_ascii=False), flush=True)
    else:
        print(
            f"{result.label}: код {result.code_tps:.1f} | текст {result.prose_tps:.1f} | "
            f"длинный запрос (~17 тыс. ток.): первый токен через {result.long_ttft_s:.1f} с, "
            f"генерация {result.long_tps:.1f} ток/с",
            flush=True,
        )
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
