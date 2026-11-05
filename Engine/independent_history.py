"""Independent name/location undo for sorter operations with durable identity metadata."""
from __future__ import annotations

import fcntl
import ctypes
import hashlib
import json
import math
import os
from pathlib import Path
import plistlib
import posixpath
import re
import struct
import stat
import unicodedata
import uuid

from rename_journal import append_event, read_operations
from rename_policy import is_rename_allowed

_FILE_ID = re.compile(r"[0-9]+:[0-9]+\Z")
_SHA256 = re.compile(r"[0-9a-f]{64}\Z")
_OP_ID = re.compile(r"[0-9a-f]{32}\Z")
_PERSISTENT_FILE_ID = re.compile(r"[0-9a-f]{32}:[0-9]+:[0-9]+\Z")
CURRENT_VERSION = 3
SUPPORTED_VERSIONS = {1, 2, CURRENT_VERSION}
_NOFOLLOW = getattr(os, "O_NOFOLLOW", 0)
_DIR_FLAGS = os.O_RDONLY | getattr(os, "O_DIRECTORY", 0) | _NOFOLLOW

_ATTR_CMN_FILEID = 0x02000000
_ATTR_VOL_UUID = 0x00040000
_ATTR_VOL_CAPABILITIES = 0x00020000
_VOL_CAP_FMT_PERSISTENTOBJECTIDS = 0x00000001
_VOL_CAP_FMT_64BIT_OBJECT_IDS = 0x00020000
_FSOPT_NOFOLLOW = 0x00000001


class _AttrList(ctypes.Structure):
    _fields_ = [
        ("bitmapcount", ctypes.c_uint16), ("reserved", ctypes.c_uint16),
        ("commonattr", ctypes.c_uint32), ("volattr", ctypes.c_uint32),
        ("dirattr", ctypes.c_uint32), ("fileattr", ctypes.c_uint32),
        ("forkattr", ctypes.c_uint32),
    ]


def _get_fd_attributes(fd: int, *, commonattr=0, volattr=0):
    """Read one fixed-size Darwin attribute group from an already-open file."""
    try:
        function = ctypes.CDLL(None, use_errno=True).fgetattrlist
    except (AttributeError, OSError):
        return None
    attributes = _AttrList(5, 0, commonattr, volattr, 0, 0, 0)
    buffer = ctypes.create_string_buffer(64)
    function.argtypes = [
        ctypes.c_int, ctypes.POINTER(_AttrList), ctypes.c_void_p,
        ctypes.c_size_t, ctypes.c_uint,
    ]
    function.restype = ctypes.c_int
    if function(fd, ctypes.byref(attributes), buffer,
                len(buffer), _FSOPT_NOFOLLOW) != 0:
        return None
    length = int.from_bytes(buffer.raw[:4], byteorder=os.sys.byteorder)
    if length < 4 or length > len(buffer):
        return None
    return buffer.raw[4:length]


def _persistent_file_id(fd: int, file_stat) -> str | None:
    """Return volume UUID, persistent object ID, and creation time when supported."""
    file_id_data = _get_fd_attributes(fd, commonattr=_ATTR_CMN_FILEID)
    if file_id_data is None or len(file_id_data) != 8:
        return None
    object_id = int.from_bytes(file_id_data, byteorder=os.sys.byteorder)
    if object_id != file_stat.st_ino:
        return None

    capabilities = _get_fd_attributes(fd, volattr=_ATTR_VOL_CAPABILITIES)
    if capabilities is None or len(capabilities) != 32:
        return None
    values = struct.unpack("=8I", capabilities)
    supported, valid = values[:4], values[4:]
    required = _VOL_CAP_FMT_PERSISTENTOBJECTIDS | _VOL_CAP_FMT_64BIT_OBJECT_IDS
    if valid[0] & required != required or supported[0] & required != required:
        return None

    volume_uuid = _get_fd_attributes(fd, volattr=_ATTR_VOL_UUID)
    if volume_uuid is None or len(volume_uuid) != 16 or volume_uuid == bytes(16):
        return None
    birthtime = getattr(file_stat, "st_birthtime", None)
    if not isinstance(birthtime, (int, float)) or not math.isfinite(birthtime) or birthtime <= 0:
        return None
    birthtime_ns = int(round(birthtime * 1_000_000_000))
    return f"{volume_uuid.hex()}:{object_id}:{birthtime_ns}"


def _bundle_link_stays_inside(relative_path: str, target: str) -> bool:
    if not target or target.startswith("/") or "\x00" in target:
        return False
    resolved = posixpath.normpath(posixpath.join(posixpath.dirname(relative_path), target))
    return resolved not in {"..", "."} and not resolved.startswith("../")


def _stat_signature(value):
    return (value.st_dev, value.st_ino, value.st_mode, value.st_size,
            value.st_mtime_ns)


def _tree_digest_fd(directory_fd: int, relative: str = "") -> tuple[str, int]:
    """Hash a bundle and sum logical regular-file bytes without following links."""
    digest = hashlib.sha256()
    logical_size = 0
    directory_before = os.fstat(directory_fd)
    if not stat.S_ISDIR(directory_before.st_mode):
        raise RuntimeError("Элемент пакета приложения заменён не каталогом")
    for name in sorted(os.listdir(directory_fd), key=lambda value: (value.casefold(), value)):
        if name in {"", ".", ".."} or "/" in name or "\\" in name:
            raise RuntimeError("Некорректное имя внутри пакета приложения")
        child_relative = f"{relative}/{name}" if relative else name
        before = os.stat(name, dir_fd=directory_fd, follow_symlinks=False)
        node = {"path": child_relative, "mode": stat.S_IMODE(before.st_mode),
                "size": before.st_size, "mtime_ns": before.st_mtime_ns}
        kind = stat.S_IFMT(before.st_mode)
        if kind == stat.S_IFDIR:
            child_fd = os.open(name, _DIR_FLAGS, dir_fd=directory_fd)
            try:
                opened = os.fstat(child_fd)
                if _stat_signature(before) != _stat_signature(opened):
                    raise RuntimeError("Пакет приложения изменился во время проверки")
                node["kind"] = "directory"
                child_digest, child_size = _tree_digest_fd(child_fd, child_relative)
                node["children"] = child_digest
                logical_size += child_size
                if _stat_signature(opened) != _stat_signature(os.fstat(child_fd)):
                    raise RuntimeError("Пакет приложения изменился во время проверки")
            finally:
                os.close(child_fd)
        elif kind == stat.S_IFREG:
            if before.st_size < 0:
                raise RuntimeError("Пакет приложения содержит файл с недопустимым размером")
            child_fd = os.open(name, os.O_RDONLY | _NOFOLLOW, dir_fd=directory_fd)
            try:
                opened = os.fstat(child_fd)
                if _stat_signature(before) != _stat_signature(opened):
                    raise RuntimeError("Файл пакета приложения заменён во время проверки")
                content = hashlib.sha256()
                for chunk in iter(lambda: os.read(child_fd, 1024 * 1024), b""):
                    content.update(chunk)
                after = os.fstat(child_fd)
                current_entry = os.stat(name, dir_fd=directory_fd, follow_symlinks=False)
                if (_stat_signature(opened) != _stat_signature(after)
                        or _stat_signature(after) != _stat_signature(current_entry)):
                    raise RuntimeError("Файл пакета приложения изменился во время проверки")
                node["kind"] = "file"
                node["sha256"] = content.hexdigest()
                logical_size += after.st_size
            finally:
                os.close(child_fd)
        elif kind == stat.S_IFLNK:
            target = os.readlink(name, dir_fd=directory_fd)
            if not _bundle_link_stays_inside(child_relative, target):
                raise RuntimeError("Ссылка пакета приложения выходит за его пределы")
            if _stat_signature(before) != _stat_signature(os.stat(name, dir_fd=directory_fd, follow_symlinks=False)):
                raise RuntimeError("Ссылка пакета приложения изменилась во время проверки")
            node["kind"] = "symlink"
            node["target"] = target
        else:
            raise RuntimeError("Пакет приложения содержит неподдерживаемый специальный файл")
        digest.update(json.dumps(node, ensure_ascii=False, sort_keys=True,
                                 separators=(",", ":")).encode("utf-8"))
        digest.update(b"\n")
    if _stat_signature(directory_before) != _stat_signature(os.fstat(directory_fd)):
        raise RuntimeError("Структура пакета приложения изменилась во время проверки")
    return digest.hexdigest(), logical_size


def _validate_bundle_tree_fd(directory_fd: int, relative: str = ""):
    """Check package nodes and link containment without reading app payload bytes."""
    before_directory = os.fstat(directory_fd)
    for name in sorted(os.listdir(directory_fd), key=lambda value: (value.casefold(), value)):
        if name in {"", ".", ".."} or "/" in name or "\\" in name:
            raise RuntimeError("Некорректное имя внутри пакета приложения")
        relative_path = f"{relative}/{name}" if relative else name
        before = os.stat(name, dir_fd=directory_fd, follow_symlinks=False)
        kind = stat.S_IFMT(before.st_mode)
        if kind == stat.S_IFDIR:
            child_fd = os.open(name, _DIR_FLAGS, dir_fd=directory_fd)
            try:
                if _stat_signature(before) != _stat_signature(os.fstat(child_fd)):
                    raise RuntimeError("Пакет приложения изменился во время проверки")
                _validate_bundle_tree_fd(child_fd, relative_path)
            finally:
                os.close(child_fd)
        elif kind == stat.S_IFREG:
            pass
        elif kind == stat.S_IFLNK:
            target = os.readlink(name, dir_fd=directory_fd)
            if not _bundle_link_stays_inside(relative_path, target):
                raise RuntimeError("Ссылка пакета приложения выходит за его пределы")
        else:
            raise RuntimeError("Пакет приложения содержит неподдерживаемый специальный файл")
        after = os.stat(name, dir_fd=directory_fd, follow_symlinks=False)
        if _stat_signature(before) != _stat_signature(after):
            raise RuntimeError("Пакет приложения изменился во время проверки")
    if _stat_signature(before_directory) != _stat_signature(os.fstat(directory_fd)):
        raise RuntimeError("Пакет приложения изменился во время проверки")


def _validate_app_bundle_fd(root_fd: int, name: str):
    if not name.lower().endswith(".app"):
        raise RuntimeError("Пакет должен иметь расширение .app")
    contents_fd = os.open("Contents", _DIR_FLAGS, dir_fd=root_fd)
    try:
        info_fd = os.open("Info.plist", os.O_RDONLY | _NOFOLLOW, dir_fd=contents_fd)
        try:
            info_stat = os.fstat(info_fd)
            if not stat.S_ISREG(info_stat.st_mode) or info_stat.st_size > 8 * 1024 * 1024:
                raise RuntimeError("Info.plist приложения имеет небезопасный формат")
            raw = bytearray()
            while len(raw) <= 8 * 1024 * 1024:
                chunk = os.read(info_fd, 64 * 1024)
                if not chunk:
                    break
                raw.extend(chunk)
            if len(raw) > 8 * 1024 * 1024 or _stat_signature(info_stat) != _stat_signature(os.fstat(info_fd)):
                raise RuntimeError("Info.plist изменился во время проверки")
        finally:
            os.close(info_fd)
    finally:
        os.close(contents_fd)
    info = plistlib.loads(bytes(raw))
    executable = info.get("CFBundleExecutable") if isinstance(info, dict) else None
    if (not isinstance(info, dict) or info.get("CFBundlePackageType") != "APPL"
            or not isinstance(executable, str) or executable in {"", ".", ".."}
            or "/" in executable or "\\" in executable):
        raise RuntimeError("Info.plist не описывает полноценное приложение macOS")
    contents_fd = os.open("Contents", _DIR_FLAGS, dir_fd=root_fd)
    try:
        macos_fd = os.open("MacOS", _DIR_FLAGS, dir_fd=contents_fd)
        try:
            executable_fd = os.open(executable, os.O_RDONLY | _NOFOLLOW, dir_fd=macos_fd)
            try:
                executable_stat = os.fstat(executable_fd)
                if (not stat.S_ISREG(executable_stat.st_mode)
                        or not (executable_stat.st_mode & 0o111)):
                    raise RuntimeError("Исполняемый файл приложения отсутствует или не исполняемый")
            finally:
                os.close(executable_fd)
        finally:
            os.close(macos_fd)
    finally:
        os.close(contents_fd)


def is_valid_app_bundle(path: Path) -> bool:
    path = Path(path)
    if not path.name.lower().endswith(".app"):
        return False
    try:
        fd = os.open(path, os.O_RDONLY | getattr(os, "O_DIRECTORY", 0) | _NOFOLLOW)
        try:
            _validate_app_bundle_fd(fd, path.name)
            _validate_bundle_tree_fd(fd)
        finally:
            os.close(fd)
        return True
    except (OSError, RuntimeError, ValueError, plistlib.InvalidFileException):
        return False


def app_bundle_snapshot(path: Path, bundle_name: str | None = None, *, include_logical_size=False):
    path = Path(path)
    fd = os.open(path, os.O_RDONLY | getattr(os, "O_DIRECTORY", 0) | _NOFOLLOW)
    try:
        return _app_bundle_snapshot_fd(fd, bundle_name or path.name, include_logical_size=include_logical_size)
    finally:
        os.close(fd)


def _app_bundle_snapshot_fd(fd: int, bundle_name: str, *, include_logical_size=False):
    root_stat = os.fstat(fd)
    if not stat.S_ISDIR(root_stat.st_mode):
        raise RuntimeError("Пакет приложения не является каталогом")
    _validate_app_bundle_fd(fd, bundle_name)
    tree_digest, logical_size = _tree_digest_fd(fd)
    if _stat_signature(root_stat) != _stat_signature(os.fstat(fd)):
        raise RuntimeError("Пакет приложения изменился во время проверки")
    snapshot = (f"{root_stat.st_dev}:{root_stat.st_ino}", tree_digest,
                _persistent_file_id(fd, root_stat))
    return snapshot + (logical_size,) if include_logical_size else snapshot


def _identity_snapshot(path: Path, file_kind: str | None = None, bundle_name: str | None = None):
    path = Path(path)
    entry = path.lstat()
    if stat.S_ISDIR(entry.st_mode):
        if file_kind == "regular" or (file_kind is None and not path.name.lower().endswith(".app") and not bundle_name):
            raise RuntimeError(f"Ожидался обычный файл: {path.name}")
        return app_bundle_snapshot(path, bundle_name)
    fd = os.open(path, os.O_RDONLY | _NOFOLLOW)
    try:
        before = os.fstat(fd)
        if not stat.S_ISREG(before.st_mode):
            raise RuntimeError(f"Это не обычный файл: {path.name}")
        persistent_id = _persistent_file_id(fd, before)
        digest = hashlib.sha256()
        os.lseek(fd, 0, os.SEEK_SET)
        for chunk in iter(lambda: os.read(fd, 1024 * 1024), b""):
            digest.update(chunk)
        after = os.fstat(fd)
        if (before.st_dev, before.st_ino, before.st_size, before.st_mtime_ns) != (
            after.st_dev, after.st_ino, after.st_size, after.st_mtime_ns
        ):
            raise RuntimeError(f"Файл изменился во время проверки: {path.name}")
        return f"{before.st_dev}:{before.st_ino}", digest.hexdigest(), persistent_id
    finally:
        os.close(fd)


def _identity(path: Path):
    runtime_id, digest, _persistent_id = _identity_snapshot(path)
    return runtime_id, digest


def _snapshot_matches(snapshot, operation: dict) -> bool:
    runtime_id, digest, persistent_id = snapshot
    if digest != operation.get("sha256"):
        return False
    expected_persistent_id = operation.get("persistent_file_id")
    if expected_persistent_id is not None:
        return persistent_id is not None and persistent_id == expected_persistent_id
    return runtime_id == operation.get("file_id")


def _matches(path: Path, operation: dict) -> bool:
    try:
        return _snapshot_matches(
            _identity_snapshot(path, operation.get("file_kind", "regular"), operation.get("old_name")),
            operation,
        )
    except (OSError, RuntimeError):
        return False


def _verified_runtime_file_id(path: Path, operation: dict) -> str:
    """Capture the runtime ID that the atomic move must continue to check."""
    snapshot = _identity_snapshot(path, operation.get("file_kind", "regular"), operation.get("old_name"))
    if not _snapshot_matches(snapshot, operation):
        raise RuntimeError("Файл, содержимое или постоянный идентификатор изменились; действие заблокировано")
    return snapshot[0]


def _safe_relative(value: str, categories: set[str]) -> tuple[str, str]:
    path = Path(value)
    if (path.is_absolute() or len(path.parts) != 2 or path.name in {"", ".", ".."}
            or "/" in path.name or "\\" in path.name
            or path.parts[0] not in categories | {"Downloads"}):
        raise RuntimeError(f"Недопустимый путь операции: {value}")
    return path.parts[0], path.name


def _path(root: Path, relative: str, categories: set[str]) -> Path:
    location, name = _safe_relative(relative, categories)
    directory = root if location == "Downloads" else root / location
    if root.is_symlink() or not root.is_dir() or directory.is_symlink():
        raise RuntimeError(f"Каталог операции недоступен или является ссылкой: {directory}")
    if location != "Downloads" and directory.exists() and not directory.is_dir():
        raise RuntimeError(f"Путь категории занят не каталогом: {directory}")
    return directory / name


def _sync_directory(directory: Path):
    fd = os.open(directory, _DIR_FLAGS)
    try:
        os.fsync(fd)
    finally:
        os.close(fd)


def _rename_same_directory(sorter, root: Path, source: Path, target: Path,
                           operation: dict, staging_name: str, expected_runtime_id: str):
    if source.parent != target.parent:
        raise RuntimeError("Переименование внутри одной папки обязательно")
    if source.parent == root:
        parent_fd = os.open(root, _DIR_FLAGS)
        root_fd = None
    else:
        root_fd = os.open(root, _DIR_FLAGS)
        try:
            parent_fd = os.open(source.parent.name, _DIR_FLAGS, dir_fd=root_fd)
        except BaseException:
            os.close(root_fd)
            raise
    descriptor = None
    try:
        descriptor = os.open(source.name, os.O_RDONLY | _NOFOLLOW, dir_fd=parent_fd)
        opened = os.fstat(descriptor)
        identity = f"{opened.st_dev}:{opened.st_ino}"
        if not stat.S_ISREG(opened.st_mode) or identity != expected_runtime_id:
            raise RuntimeError("Файл заменён перед переименованием")
        persistent_id = _persistent_file_id(descriptor, opened)
        expected_persistent_id = operation.get("persistent_file_id")
        if expected_persistent_id is not None and persistent_id != expected_persistent_id:
            raise RuntimeError("Постоянный идентификатор файла изменился перед переименованием")
        if expected_persistent_id is None and identity != operation.get("file_id"):
            raise RuntimeError("Файл заменён перед переименованием")
        if sorter._hash_open_file(descriptor) != operation["sha256"]:
            raise RuntimeError("SHA-256 файла изменился перед переименованием")
        sorter._rename_exclusive(source.name, staging_name, parent_fd, parent_fd)
        staged = os.stat(staging_name, dir_fd=parent_fd, follow_symlinks=False)
        if f"{staged.st_dev}:{staged.st_ino}" != expected_runtime_id or sorter._hash_open_file(descriptor) != operation["sha256"]:
            sorter._rename_exclusive(staging_name, source.name, parent_fd, parent_fd)
            raise RuntimeError("Файл изменился при атомарном захвате")
        try:
            sorter._rename_exclusive(staging_name, target.name, parent_fd, parent_fd)
        except BaseException:
            sorter._rename_exclusive(staging_name, source.name, parent_fd, parent_fd)
            raise
        final = os.stat(target.name, dir_fd=parent_fd, follow_symlinks=False)
        if f"{final.st_dev}:{final.st_ino}" != expected_runtime_id or sorter._hash_open_file(descriptor) != operation["sha256"]:
            try:
                sorter._rename_exclusive(target.name, source.name, parent_fd, parent_fd)
            except OSError as error:
                raise RuntimeError(f"Проверка не прошла; файл сохранён по пути {target}") from error
            raise RuntimeError("SHA-256 или файловый идентификатор изменились во время переименования")
        os.fsync(parent_fd)
    finally:
        if descriptor is not None:
            os.close(descriptor)
        os.close(parent_fd)
        if root_fd is not None:
            os.close(root_fd)


def _move(sorter, root: Path, source: Path, target: Path, operation: dict,
          staging_name: str):
    expected_runtime_id = _verified_runtime_file_id(source, operation)
    if operation.get("file_kind") == "app_bundle":
        sorter.move_without_overwrite(
            source, target, operation["sha256"], expected_file_id=expected_runtime_id,
            staging_name=staging_name, file_kind="app_bundle",
            bundle_name=operation.get("old_name", source.name),
        )
        _sync_directory(source.parent)
        if target.parent != source.parent:
            _sync_directory(target.parent)
        return
    if source.parent == target.parent:
        _rename_same_directory(sorter, root, source, target, operation, staging_name, expected_runtime_id)
    else:
        sorter.move_without_overwrite(
            source, target, operation["sha256"], expected_file_id=expected_runtime_id,
            staging_name=staging_name,
        )
        _sync_directory(source.parent)
        if target.parent != source.parent:
            _sync_directory(target.parent)


def _validate_operation(item: dict, categories: set[str]) -> bool:
    if item.get("independent_version") not in SUPPORTED_VERSIONS:
        return False
    if not _OP_ID.fullmatch(item.get("id", "")):
        return False
    if not _FILE_ID.fullmatch(item.get("file_id", "")) or not _SHA256.fullmatch(item.get("sha256", "")):
        return False
    persistent_file_id = item.get("persistent_file_id")
    if persistent_file_id is not None and not _PERSISTENT_FILE_ID.fullmatch(persistent_file_id):
        return False
    try:
        old_name, new_name = item.get("old_name"), item.get("new_name")
        if not isinstance(old_name, str) or old_name in {"", ".", ".."} or Path(old_name).name != old_name or "\\" in old_name:
            return False
        if not isinstance(new_name, str) or new_name in {"", ".", ".."} or Path(new_name).name != new_name or "\\" in new_name:
            return False
        if item.get("category") not in categories:
            return False
        file_kind = item.get("file_kind", "regular")
        if file_kind not in {"regular", "app_bundle"}:
            return False
        if file_kind == "app_bundle" and item.get("category") != "Программы":
            return False
        return True
    except (TypeError, ValueError):
        return False


def _lock(journal: Path, operation_id: str):
    if not _OP_ID.fullmatch(operation_id):
        raise RuntimeError("Некорректный ID операции")
    journal = Path(journal)
    parent = journal.parent
    if parent.is_symlink() or not parent.is_dir():
        raise RuntimeError("Каталог журнала недоступен или является ссылкой")
    if journal.exists() and (journal.is_symlink() or not journal.is_file()):
        raise RuntimeError("Журнал недоступен или является ссылкой")
    directory = parent / ".independent-undo-locks"
    if directory.is_symlink():
        raise RuntimeError("Каталог блокировок является ссылкой")
    directory.mkdir(exist_ok=True)
    fd = os.open(directory / f"{operation_id}.lock", os.O_CREAT | os.O_RDWR | _NOFOLLOW, 0o600)
    fcntl.flock(fd, fcntl.LOCK_EX)
    return fd


def _current_paths(root: Path, item: dict, categories: set[str]):
    renamed = bool(item.get("name_is_renamed"))
    categorized = bool(item.get("is_categorized"))
    current_name = (item.get("manual_name") or item["new_name"]) if renamed else item["old_name"]
    current_location = item["category"] if categorized else "Downloads"
    return current_name, current_location, _path(root, f"{current_location}/{current_name}", categories)


def _has_confirmed_category_route(item: dict, categories: set[str]) -> bool:
    category = item.get("category")
    if category not in categories:
        return False
    if category != "Остальное":
        return True
    # "Other" has no extension-derived route. Only the visible, non-cleared
    # journal operation that originally moved the item there can authorize it.
    return (item.get("original_location") == "Downloads"
            and item.get("target_location") == category)


def _recover_pending(sorter, root: Path, journal: Path, item: dict, categories: set[str]):
    source = _path(root, item["independent_from_path"], categories)
    target = _path(root, item["independent_to_path"], categories)
    staging = _path(root, item["independent_staging_path"], categories)
    if _matches(target, item):
        fields = {
            "name_is_renamed": item["independent_name_is_renamed"],
            "is_categorized": item["independent_is_categorized"],
            "recovered": True,
        }
        if item.get("independent_manual_name"):
            fields["manual_name"] = item["independent_manual_name"]
        append_event(journal, item["id"], "independent_committed", **fields)
        return None
    if _matches(staging, item):
        if source.exists() or source.is_symlink():
            return f"Восстановление приостановлено: исходный путь занят, файл сохранён в {staging.name}"
        recovery = dict(item)
        _move(sorter, root, staging, source, recovery, f".silowell-recover-{uuid.uuid4().hex}.pending")
        append_event(journal, item["id"], "independent_aborted",
                     name_is_renamed=item["name_is_renamed"],
                     is_categorized=item["is_categorized"], recovered=True)
        return None
    if _matches(source, item):
        append_event(journal, item["id"], "independent_aborted",
                     name_is_renamed=item["name_is_renamed"],
                     is_categorized=item["is_categorized"], recovered=True)
        return None
    return "Прерванная операция не найдена по ожидаемому пути; требуется ручная проверка"


def _recover_all(sorter, root: Path, journal: Path, categories: set[str]):
    operations = read_operations(journal)
    recovery_errors = {}
    for operation_id, item in operations.items():
        if item.get("event") != "independent_planned" or not _validate_operation(item, categories):
            continue
        lock_fd = _lock(Path(journal), operation_id)
        try:
            current = read_operations(journal).get(operation_id)
            if current and current.get("event") == "independent_planned":
                reason = _recover_pending(sorter, root, Path(journal), current, categories)
                if reason:
                    recovery_errors[operation_id] = reason
        finally:
            fcntl.flock(lock_fd, fcntl.LOCK_UN)
            os.close(lock_fd)
    return read_operations(journal), recovery_errors


def _status(sorter, root: Path, item: dict, categories: set[str], recovery_errors: dict):
    current_name, current_location, current_path = _current_paths(root, item, categories)
    valid = _matches(current_path, item)
    if item.get("event") not in {"applied", "independent_committed", "independent_aborted"}:
        valid = False
    common_reason = recovery_errors.get(item["id"])
    if not valid and not common_reason:
        common_reason = "Файл, содержимое или файловый идентификатор изменились либо файл перемещён извне"
    has_proposed_name = item["old_name"] != item["new_name"]
    has_manual_name = bool(item.get("manual_name"))
    can_rename = has_proposed_name or has_manual_name
    manual_rename_allowed = is_rename_allowed(item["old_name"])
    can_move = item["category"] != "Downloads"
    name_reason = "" if valid else (common_reason or "")
    location_reason = "" if valid else (common_reason or "")
    name_available = valid
    location_available = valid and can_move and _has_confirmed_category_route(item, categories)
    if name_available:
        if not can_rename:
            if manual_rename_allowed:
                name_reason = "Для имени не было предложения; задайте имя вручную"
            else:
                name_available = False
                name_reason = "Переименование недоступно для этого типа"
        else:
            next_name = item["old_name"] if item.get("name_is_renamed") else (item.get("manual_name") or item["new_name"])
            destination = current_path.with_name(next_name)
            if destination != current_path and (destination.exists() or destination.is_symlink()):
                name_available = False
                name_reason = f"Целевой путь занят: {destination.name}"
    if location_available:
        location = "Downloads" if item.get("is_categorized") else item["category"]
        destination = _path(root, f"{location}/{current_name}", categories)
        if destination.exists() or destination.is_symlink():
            location_available = False
            location_reason = f"Целевой путь занят: {destination.name}"
    if item["category"] == "Остальное" and not _has_confirmed_category_route(item, categories):
        location_reason = "Для этого файла нет подтверждённого маршрута в категорию «Остальное»"
    elif not can_move:
        location_reason = "Расположение не менялось"
    return {
        "id": item["id"], "old_name": item["old_name"], "new_name": item["new_name"],
        "manual_name": item.get("manual_name", ""), "category": item["category"],
        "timestamp": item.get("applied_timestamp") or item.get("timestamp", ""),
        "event": item.get("event", "planned"), "undoable": False,
        "independent_version": item.get("independent_version", 1), "file_id": item["file_id"],
        "current_name": current_name, "current_location": current_location,
        "current_path": str(current_path),
        "name_is_renamed": bool(item.get("name_is_renamed")),
        "is_categorized": bool(item.get("is_categorized")),
        "name_action_available": bool(name_available), "name_reason": name_reason,
        "needs_manual_name": not can_rename and manual_rename_allowed,
        "location_action_available": bool(location_available), "location_reason": location_reason,
        "classification_reason_key": _classification_reason_key(sorter, item),
        "file_exists": valid,
    }


def _classification_reason_key(sorter, item: dict) -> str | None:
    try:
        filename = item.get("old_name", "")
        return ("history.unknownTypeReason"
                if item.get("category") == "Остальное"
                and sorter.get_category(Path(filename).suffix.lower().lstrip(".")) == "Остальное"
                else None)
    except (AttributeError, TypeError, ValueError):
        return None


def _validate_manual_name(value: str, original_name: str) -> str:
    if not isinstance(value, str):
        raise RuntimeError("Имя должно быть текстом")
    name = unicodedata.normalize("NFC", value.strip())
    temporary_suffixes = {".download", ".crdownload", ".part", ".tmp", ".pending"}
    if (not name or name in {".", ".."} or ".." in name or name.startswith(".")
            or name.endswith((".", " "))
            or ".tactra-" in name.casefold() or ".silowell-" in name.casefold()
            or Path(name).suffix.casefold() in temporary_suffixes
            or "/" in name or "\\" in name or ":" in name
            or any(ord(char) < 32 for char in name)):
        raise RuntimeError("Введите безопасное имя файла без пути, двоеточия, '..' и скрытых имён")
    if Path(name).name != name:
        raise RuntimeError("Введите только имя файла без пути")
    expected_extension = Path(original_name).suffix
    supplied_extension = Path(name).suffix
    if expected_extension:
        if supplied_extension and supplied_extension.casefold() != expected_extension.casefold():
            raise RuntimeError(f"Расширение должно оставаться {expected_extension}")
        if not supplied_extension:
            name += expected_extension
    if ".." in name or name.endswith((".", " ")) or Path(name).suffix.casefold() in temporary_suffixes:
        raise RuntimeError("Имя не должно быть временным или содержать последовательность '..'")
    if len(name.encode("utf-8")) > 240:
        raise RuntimeError("Имя файла слишком длинное")
    return name


def history(sorter, root: Path, journal: Path, categories: set[str], recover_pending: bool = False):
    if recover_pending:
        operations, recovery_errors = _recover_all(sorter, Path(root), Path(journal), categories)
    else:
        operations, recovery_errors = read_operations(journal), {}
    rows = []
    for item in operations.values():
        if _validate_operation(item, categories) and item.get("event") in {
            "applied", "independent_committed", "independent_aborted", "independent_planned"
        }:
            status = _status(sorter, Path(root), item, categories, recovery_errors)
            if not recover_pending and item.get("event") == "independent_planned":
                status["name_action_available"] = False
                status["location_action_available"] = False
                status["name_reason"] = "Прерванная операция требует явного восстановления"
                status["location_reason"] = "Прерванная операция требует явного восстановления"
                status["undoable"] = False
            rows.append(status)
    rows.sort(key=lambda row: (row["timestamp"], row["id"]), reverse=True)
    return rows


def _load_action(sorter, root, journal, categories, operation_id):
    operations = read_operations(journal)
    item = operations.get(operation_id)
    if not item or not _validate_operation(item, categories):
        raise RuntimeError("Для этой записи нет достаточных данных идентичности; старый Undo сохранён")
    if item.get("event") == "independent_planned":
        reason = _recover_pending(sorter, Path(root), Path(journal), item, categories)
        if reason:
            raise RuntimeError(reason)
        item = read_operations(journal)[operation_id]
    if item.get("event") not in {"applied", "independent_committed", "independent_aborted"}:
        raise RuntimeError("Операция сортировки не завершена успешно")
    return item


def _perform_transition(sorter, root: Path, journal: Path, categories: set[str],
                        item: dict, axis: str, target_name: str | None = None,
                        manual_name: str | None = None):
    current_name, current_location, source = _current_paths(root, item, categories)
    if not _matches(source, item):
        raise RuntimeError("Файл, SHA-256 или файловый идентификатор изменились; действие заблокировано")
    if axis == "name":
        next_name_flag = not bool(item.get("name_is_renamed"))
        next_name = target_name if target_name is not None else (
            (item.get("manual_name") or item["new_name"]) if next_name_flag else item["old_name"]
        )
        next_location_flag = bool(item.get("is_categorized"))
    else:
        if not _has_confirmed_category_route(item, categories):
            raise RuntimeError("Для обратного перемещения нет подтверждённой категории")
        next_name_flag = bool(item.get("name_is_renamed"))
        next_name = current_name
        next_location_flag = not bool(item.get("is_categorized"))
    next_location = item["category"] if next_location_flag else "Downloads"
    target = _path(root, f"{next_location}/{next_name}", categories)
    if target == source:
        raise RuntimeError("Файл уже находится в выбранном состоянии")
    if target.exists() or target.is_symlink():
        raise FileExistsError(f"Целевой путь занят: {target.name}")
    staging_name = f".silowell-independent-{item['id'][:8]}-{uuid.uuid4().hex[:8]}.pending"
    fields = {
        "axis": axis,
        "independent_from_path": f"{current_location}/{current_name}",
        "independent_to_path": f"{next_location}/{next_name}",
        "independent_staging_path": f"{current_location}/{staging_name}",
        "independent_name_is_renamed": next_name_flag,
        "independent_is_categorized": next_location_flag,
    }
    if manual_name:
        fields["independent_manual_name"] = manual_name
    append_event(journal, item["id"], "independent_planned", **fields)
    pending = dict(item)
    pending.update(fields)
    try:
        _move(sorter, root, source, target, pending, staging_name)
        commit = {"name_is_renamed": next_name_flag, "is_categorized": next_location_flag}
        if manual_name:
            commit["manual_name"] = manual_name
        append_event(journal, item["id"], "independent_committed", **commit)
    except BaseException:
        current = read_operations(journal).get(item["id"])
        if current and current.get("event") == "independent_planned":
            _recover_pending(sorter, root, journal, current, categories)
        raise
    return f"{current_location}/{current_name} → {next_location}/{next_name}"


def toggle(sorter, root: Path, journal: Path, categories: set[str], operation_id: str, axis: str):
    if axis not in {"name", "location"}:
        raise ValueError("axis должен быть name или location")
    lock_fd = _lock(Path(journal), operation_id)
    try:
        item = _load_action(sorter, root, journal, categories, operation_id)
        if axis == "name" and item["old_name"] == item["new_name"] and not item.get("manual_name"):
            raise RuntimeError("Для этого файла нет предложенного имени; введите новое имя вручную")
        return _perform_transition(sorter, Path(root), Path(journal), categories, item, axis)
    finally:
        fcntl.flock(lock_fd, fcntl.LOCK_UN)
        os.close(lock_fd)


def rename_manual(sorter, root: Path, journal: Path, categories: set[str],
                  operation_id: str, requested_name: str):
    lock_fd = _lock(Path(journal), operation_id)
    try:
        item = _load_action(sorter, root, journal, categories, operation_id)
        if item["old_name"] != item["new_name"]:
            raise RuntimeError("У этой операции уже есть предложенное движком имя")
        if item.get("manual_name"):
            raise RuntimeError("Ручное имя уже сохранено; используйте кнопку имени для возврата и повтора")
        if not is_rename_allowed(item["old_name"]):
            raise RuntimeError("Переименование недоступно для этого типа")
        name = _validate_manual_name(requested_name, item["old_name"])
        if name == item["old_name"]:
            raise RuntimeError("Новое имя совпадает с исходным")
        return _perform_transition(sorter, Path(root), Path(journal), categories,
                                   item, "name", target_name=name, manual_name=name)
    finally:
        fcntl.flock(lock_fd, fcntl.LOCK_UN)
        os.close(lock_fd)


def should_suppress_sort(source: Path, journal: Path, categories: set[str]) -> bool:
    source = Path(source)
    if source.is_symlink() or not (source.is_file() or is_valid_app_bundle(source)):
        return False
    try:
        snapshot = _identity_snapshot(source)
    except (OSError, RuntimeError):
        return False
    # A malformed journal must stop sorting: silently ignoring it could
    # immediately re-sort a file that the user just returned to Downloads.
    operations = read_operations(journal)
    for item in operations.values():
        if not _validate_operation(item, categories):
            continue
        if item.get("event") == "independent_planned" and item.get("independent_is_categorized") is False:
            planned_path = item.get("independent_to_path", "")
            try:
                location, name = _safe_relative(planned_path, categories)
            except RuntimeError:
                location, name = "", ""
            if location == "Downloads" and source.name == name and _snapshot_matches(snapshot, item):
                return True
        if bool(item.get("is_categorized")):
            continue
        if _snapshot_matches(snapshot, item):
            current_name = (item.get("manual_name") or item["new_name"]) if item.get("name_is_renamed") else item["old_name"]
            if source.name == current_name:
                return True
    return False
