#!/opt/homebrew/bin/python3.12
"""Durable append-only journal shared by SmartDownloads-Lab rename tools."""

from datetime import datetime, timezone
import fcntl
import json
import os
from pathlib import Path
import re
import stat

HOME = Path.home()
LAB = Path(os.environ.get("SMART_DOWNLOADS_DATA", HOME / ".local/share/smart-downloads"))
HISTORY = LAB / "rename_history.jsonl"
EVENTS = {
    "planned", "applied", "failed", "undo_planned", "undone", "undo_failed",
    "independent_planned", "independent_committed", "independent_aborted",
    "history_cleared",
}
_SHA256 = re.compile(r"[0-9a-f]{64}\Z")


def timestamp():
    return datetime.now(timezone.utc).isoformat()


def append_event(journal, operation_id, event, **fields):
    """Append one complete record and flush both file data and first creation."""
    if not isinstance(operation_id, str) or not operation_id:
        raise ValueError("Пустой ID операции")
    if event not in EVENTS:
        raise ValueError(f"Недопустимое событие журнала: {event}")
    record = {"id": operation_id, "timestamp": timestamp(), "event": event, **fields}
    payload = (json.dumps(record, ensure_ascii=False, separators=(",", ":")) + "\n").encode("utf-8")
    journal = Path(journal)
    if journal.is_symlink():
        raise RuntimeError(f"Журнал недоступен или является ссылкой: {journal}")
    journal.parent.mkdir(parents=True, exist_ok=True)
    flags = os.O_WRONLY | os.O_APPEND | os.O_CREAT
    if hasattr(os, "O_NOFOLLOW"):
        flags |= os.O_NOFOLLOW
    fd = os.open(journal, flags, 0o600)
    created = False
    try:
        fcntl.flock(fd, fcntl.LOCK_EX)
        descriptor_stat = os.fstat(fd)
        created = descriptor_stat.st_size == 0
        if not stat.S_ISREG(descriptor_stat.st_mode):
            raise RuntimeError(f"Журнал не является обычным файлом: {journal}")
        original_size = descriptor_stat.st_size
        view = memoryview(payload)
        try:
            while view:
                written = os.write(fd, view)
                if written <= 0:
                    raise OSError("Не удалось полностью записать строку журнала")
                view = view[written:]
            os.fsync(fd)
        except BaseException:
            # A caught write/fsync failure must not leave a torn JSON row that
            # prevents later history reads and safe Undo. The lock excludes
            # concurrent appenders while rolling this record back.
            try:
                os.ftruncate(fd, original_size)
                os.fsync(fd)
            except OSError:
                pass
            raise
        fcntl.flock(fd, fcntl.LOCK_UN)
    finally:
        os.close(fd)
    if created:
        directory_fd = os.open(journal.parent, os.O_RDONLY)
        try:
            os.fsync(directory_fd)
        finally:
            os.close(directory_fd)


def _validate_record(record, line_number):
    if not isinstance(record, dict):
        raise RuntimeError(f"Повреждён журнал, строка {line_number}: ожидался объект JSON")
    operation_id, event, stamp = record.get("id"), record.get("event"), record.get("timestamp")
    if not isinstance(operation_id, str) or not operation_id:
        raise RuntimeError(f"Повреждён журнал, строка {line_number}: неверный ID")
    if event not in EVENTS or not isinstance(stamp, str):
        raise RuntimeError(f"Повреждён журнал, строка {line_number}: неверное событие или время")
    if event == "planned":
        for field in ("old_name", "new_name", "sha256"):
            if not isinstance(record.get(field), str) or not record[field]:
                raise RuntimeError(f"Повреждён журнал, строка {line_number}: отсутствует {field}")
        if not _SHA256.fullmatch(record["sha256"]):
            raise RuntimeError(f"Повреждён журнал, строка {line_number}: неверный SHA-256")
    if "error" in record and not isinstance(record["error"], str):
        raise RuntimeError(f"Повреждён журнал, строка {line_number}: неверное описание ошибки")
    return record


def read_operations(journal=HISTORY):
    """Read and validate the append-only log; never hide torn or malformed rows."""
    journal = Path(journal)
    operations = {}
    if journal.is_symlink():
        raise RuntimeError(f"Журнал недоступен или является ссылкой: {journal}")
    if not journal.exists():
        return operations
    if not journal.is_file():
        raise RuntimeError(f"Журнал недоступен или является ссылкой: {journal}")
    flags = os.O_RDONLY
    if hasattr(os, "O_NOFOLLOW"):
        flags |= os.O_NOFOLLOW
    try:
        fd = os.open(journal, flags)
    except OSError as error:
        raise RuntimeError(f"Журнал недоступен: {journal}: {error}") from error
    try:
        if not stat.S_ISREG(os.fstat(fd).st_mode):
            raise RuntimeError(f"Журнал не является обычным файлом: {journal}")
        with os.fdopen(fd, "r", encoding="utf-8") as stream:
            fd = -1
            for line_number, line in enumerate(stream, 1):
                if not line.strip():
                    continue
                try:
                    record = json.loads(line)
                except (json.JSONDecodeError, UnicodeDecodeError) as error:
                    raise RuntimeError(f"Повреждён журнал, строка {line_number}: {error}") from error
                record = _validate_record(record, line_number)
                if record["event"] == "history_cleared":
                    operations.clear()
                    continue
                operation = operations.setdefault(record["id"], {"id": record["id"]})
                if record["event"] == "planned":
                    operation.setdefault("planned_timestamp", record["timestamp"])
                elif record["event"] == "applied":
                    operation["applied_timestamp"] = record["timestamp"]
                operation.update(record)
    finally:
        if fd >= 0:
            os.close(fd)
    return operations


# Compatibility names retained for earlier lab experiments.
def write_record(record):
    if not isinstance(record, dict):
        raise ValueError("Запись должна быть объектом")
    event = record.get("event")
    if event is None:
        status = record.get("status")
        event = {"pending": "planned", "completed": "applied", "undone": "undone", "failed": "failed"}.get(status)
    if not event:
        raise ValueError("В записи отсутствует событие")
    fields = {key: value for key, value in record.items() if key not in {"id", "event", "timestamp", "status"}}
    append_event(HISTORY, record.get("id"), event, **fields)


def create_operation(file, target):
    import hashlib
    import uuid
    digest = hashlib.sha256(file.read_bytes()).hexdigest()
    operation_id = uuid.uuid4().hex
    append_event(HISTORY, operation_id, "planned", old_name=file.name, new_name=target.name, sha256=digest)
    return operation_id


def update_status(operation_id, status):
    event = {"completed": "applied", "undone": "undone", "failed": "failed"}.get(status)
    if not event:
        raise ValueError("Недопустимый статус")
    append_event(HISTORY, operation_id, event)


if __name__ == "__main__":
    print("Модуль журнала загружен.")
    print("Путь к журналу:", HISTORY)
    print("Проверка: OK")
