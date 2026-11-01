"""Sandbox-only bridge for importing legacy Tactra sort history into the PoC."""
from __future__ import annotations

import json
from pathlib import Path
import sys
import time
import uuid

BASE = Path(__file__).resolve().parent


def find_project_root(start: Path) -> Path:
    for candidate in (start, *start.parents):
        if (candidate / "App/Package.swift").is_file() and (candidate / "Engine/rename_journal.py").is_file():
            return candidate
    raise RuntimeError("Не удалось найти корень проекта SiloWell")


PROJECT = find_project_root(BASE)
ENGINE = PROJECT / "Engine"
if str(ENGINE) not in sys.path:
    sys.path.insert(0, str(ENGINE))

from rename_journal import read_operations  # noqa: E402

CATEGORY_RESOURCE = PROJECT / "App/Sources/SiloWellApp/Resources/managed_categories.json"
with CATEGORY_RESOURCE.open(encoding="utf-8") as stream:
    MANAGED_CATEGORIES = frozenset(json.load(stream))


class LegacyHistoryBridge:
    """Read current Tactra journal rows; write only to the PoC journal."""

    def __init__(self, prototype, legacy_journal: Path, sandbox_boundary: Path = BASE):
        self.prototype = prototype
        self.legacy_journal = Path(legacy_journal)
        boundary = Path(sandbox_boundary).resolve()
        journal = self.legacy_journal.resolve()
        if not journal.is_relative_to(boundary):
            raise ValueError("Legacy journal must be a synthetic file inside the sandbox")
        self.sandbox_boundary = boundary

    def read_legacy_operations(self):
        return read_operations(self.legacy_journal)

    def import_applied(self) -> dict[str, str]:
        """Import verified applied rows exactly once, without editing legacy history."""
        proto = self.prototype
        existing = {
            event.get("legacy_source_id"): event["id"]
            for event in proto._events()
            if event.get("event") == "register" and event.get("legacy_source_id")
        }
        imported: dict[str, str] = {}
        for legacy_id, item in self.read_legacy_operations().items():
            if item.get("event") != "applied" or legacy_id in existing:
                continue
            original = item.get("old_name")
            renamed = item.get("new_name")
            category = item.get("category")
            digest = item.get("sha256")
            if (
                not isinstance(original, str) or Path(original).name != original
                or not isinstance(renamed, str) or Path(renamed).name != renamed
                or category not in MANAGED_CATEGORIES
                or not isinstance(digest, str)
            ):
                continue
            current = proto.ROOT / "Category" / renamed
            try:
                dev, ino, actual_digest = proto._identity(current)
            except (OSError, RuntimeError):
                continue
            if actual_digest != digest:
                continue

            # The engine journal has no persisted file ID. Snapshot it at import;
            # the PoC then requires the same inode and digest on every operation.
            proto_id = uuid.uuid5(uuid.NAMESPACE_URL, f"tactra-legacy:{legacy_id}").hex
            proto._append({
                "event": "register",
                "id": proto_id,
                "time": time.time(),
                "original_name": original,
                "renamed_name": renamed,
                "initial_location": "Category",
                "dev": dev,
                "ino": ino,
                "sha256": digest,
                "can_rename": original != renamed,
                "can_move": True,
                "name_is_renamed": original != renamed,
                "is_categorized": True,
                "legacy_source_id": legacy_id,
                "legacy_category": category,
            })
            existing[legacy_id] = proto_id
            imported[legacy_id] = proto_id
        return imported


class WatcherGuard:
    """Test seam: keep imported legacy files from being sorted a second time."""

    def __init__(self, prototype, controller):
        self.prototype = prototype
        self.controller = controller

    def should_sort(self, path: Path) -> bool:
        path = Path(path)
        if path.parent != self.prototype.ROOT / "Downloads":
            return False
        for record in self.controller.refresh().values():
            if not record.get("legacy_source_id"):
                continue
            if self.prototype._matches(path, record):
                return False
        return True
