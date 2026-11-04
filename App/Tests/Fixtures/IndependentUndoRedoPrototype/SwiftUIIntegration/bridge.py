#!/usr/bin/env python3
"""Test-mode-only JSON bridge for the SwiftUI history prototype."""
from __future__ import annotations

import argparse
import hashlib
import importlib.util
import json
from pathlib import Path
import sys
import unicodedata

HERE = Path(__file__).resolve().parent
PROTO_DIR = HERE.parent


def find_project_root(start: Path) -> Path:
    for candidate in (start, *start.parents):
        if (candidate / "App/Package.swift").is_file() and (candidate / "Engine/rename_journal.py").is_file():
            return candidate
    raise RuntimeError("Не удалось найти корень проекта SiloWell")


PROJECT = find_project_root(HERE)
SANDBOX = PROJECT / "Tests" / "DownloadsSandbox"
RUNTIME = Path(__import__("os").environ.get("SILOWELL_UNDOREDO_SANDBOX_ROOT", str(HERE / "Runtime"))).absolute()
if not RUNTIME.resolve().is_relative_to(SANDBOX.resolve()):
    raise RuntimeError("Корень Undo/Redo должен находиться внутри Tests/DownloadsSandbox")
ROOT = RUNTIME / "Files"
DATA = RUNTIME / "Data"
LOCKS = RUNTIME / "Locks"


def load_modules():
    sys.path.insert(0, str(PROTO_DIR))
    sys.path.insert(0, str(PROJECT / "Engine"))
    spec = importlib.util.spec_from_file_location("tactra_ui_undo_prototype", PROTO_DIR / "prototype.py")
    proto = importlib.util.module_from_spec(spec)
    assert spec and spec.loader
    spec.loader.exec_module(proto)
    proto.ROOT, proto.JOURNAL, proto.LOCKS = ROOT, DATA / "independent-events.jsonl", LOCKS
    proto.NAME_LOCKS.clear()
    from integration_adapter import LegacyHistoryBridge, WatcherGuard
    from rename_journal import append_event
    return proto, LegacyHistoryBridge, WatcherGuard, append_event


def ensure_files(proto, LegacyHistoryBridge, append_event):
    for item in (ROOT, ROOT / "Downloads", ROOT / "Category", DATA, LOCKS):
        item.mkdir(parents=True, exist_ok=True)
        if item.is_symlink() or not item.resolve().is_relative_to(SANDBOX.resolve()):
            raise RuntimeError(f"Небезопасный путь sandbox: {item}")
    proto.create_fixtures()

    # Seed one synthetic, already-applied operation in Tactra's current JSONL shape.
    legacy_journal = DATA / "sort_history.jsonl"
    legacy_file = ROOT / "Category" / "Сводка интерфейса.pdf"
    if not legacy_journal.exists():
        payload = b"synthetic SwiftUI legacy history fixture\n"
        legacy_file.write_bytes(payload)
        op_id = "9" * 32
        digest = hashlib.sha256(payload).hexdigest()
        append_event(legacy_journal, op_id, "planned", old_name="IMG_9001.pdf",
                     category="Документы", new_name=legacy_file.name, sha256=digest)
        append_event(legacy_journal, op_id, "applied")
    bridge = LegacyHistoryBridge(proto, legacy_journal, SANDBOX)
    bridge.import_applied()
    return bridge, legacy_journal


def action_status(proto, controller, record, axis):
    op = record["id"]
    ok, reason = controller.available(op, axis)
    if not ok:
        # Inapplicable actions are hidden by SwiftUI; blocked applicable axes show a reason.
        return False, reason
    name_flag = record["name_is_renamed"]
    location_flag = record["is_categorized"]
    next_name_flag = not name_flag if axis == "name" else name_flag
    next_location_flag = not location_flag if axis == "location" else location_flag
    next_name = record["renamed_name"] if next_name_flag else record["original_name"]
    next_location = "Category" if next_location_flag else "Downloads"
    destination = proto.ROOT / next_location / next_name
    if destination.exists() or destination.is_symlink():
        return False, f"Целевой путь занят: {destination.name}"
    return True, ""


def rows(proto, controller, watcher_guard):
    result = []
    for op, record in controller.refresh().items():
        current_name = record["renamed_name"] if record["name_is_renamed"] else record["original_name"]
        name_ok, name_reason = action_status(proto, controller, record, "name")
        location_ok, location_reason = action_status(proto, controller, record, "location")
        current_file = (proto.ROOT / ("Category" if record["is_categorized"] else "Downloads") / current_name)
        result.append({
            "id": op,
            "name": unicodedata.normalize("NFC", current_name),
            "current_path": str(current_file),
            "original_name": record["original_name"],
            "renamed_name": record["renamed_name"],
            "category": record.get("legacy_category", record.get("category", "Остальное")),
            "name_is_renamed": record["name_is_renamed"],
            "is_categorized": record["is_categorized"],
            "can_rename": bool(record.get("can_rename", True)),
            "can_move": bool(record.get("can_move", True)),
            "name_action_available": name_ok,
            "name_reason": name_reason,
            "location_action_available": location_ok,
            "location_reason": location_reason,
            "file_exists": current_file.exists(),
            "watcher_suppressed": not watcher_guard.should_sort(current_file) if current_file.parent == proto.ROOT / "Downloads" else False,
        })
    return result


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--downloads-test-mode", action="store_true", required=True)
    group = parser.add_mutually_exclusive_group(required=True)
    group.add_argument("--history", action="store_true")
    group.add_argument("--toggle", nargs=2, metavar=("OPERATION_ID", "AXIS"))
    args = parser.parse_args()
    proto, LegacyHistoryBridge, WatcherGuard, append_event = load_modules()
    ensure_files(proto, LegacyHistoryBridge, append_event)
    controller = proto.Controller()
    guard = WatcherGuard(proto, controller)
    if args.history:
        print(json.dumps({"operations": rows(proto, controller, guard)}, ensure_ascii=False))
        return
    op, axis = args.toggle
    if axis not in {"name", "location"} or op not in controller.records:
        raise ValueError("Неизвестная запись или действие")
    result = controller.toggle(op, axis)
    print(json.dumps({"ok": True, "message": result, "operations": rows(proto, controller, guard)}, ensure_ascii=False))


if __name__ == "__main__":
    try:
        main()
    except Exception as error:
        print(json.dumps({"ok": False, "error": str(error)}, ensure_ascii=False))
        sys.exit(1)
