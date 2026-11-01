#!/usr/bin/env python3
"""Isolated per-file name/location toggle demo for synthetic Downloads fixtures."""
from __future__ import annotations

import argparse
import ctypes
import fcntl
import hashlib
import json
import os
from pathlib import Path
import re
import stat
import threading
import time
import unicodedata
import uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

HERE = Path(__file__).resolve().parent
ROOT = HERE / "SandboxRoot"
JOURNAL = HERE / "events.jsonl"
LOCKS = HERE / "locks"
NAME_LOCKS: dict[str, threading.Lock] = {}
NAME_LOCKS_GUARD = threading.Lock()
_OP_ID = re.compile(r"[0-9a-f]{32}\Z")
_TEST_CATEGORY_EXTENSIONS = {
    "Изображения": {"jpg", "jpeg", "png", "gif", "heic", "webp"},
    "Видео": {"mp4", "mov", "m4v", "mkv", "avi", "webm"},
    "Документы": {"pdf", "doc", "docx", "txt", "rtf", "webarchive"},
}


def synthetic_category(name: str) -> str:
    extension = Path(name).suffix.lower().lstrip(".")
    return next((category for category, extensions in _TEST_CATEGORY_EXTENSIONS.items()
                 if extension in extensions), "Остальное")


def digest(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def _append(record: dict) -> None:
    JOURNAL.parent.mkdir(parents=True, exist_ok=True)
    flags = os.O_WRONLY | os.O_APPEND | os.O_CREAT | getattr(os, "O_NOFOLLOW", 0)
    fd = os.open(JOURNAL, flags, 0o600)
    try:
        if not stat.S_ISREG(os.fstat(fd).st_mode):
            raise RuntimeError("Журнал не является обычным файлом")
        fcntl.flock(fd, fcntl.LOCK_EX)
        before = os.fstat(fd).st_size
        payload = (json.dumps(record, ensure_ascii=False, separators=(",", ":")) + "\n").encode()
        try:
            view = memoryview(payload)
            while view:
                count = os.write(fd, view)
                if count <= 0:
                    raise OSError("неполная запись журнала")
                view = view[count:]
            os.fsync(fd)
        except BaseException:
            os.ftruncate(fd, before)
            os.fsync(fd)
            raise
        fcntl.flock(fd, fcntl.LOCK_UN)
    finally:
        os.close(fd)


def _events() -> list[dict]:
    if JOURNAL.is_symlink():
        raise RuntimeError("Журнал является симлинком")
    if not JOURNAL.exists():
        return []
    result = []
    with JOURNAL.open(encoding="utf-8") as f:
        for n, line in enumerate(f, 1):
            try:
                e = json.loads(line)
                if not isinstance(e, dict) or e.get("event") not in {"register", "planned", "committed", "aborted"}:
                    raise ValueError("unknown record")
                if not isinstance(e.get("id"), str) or not _OP_ID.fullmatch(e["id"]):
                    raise ValueError("invalid operation id")
                result.append(e)
            except Exception as exc:
                raise RuntimeError(f"Повреждён журнал, строка {n}: {exc}") from exc
    return result


def _exclusive_rename(src_dir_fd: int, src: str, dst_dir_fd: int, dst: str) -> None:
    if os.uname().sysname != "Darwin":
        raise RuntimeError("Для этого PoC требуется macOS renameatx_np(RENAME_EXCL)")
    libc = ctypes.CDLL(None, use_errno=True)
    fn = getattr(libc, "renameatx_np", None)
    if fn is None:
        raise RuntimeError("renameatx_np недоступен")
    fn.argtypes = (ctypes.c_int, ctypes.c_char_p, ctypes.c_int, ctypes.c_char_p, ctypes.c_uint)
    fn.restype = ctypes.c_int
    if fn(src_dir_fd, os.fsencode(src), dst_dir_fd, os.fsencode(dst), 0x00000004) != 0:
        e = ctypes.get_errno()
        raise OSError(e, os.strerror(e), dst)


def _identity(path: Path) -> tuple[int, int, str]:
    if path.is_symlink():
        raise RuntimeError(f"Симлинк запрещён: {path}")
    fd = os.open(path, os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0))
    try:
        s = os.fstat(fd)
        if not stat.S_ISREG(s.st_mode):
            raise RuntimeError(f"Не обычный файл: {path}")
        h = hashlib.sha256()
        os.lseek(fd, 0, os.SEEK_SET)
        while True:
            chunk = os.read(fd, 1024 * 1024)
            if not chunk:
                break
            h.update(chunk)
        after = os.fstat(fd)
        if (s.st_dev, s.st_ino, s.st_size, s.st_mtime_ns) != (after.st_dev, after.st_ino, after.st_size, after.st_mtime_ns):
            raise RuntimeError(f"Файл изменился во время проверки: {path}")
        return s.st_dev, s.st_ino, h.hexdigest()
    finally:
        os.close(fd)


def _safe_path(rel: str) -> Path:
    p = Path(rel)
    if p.is_absolute() or len(p.parts) != 2 or p.parts[0] not in {"Downloads", "Category"} or p.name in {"", ".", ".."}:
        raise RuntimeError(f"Недопустимый путь: {rel}")
    parent = ROOT / p.parts[0]
    if parent.is_symlink() or not parent.is_dir():
        raise RuntimeError(f"Каталог недоступен или является симлинком: {parent}")
    return parent / p.name


def _open_parent(label: str) -> tuple[int, int]:
    """Open ROOT and child by descriptor, refusing symlinked/replaced directories."""
    if ROOT.is_symlink() or not ROOT.is_dir():
        raise RuntimeError("Корень sandbox отсутствует или является симлинком")
    root_fd = os.open(ROOT, os.O_RDONLY | getattr(os, "O_DIRECTORY", 0) | getattr(os, "O_NOFOLLOW", 0))
    try:
        root_stat = os.fstat(root_fd)
        path_stat = os.stat(ROOT, follow_symlinks=False)
        if not stat.S_ISDIR(path_stat.st_mode) or (root_stat.st_dev, root_stat.st_ino) != (path_stat.st_dev, path_stat.st_ino):
            raise RuntimeError("Корень sandbox заменён")
        child_fd = os.open(label, os.O_RDONLY | getattr(os, "O_DIRECTORY", 0) | getattr(os, "O_NOFOLLOW", 0), dir_fd=root_fd)
        child = os.fstat(child_fd)
        entry = os.stat(label, dir_fd=root_fd, follow_symlinks=False)
        if not stat.S_ISDIR(entry.st_mode) or (child.st_dev, child.st_ino) != (entry.st_dev, entry.st_ino):
            os.close(child_fd)
            raise RuntimeError(f"Каталог {label} заменён")
        return root_fd, child_fd
    except BaseException:
        os.close(root_fd)
        raise


def _verify_parent(root_fd: int, child_fd: int, label: str) -> None:
    root_path = os.stat(ROOT, follow_symlinks=False)
    root_open = os.fstat(root_fd)
    entry = os.stat(label, dir_fd=root_fd, follow_symlinks=False)
    child = os.fstat(child_fd)
    if ((root_path.st_dev, root_path.st_ino) != (root_open.st_dev, root_open.st_ino)
        or not stat.S_ISDIR(entry.st_mode)
        or (entry.st_dev, entry.st_ino) != (child.st_dev, child.st_ino)):
        raise RuntimeError(f"Каталог {label} перемещён или заменён во время операции")


def _state(events: list[dict]) -> dict[str, dict]:
    records: dict[str, dict] = {}
    pending: dict[str, dict] = {}
    for e in events:
        op = e.get("id")
        if e["event"] == "register":
            records[op] = {k: v for k, v in e.items() if k not in {"event", "time"}}
            records[op]["name_is_renamed"] = bool(e.get("name_is_renamed", False))
            records[op]["is_categorized"] = bool(e.get("is_categorized", False))
        elif e["event"] == "planned":
            pending[op] = e
        elif e["event"] in {"committed", "aborted"}:
            r = records.get(op)
            if r is None:
                raise RuntimeError(f"Событие без регистрации: {op}")
            if e["event"] == "committed":
                r["name_is_renamed"] = e["name_is_renamed"]
                r["is_categorized"] = e["is_categorized"]
            pending.pop(op, None)
    for op, e in pending.items():
        r = records.get(op)
        if not r:
            continue
        # Intent is considered complete only if the exact file is at the exact target state.
        try:
            candidate = _safe_path(e["to"])
            candidate_matches = _matches(candidate, r)
        except (OSError, RuntimeError):
            candidate_matches = False
        staging = _safe_path(e["staging"])
        if candidate_matches:
            _append({"event": "committed", "id": op, "time": time.time(),
                     "name_is_renamed": e["name_is_renamed"], "is_categorized": e["is_categorized"],
                     "recovered": True})
            r["name_is_renamed"] = e["name_is_renamed"]
            r["is_categorized"] = e["is_categorized"]
        elif _matches(staging, r):
            original = _safe_path(e["from"])
            if not original.exists() and not original.is_symlink():
                src_root, src_fd = _open_parent(staging.parent.name)
                dst_root, dst_fd = _open_parent(original.parent.name)
                try:
                    _exclusive_rename(src_fd, staging.name, dst_fd, original.name)
                    _verify_parent(src_root, src_fd, staging.parent.name)
                    _verify_parent(dst_root, dst_fd, original.parent.name)
                    if not _matches(original, r):
                        raise RuntimeError("Не удалось подтвердить восстановленный файл")
                    _append({"event": "aborted", "id": op, "time": time.time(), "recovered": True})
                finally:
                    os.close(src_fd); os.close(src_root); os.close(dst_fd); os.close(dst_root)
            else:
                r["unavailable"] = "Staging найден, но исходное имя занято; восстановление вручную"
        elif _matches(_safe_path(e["from"]), r):
            _append({"event": "aborted", "id": op, "time": time.time(), "recovered": True})
        else:
            r["unavailable"] = "Прерванная операция не завершена; требуется ручная проверка"
    return records


def _matches(path: Path, record: dict) -> bool:
    try:
        dev, ino, sha = _identity(path)
        return (dev, ino, sha) == (record["dev"], record["ino"], record["sha256"])
    except (OSError, RuntimeError):
        return False


def register(original_name: str, renamed_name: str | None = None, initial: str = "Downloads", *,
             can_rename: bool = True, can_move: bool = True) -> str:
    """Register an existing synthetic fixture; no outside path is accepted."""
    if initial not in {"Downloads", "Category"}:
        raise ValueError("Некорректная категория")
    original_name = unicodedata.normalize("NFC", original_name)
    renamed_name = unicodedata.normalize("NFC", renamed_name or original_name)
    if Path(original_name).name != original_name or Path(renamed_name).name != renamed_name:
        raise ValueError("Разрешены только имена файлов")
    source = ROOT / initial / (original_name if initial == "Downloads" else renamed_name)
    dev, ino, sha = _identity(source)
    op = uuid.uuid4().hex
    _append({"event": "register", "id": op, "time": time.time(), "original_name": original_name,
             "renamed_name": renamed_name, "initial_location": initial, "dev": dev, "ino": ino, "sha256": sha,
             "can_rename": bool(can_rename), "can_move": bool(can_move),
             "category": synthetic_category(original_name),
             "name_is_renamed": initial == "Downloads" and source.name == renamed_name,
             "is_categorized": initial == "Category"})
    return op


class Controller:
    def __init__(self):
        self.records = _state(_events())

    def refresh(self):
        self.records = _state(_events())
        return self.records

    def available(self, op: str, axis: str) -> tuple[bool, str]:
        self.refresh()
        r = self.records[op]
        if r.get("unavailable"):
            return False, r["unavailable"]
        if axis == "name" and not r.get("can_rename", True):
            return False, "Для этой записи имя не менялось"
        if axis == "location" and not r.get("can_move", True):
            return False, "Для этой записи категория не менялась"
        name_flag = "name_is_renamed"
        move_flag = "is_categorized"
        current = ("Category" if r[move_flag] else "Downloads") + "/" + (r["renamed_name"] if r[name_flag] else r["original_name"])
        path = _safe_path(current)
        if not _matches(path, r):
            return False, "Файл, содержимое или inode изменились, либо файл перемещён извне"
        if axis == "name" and r["original_name"] == r["renamed_name"]:
            return False, "Имя не изменяется"
        return True, ""

    def toggle(self, op: str, axis: str) -> str:
        if axis not in {"name", "location"}:
            raise ValueError("axis должен быть name или location")
        with NAME_LOCKS_GUARD:
            lock = NAME_LOCKS.setdefault(op, threading.Lock())
        with lock:
            if LOCKS.is_symlink():
                raise RuntimeError("Папка блокировок является симлинком")
            LOCKS.mkdir(exist_ok=True)
            if LOCKS.is_symlink() or not LOCKS.is_dir():
                raise RuntimeError("Папка блокировок небезопасна")
            lock_path = LOCKS / (op + ".lock")
            fd_lock = os.open(lock_path, os.O_CREAT | os.O_RDWR | getattr(os, "O_NOFOLLOW", 0), 0o600)
            try:
                fcntl.flock(fd_lock, fcntl.LOCK_EX)
                self.refresh()
                ok, reason = self.available(op, axis)
                if not ok:
                    raise RuntimeError(reason)
                r = self.records[op]
                next_name = not r["name_is_renamed"] if axis == "name" else r["name_is_renamed"]
                next_loc = not r["is_categorized"] if axis == "location" else r["is_categorized"]
                base = "Category" if r["is_categorized"] else "Downloads"
                target_base = "Category" if next_loc else "Downloads"
                old_name = r["renamed_name"] if r["name_is_renamed"] else r["original_name"]
                new_name = r["renamed_name"] if next_name else r["original_name"]
                src_rel, dst_rel = f"{base}/{old_name}", f"{target_base}/{new_name}"
                src, dst = _safe_path(src_rel), _safe_path(dst_rel)
                staging_name = f".poc-{op[:8]}-{uuid.uuid4().hex[:8]}.pending"
                staging_rel = f"{base}/{staging_name}"
                dev, ino, sha = _identity(src)
                if (dev, ino, sha) != (r["dev"], r["ino"], r["sha256"]):
                    raise RuntimeError("Проверка inode/file ID или SHA-256 не пройдена")
                _append({"event": "planned", "id": op, "time": time.time(), "axis": axis, "from": src_rel,
                         "to": dst_rel, "staging": staging_rel, "name_is_renamed": next_name, "is_categorized": next_loc})
                src_root, src_fd = _open_parent(base)
                dst_root, dst_fd = _open_parent(target_base)
                try:
                    if not _matches(src, r):
                        raise RuntimeError("Источник изменился перед атомарным перемещением")
                    # Claim the exact checked inode under an unpredictable name before moving it.
                    _exclusive_rename(src_fd, src.name, src_fd, staging_name)
                    if not _matches(_safe_path(staging_rel), r):
                        try:
                            _exclusive_rename(src_fd, staging_name, src_fd, src.name)
                        except OSError as restore_error:
                            raise RuntimeError(f"Захваченная запись изменилась; файл оставлен в staging {staging_name}: {restore_error}")
                        raise RuntimeError("Захваченный файл не совпал с зарегистрированным inode/SHA-256")
                    _verify_parent(src_root, src_fd, base)
                    _verify_parent(dst_root, dst_fd, target_base)
                    try:
                        _exclusive_rename(src_fd, staging_name, dst_fd, dst.name)
                    except BaseException:
                        if not src.exists() and not src.is_symlink():
                            _exclusive_rename(src_fd, staging_name, src_fd, src.name)
                        raise
                    _verify_parent(src_root, src_fd, base)
                    _verify_parent(dst_root, dst_fd, target_base)
                finally:
                    os.close(src_fd)
                    os.close(src_root)
                    os.close(dst_fd)
                    os.close(dst_root)
                if not _matches(dst, r) or (src.exists() and os.path.samefile(src, dst)):
                    raise RuntimeError("Постпроверка не пройдена; операция оставлена для recovery")
                _append({"event": "committed", "id": op, "time": time.time(), "name_is_renamed": next_name,
                         "is_categorized": next_loc})
                self.records[op]["name_is_renamed"] = next_name
                self.records[op]["is_categorized"] = next_loc
                return f"{src_rel} → {dst_rel}"
            finally:
                fcntl.flock(fd_lock, fcntl.LOCK_UN)
                os.close(fd_lock)


def create_fixtures():
    """Create only synthetic files in this prototype's dedicated root."""
    for d in (ROOT / "Downloads", ROOT / "Category"):
        d.mkdir(parents=True, exist_ok=True)
    if JOURNAL.exists():
        return
    samples = [
        ("VID_20261026_001.mp4", "Короткий ролик — демо.mp4", b"synthetic rename-only fixture\n", True, False),
        ("IMG_20261026_001.png", "IMG_20261026_001.png", b"synthetic move-only fixture\n", False, True),
        ("clip_20261026_001.mp4", "Демо — оба действия.mp4", b"synthetic both-actions fixture\n", True, True),
        ("Уже понятное имя.txt", "Уже понятное имя.txt", b"synthetic unchanged-name fixture\n", False, True),
    ]
    for name, _, payload, _, _ in samples:
        p = ROOT / "Downloads" / name
        if not p.exists():
            p.write_bytes(payload)
    for old, new, _, can_rename, can_move in samples:
        register(old, new, can_rename=can_rename, can_move=can_move)


def _demo_server(port: int = 8765):
    create_fixtures()
    controller = Controller()
    class Handler(BaseHTTPRequestHandler):
        def _send(self, code: int, payload: bytes, content_type: str):
            self.send_response(code)
            self.send_header("Content-Type", content_type)
            self.send_header("Content-Length", str(len(payload)))
            self.send_header("Cache-Control", "no-store")
            self.send_header("X-Content-Type-Options", "nosniff")
            self.end_headers()
            self.wfile.write(payload)

        def log_message(self, _format, *_args):
            pass

        def do_GET(self):
            if self.path in {"/", "/index.html"}:
                self._send(200, (HERE / "demo.html").read_bytes(), "text/html; charset=utf-8")
            elif self.path == "/api/files":
                try:
                    rows = []
                    for op, r in controller.refresh().items():
                        name = r["renamed_name"] if r["name_is_renamed"] else r["original_name"]
                        location = r.get("category", "Остальное") if r["is_categorized"] else "Downloads"
                        name_ok, name_reason = controller.available(op, "name")
                        move_ok, move_reason = controller.available(op, "location")
                        rows.append({"id": op, "name": name, "location": location,
                                     "original_name": r["original_name"], "renamed_name": r["renamed_name"],
                                     "can_rename": r.get("can_rename", True), "can_move": r.get("can_move", True),
                                     "name_is_renamed": r["name_is_renamed"], "is_categorized": r["is_categorized"],
                                     "name_ok": name_ok, "name_reason": name_reason,
                                     "move_ok": move_ok, "move_reason": move_reason})
                    self._send(200, json.dumps(rows, ensure_ascii=False).encode(), "application/json; charset=utf-8")
                except Exception as e:
                    self._send(500, json.dumps({"error": str(e)}, ensure_ascii=False).encode(), "application/json; charset=utf-8")
            else:
                self._send(404, b"Not found", "text/plain; charset=utf-8")

        def do_POST(self):
            if self.path != "/api/toggle":
                self._send(404, b"Not found", "text/plain; charset=utf-8")
                return
            try:
                size = int(self.headers.get("Content-Length", "0"))
                if size < 1 or size > 4096:
                    raise ValueError("Некорректный размер запроса")
                data = json.loads(self.rfile.read(size))
                op, axis = data.get("id"), data.get("axis")
                if not isinstance(op, str) or axis not in {"name", "location"} or op not in controller.records:
                    raise ValueError("Неизвестная запись или действие")
                result = controller.toggle(op, axis)
                body = json.dumps({"ok": True, "message": result}, ensure_ascii=False).encode()
                self._send(200, body, "application/json; charset=utf-8")
            except Exception as e:
                body = json.dumps({"ok": False, "error": str(e)}, ensure_ascii=False).encode()
                self._send(409, body, "application/json; charset=utf-8")

    return ThreadingHTTPServer(("127.0.0.1", port), Handler)


def demo(port: int = 8765):
    server = _demo_server(port=port)
    print(f"Локальное sandbox demo: http://127.0.0.1:{server.server_port}/ (Ctrl-C для остановки)")
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        print("\nДемо остановлено")
    finally:
        server.server_close()


if __name__ == "__main__":
    p = argparse.ArgumentParser()
    p.add_argument("--init", action="store_true", help="создать синтетические фикстуры")
    p.add_argument("--demo", action="store_true", help="открыть кнопочный UI")
    p.add_argument("--port", type=int, default=8765, help="localhost порт demo (по умолчанию: 8765)")
    a = p.parse_args()
    if a.init:
        create_fixtures()
        print(f"Созданы синтетические фикстуры в {ROOT}")
    elif a.demo:
        demo(a.port)
    else:
        print(f"Sandbox root: {ROOT}\nЗапуск: python3 {Path(__file__).name} --demo")
