#!/usr/bin/env python3
"""Напоминает каждому агенту применить model-routing, best-practices и infosec перед запросом."""

import json
import sys

# Младшая модель для рутины и способ делегирования — у каждой платформы свои (аргумент хука).
JUNIOR = {
    "claude": "подагенту Haiku (Agent с model: haiku)",
    "codex": "подагенту gpt-6-luna (сверить актуальный каталог /model; если Luna не подходит — gpt-6-sol)",
    "gemini": "подагенту самой младшей модели актуального каталога Gemini (линейка Flash; сверить /model)",
}


def reminder(platform: str) -> str:
    junior = JUNIOR.get(platform, JUNIOR["claude"])
    return ("[model-routing] До первого плана загрузить навык model-routing; рутину по его правилам отдавать "
            f"{junior} — это явная просьба пользователя о подагентах. [best-practices, infosec] Загрузить до "
            "первой правки кода, конфигурации, скриптов или данных, если их текста нет в контексте.")


def main() -> None:
    platform = sys.argv[1] if len(sys.argv) > 1 else "claude"
    text = reminder(platform)
    try:
        data = json.load(sys.stdin)
        event = data.get("hook_event_name") if isinstance(data, dict) else None
    except (OSError, ValueError):
        event = None
    if event == "BeforeAgent":
        json.dump({"hookSpecificOutput": {"hookEventName": "BeforeAgent",
                                          "additionalContext": text}},
                  sys.stdout, ensure_ascii=False)
        sys.stdout.write("\n")
    else:
        print(text)


if __name__ == "__main__":
    main()
