#!/usr/bin/env python3
"""Иконка движка Strata в системном трее — графическая обёртка над stratactl.sh.

Раз в 10 секунд получает состояние командой `stratactl status --json` в фоновом
потоке (тайм-аут 15 с) и показывает его цветом иконки, а модель, VRAM, RAM и
версию — в подсказке. Меню: запуск, остановка и перезапуск службы, переключение
vision, веб-чат, проверка, логи, замер скорости и обновление Strata.

Быстрые действия (запуск, остановка, перезапуск, загрузка, выгрузка и смена модели, vision) выполняются в фоне с
уведомлением о результате; долгие и интерактивные (проверка, логи, замер,
обновление) открываются в терминале, где виден их прогресс.

Нужен Python с PyQt6 (пакет python3-pyqt6). Шебанг — `/usr/bin/env python3`; если у
найденного python3 нет PyQt6 (например, активен venv), трей перезапускается
системным /usr/bin/python3. PyQt6 импортируется только в графическом режиме.
`--print-menu [--status-file FILE]` печатает состояние и меню без графики
(для тестов и отладки).
"""

from __future__ import annotations

import argparse
import importlib.util
import json
import os
import shlex
import subprocess
import sys
import threading
import time
from dataclasses import dataclass, field
from pathlib import Path

SCRIPT_DIR = Path(__file__).resolve().parent
STRATACTL = SCRIPT_DIR / "stratactl.sh"
SYSTEM_PYTHON = "/usr/bin/python3"
WEB_CHAT_URL = "http://127.0.0.1:8083"
POLL_SECONDS = 10
STATUS_TIMEOUT_SECS = 15
TRAY_WAIT_S = 120  # сколько ждать появления трея после входа в сеанс
DEFAULT_TERMINAL = "konsole --hold -e"
GIB = 1024 ** 3

# Цвета иконки по состоянию
STATE_COLORS = {
    "ok": "#3dbb5a",        # служба активна и API отвечает, модель загружена
    "idle": "#4a90d9",      # служба активна, модель выгружена (загрузится при запросе)
    "starting": "#e8b33d",  # служба запускается или API ещё не отвечает
    "stopped": "#8a8a8a",   # служба остановлена
    "fail": "#d9534f",      # служба в состоянии failed или stratactl не ответил
}
STATE_TITLES = {
    "ok": "работает",
    "idle": "модель выгружена, ждёт запроса",
    "starting": "запускается",
    "stopped": "остановлен",
    "fail": "сбой",
}


@dataclass
class Item:
    """Пункт меню. action — аргументы stratactl; mode: bg | term | open | quit."""

    label: str
    action: list[str] | None = None
    mode: str = "bg"
    enabled: bool = True
    checked: bool | None = None
    hint: str = ""
    children: list[Item] = field(default_factory=list)
    separator: bool = False


@dataclass
class _TrayState:
    """Состояние трея, общее для обработчиков Qt (только из главного потока)."""

    status: dict | None = None
    running: set[str] = field(default_factory=set)
    poll: threading.Thread | None = None


def _section(status: dict | None, name: str) -> dict:
    """Раздел статуса; при отсутствии или неверном типе — пустой словарь."""
    value = (status or {}).get(name)
    return value if isinstance(value, dict) else {}


def _num(value: object) -> float:
    """Число из статуса; всё остальное — 0."""
    if isinstance(value, bool) or not isinstance(value, (int, float)):
        return 0.0
    return float(value)


def classify(status: dict | None) -> str:
    """Состояние для цвета иконки: ok | idle | starting | stopped | fail.

    idle — API отвечает, а модель выгружена (api.loaded is False); поля нет — считаем загруженной.
    """
    if status is None:
        return "fail"
    unit = _section(status, "unit").get("active")
    api = _section(status, "api")
    api_up = api.get("up") is True
    if unit == "failed":
        return "fail"
    if unit == "active" and api_up:
        return "idle" if api.get("loaded") is False else "ok"
    if unit in ("active", "activating", "reloading", "deactivating"):
        return "starting"
    return "stopped"


def tooltip(status: dict | None) -> str:
    """Текст подсказки иконки."""
    state = classify(status)
    lines = [f"Strata: {STATE_TITLES[state]}"]
    if status is None:
        lines.append("stratactl status не ответил")
        return "\n".join(lines)
    model = _section(status, "model")
    served = "" if model.get("served") is True else " (не отвечает)"
    lines.append(f"Модель: {model.get('name') or 'не задана'}{served}")
    gpu = _section(status, "gpu")
    lines.append(f"VRAM: {_num(gpu.get('used_mib')) / 1024:.1f} / {_num(gpu.get('total_mib')) / 1024:.1f} ГиБ")
    ram = _section(status, "ram")
    lines.append(f"RAM свободно: {_num(ram.get('available_bytes')) / GIB:.1f} ГиБ")
    lines.append(f"Версия: {status.get('version') or '?'}")
    return "\n".join(lines)


def build_menu(status: dict | None, dry_run: bool = False) -> list[Item]:
    """Строит дерево меню по статусу (без Qt, тестируемо)."""
    state = classify(status)
    head = f"Strata: {STATE_TITLES[state]}"
    if status is not None:
        gpu = _section(status, "gpu")
        head += f" | VRAM {_num(gpu.get('used_mib')) / 1024:.1f}/{_num(gpu.get('total_mib')) / 1024:.1f} ГиБ"
    if dry_run:
        head += " | DRY-RUN"
    unit = _section(status, "unit")
    model = _section(status, "model")
    vision = status is not None and status.get("vision") is True

    items: list[Item] = [Item(head, enabled=False)]
    items.append(Item(f"служба: {unit.get('active') or '?'}, автозапуск: {unit.get('enabled') or '?'}", enabled=False))
    items.append(Item(f"модель: {model.get('name') or 'не задана'}", enabled=False))
    items.append(Item(f"версия: {(status or {}).get('version') or '?'}", enabled=False))
    items.append(Item("", separator=True))
    items.append(Item("Запустить", action=["start"], enabled=state in ("stopped", "fail")))
    items.append(Item("Остановить", action=["stop"], enabled=state != "stopped"))
    items.append(Item("Загрузить модель", action=["load"], enabled=state == "idle"))
    items.append(Item("Выгрузить модель", action=["unload"], enabled=state == "ok"))
    items.append(Item("Перезапустить", action=["restart"]))
    profiles = _section(status, "profiles")
    names = profiles.get("available")
    if isinstance(names, list) and len(names) > 1:
        active = profiles.get("active")
        items.append(Item("Сменить модель", children=[
            Item(str(name), action=["model", "use", str(name)], enabled=name != active, checked=name == active)
            for name in names
        ]))
    items.append(Item("", separator=True))
    items.append(Item(
        "Изображения (vision)",
        action=["vision", "off" if vision else "on"],
        enabled=status is not None,
        checked=vision,
        hint="Изменение вступит после перезапуска: пункт «Перезапустить».",
    ))
    items.append(Item("Открыть веб-чат", mode="open"))
    items.append(Item("", separator=True))
    items.append(Item("Проверка (doctor)", action=["doctor"], mode="term"))
    items.append(Item("Логи (в терминале)", action=["logs", "-f"], mode="term"))
    items.append(Item("Замер скорости (в терминале)", action=["bench"], mode="term"))
    items.append(Item("Обновить Strata (в терминале)", action=["update"], mode="term"))
    items.append(Item("", separator=True))
    items.append(Item("Выход", mode="quit"))
    return items


def render_text(items: list[Item], depth: int = 0) -> str:
    """Текстовое представление меню для --print-menu."""
    out = []
    for it in items:
        pad = "  " * depth
        if it.separator:
            out.append(pad + "---")
            continue
        mark = "" if it.checked is None else ("[x] " if it.checked else "[ ] ")
        extra = []
        if not it.enabled:
            extra.append("disabled")
        if it.action is not None and it.mode in ("bg", "term"):
            extra.append(f"{it.mode}: stratactl {' '.join(it.action)}".rstrip())
        elif it.mode in ("open", "quit"):
            extra.append(it.mode)
        suffix = f"  <{'; '.join(extra)}>" if extra else ""
        out.append(f"{pad}{mark}{it.label}{suffix}")
        if it.children:
            out.append(render_text(it.children, depth + 1))
    return "\n".join(out)


def stratactl_cmd(args: list[str], dry_run: bool) -> list[str]:
    """Команда stratactl списком аргументов (без shell)."""
    return [str(STRATACTL), *(["--dry-run"] if dry_run else []), *args]


def fetch_status() -> dict | None:
    """Статус через `stratactl status --json`; сбой или тайм-аут — None."""
    try:
        proc = subprocess.run(
            [str(STRATACTL), "status", "--json"],
            capture_output=True,
            text=True,
            stdin=subprocess.DEVNULL,
            timeout=STATUS_TIMEOUT_SECS,
            check=False,
        )
        data = json.loads(proc.stdout)
    except (OSError, subprocess.SubprocessError, ValueError):
        return None
    return data if isinstance(data, dict) else None


def load_status(status_file: str | None) -> dict | None:
    """Статус из JSON-файла (тесты) или из stratactl."""
    if status_file is None:
        return fetch_status()
    try:
        data = json.loads(Path(status_file).read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return None
    return data if isinstance(data, dict) else None


def run_gui(dry_run: bool) -> int:
    """Графический режим (PyQt6 импортируется только здесь)."""
    if importlib.util.find_spec("PyQt6") is None:
        # python3 из PATH без PyQt6 (venv и т.п.) — перезапуск системным Python
        if Path(SYSTEM_PYTHON).exists() and Path(sys.executable).resolve() != Path(SYSTEM_PYTHON).resolve():
            os.execv(SYSTEM_PYTHON, [SYSTEM_PYTHON, str(Path(__file__).resolve()), *sys.argv[1:]])
        print("Нужен PyQt6 (пакет python3-pyqt6)", file=sys.stderr)
        return 1
    from PyQt6.QtCore import QObject, QProcess, Qt, QTimer, pyqtSignal
    from PyQt6.QtGui import QAction, QColor, QFont, QIcon, QPainter, QPixmap
    from PyQt6.QtWidgets import QApplication, QMenu, QSystemTrayIcon

    app = QApplication(sys.argv)
    app.setQuitOnLastWindowClosed(False)
    app.setApplicationName("stratactl-tray")
    # При входе в сеанс автозапуск опережает панель: трей появляется через секунды, поэтому ждём, а не выходим.
    deadline = time.monotonic() + TRAY_WAIT_S
    while not QSystemTrayIcon.isSystemTrayAvailable():
        if time.monotonic() >= deadline:
            print(f"Системный трей недоступен ({TRAY_WAIT_S} с ожидания)", file=sys.stderr)
            return 1
        time.sleep(1)

    def make_icon(state: str) -> QIcon:
        pm = QPixmap(64, 64)
        pm.fill(Qt.GlobalColor.transparent)
        p = QPainter(pm)
        p.setRenderHint(QPainter.RenderHint.Antialiasing)
        p.setBrush(QColor(STATE_COLORS[state]))
        p.setPen(Qt.PenStyle.NoPen)
        p.drawEllipse(2, 2, 60, 60)
        p.setPen(QColor("white"))
        font = QFont()
        font.setBold(True)
        font.setPixelSize(38)
        p.setFont(font)
        p.drawText(pm.rect(), Qt.AlignmentFlag.AlignCenter, "S")
        p.end()
        return QIcon(pm)

    icons = {s: make_icon(s) for s in STATE_COLORS}
    tray = QSystemTrayIcon(icons["stopped"])
    menu = QMenu()
    tray.setContextMenu(menu)
    st = _TrayState()
    terminal = shlex.split(os.environ.get("STRATACTL_TERMINAL", DEFAULT_TERMINAL)) or shlex.split(DEFAULT_TERMINAL)

    def notify(title: str, text: str, error: bool = False) -> None:
        icon = QSystemTrayIcon.MessageIcon.Warning if error else QSystemTrayIcon.MessageIcon.Information
        tray.showMessage(title, text[-600:] or "готово", icon, 8000)

    def update_tooltip() -> None:
        tip = tooltip(st.status)
        if st.running:
            tip += "\nВыполняется: " + ", ".join(sorted(st.running))
        tray.setToolTip(tip)

    def refresh() -> None:
        if st.poll is not None:
            return
        # опрос в фоновом потоке: тайм-аут не блокирует меню
        st.poll = threading.Thread(target=poll_worker, name="stratactl-status", daemon=True)
        st.poll.start()

    def run_bg(item: Item) -> None:
        if item.action is None:
            return
        key = " ".join(item.action)
        if key in st.running:
            notify("Strata", f"уже выполняется: {item.label}")
            return
        st.running.add(key)
        proc = QProcess(app)
        proc.setProcessChannelMode(QProcess.ProcessChannelMode.MergedChannels)

        def finish(code: int, _exit_status: QProcess.ExitStatus) -> None:
            out = bytes(proc.readAllStandardOutput()).decode("utf-8", "replace").strip()
            st.running.discard(key)
            tail = "\n".join(out.splitlines()[-8:])
            if code == 0 and item.hint:
                tail = f"{tail}\n{item.hint}".strip()
            notify(f"Strata: {item.label}" + (" — ошибка" if code else ""), tail, error=bool(code))
            refresh()
            proc.deleteLater()

        def failed(error: QProcess.ProcessError) -> None:
            if error == QProcess.ProcessError.FailedToStart:
                st.running.discard(key)
                notify(f"Strata: {item.label} — не запущено", "stratactl не найден или не исполняется", error=True)
                refresh()
                proc.deleteLater()

        proc.finished.connect(finish)
        proc.errorOccurred.connect(failed)
        cmd = stratactl_cmd(item.action, dry_run)
        proc.start(cmd[0], cmd[1:])
        update_tooltip()

    def run_term(args: list[str]) -> None:
        try:
            subprocess.Popen([*terminal, *stratactl_cmd(args, dry_run)], start_new_session=True)
        except OSError as exc:
            notify("Strata: терминал не запущен", f"{terminal[0]}: {exc}", error=True)

    def open_web() -> None:
        try:
            subprocess.Popen(["xdg-open", WEB_CHAT_URL], start_new_session=True)
        except OSError as exc:
            notify("Strata: веб-чат не открыт", str(exc), error=True)

    def trigger(item: Item) -> None:
        if item.mode == "quit":
            app.quit()
        elif item.mode == "open":
            open_web()
        elif item.mode == "term":
            run_term(item.action or [])
        else:
            run_bg(item)

    def fill(qmenu: QMenu, items: list[Item]) -> None:
        for it in items:
            if it.separator:
                qmenu.addSeparator()
            elif it.children:
                sub = qmenu.addMenu(it.label)
                sub.setEnabled(it.enabled)
                fill(sub, it.children)
            else:
                act = QAction(it.label, qmenu)
                act.setEnabled(it.enabled)
                if it.checked is not None:
                    act.setCheckable(True)
                    act.setChecked(it.checked)
                act.triggered.connect(lambda _=False, i=it: trigger(i))
                qmenu.addAction(act)

    def apply_status(status: dict | None) -> None:
        st.status = status
        tray.setIcon(icons[classify(status)])
        update_tooltip()
        if not menu.isVisible():
            menu.clear()
            fill(menu, build_menu(status, dry_run))

    class Bridge(QObject):
        """Передача статуса из фонового потока в главный (сигнал Qt — в очередь)."""

        ready = pyqtSignal(object)

    bridge = Bridge()

    def on_ready(status: object) -> None:
        st.poll = None
        apply_status(status if isinstance(status, dict) else None)

    bridge.ready.connect(on_ready)

    def poll_worker() -> None:
        bridge.ready.emit(fetch_status())

    def on_activated(reason: QSystemTrayIcon.ActivationReason) -> None:
        if reason == QSystemTrayIcon.ActivationReason.Trigger:
            open_web()

    tray.activated.connect(on_activated)
    tray.setToolTip("Strata: проверка состояния…")
    tray.show()
    timer = QTimer(app)
    timer.timeout.connect(refresh)
    timer.start(POLL_SECONDS * 1000)
    refresh()
    return app.exec()


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Иконка движка Strata в трее (обёртка над stratactl.sh)")
    parser.add_argument("-n", "--dry-run", action="store_true",
                        help="действия выполнять как stratactl --dry-run (только план)")
    parser.add_argument("--print-menu", action="store_true", help="напечатать состояние и меню без графики")
    parser.add_argument("--status-file", help="взять статус из JSON-файла вместо stratactl (для тестов)")
    opts = parser.parse_args(argv)
    if opts.print_menu:
        status = load_status(opts.status_file)
        print(f"state: {classify(status)}")
        print(tooltip(status))
        print(render_text(build_menu(status, opts.dry_run)))
        return 0
    return run_gui(opts.dry_run)


if __name__ == "__main__":
    sys.exit(main())
