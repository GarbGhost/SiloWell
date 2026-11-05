#!/opt/homebrew/bin/python3.12
"""Preview-first, journaled sorting for incoming Downloads files."""

from pathlib import Path
from datetime import datetime, timezone
import time
import argparse
import hashlib
import json
import os
import stat
import sys
import uuid
import ctypes
import re
import io
from contextlib import redirect_stdout, redirect_stderr
from enum import Enum

from rename_journal import append_event, read_operations
from safe_rename import get_proposal
import independent_history
from operation_lock import engine_operation_lock

HOME = Path.home()
SANDBOX = Path(__file__).resolve().parents[1] / "Tests/DownloadsSandbox"
LAB = Path(os.environ.get("SMART_DOWNLOADS_DATA", SANDBOX / "Data"))
INPUT = Path(os.environ.get("SMART_DOWNLOADS_DOWNLOADS", SANDBOX / "Downloads"))
OUTPUT = INPUT
HISTORY = LAB / "sort_history.jsonl"


class SortOutcome(Enum):
    """Non-path outcomes that the command boundary must interpret explicitly."""

    SKIPPED_MANUALLY_RETURNED = "skipped_manually_returned"
    ALREADY_SORTED = "already_sorted"


def validate_isolated_test_paths():
    """Fail closed if an explicit UI test run has any path outside its fixed root."""
    if os.environ.get("SMART_DOWNLOADS_TEST_MODE") != "1":
        return

    root_value = os.environ.get("SMART_DOWNLOADS_SANDBOX_ROOT", "")
    configured_project = os.environ.get("SMART_DOWNLOADS_PROJECT_ROOT")
    project_root = Path(configured_project).resolve() if configured_project else Path(__file__).resolve().parents[1]
    expected_root = project_root / "Tests/DownloadsSandbox"
    expected_paths = {
        "SMART_DOWNLOADS_SANDBOX_ROOT": (root_value, expected_root),
        "SMART_DOWNLOADS_DOWNLOADS": (os.environ.get("SMART_DOWNLOADS_DOWNLOADS", ""), expected_root / "Downloads"),
        "SMART_DOWNLOADS_DATA": (os.environ.get("SMART_DOWNLOADS_DATA", ""), expected_root / "Data"),
        "TMPDIR": (os.environ.get("TMPDIR", ""), expected_root / "Temp"),
    }

    for label, (raw_path, expected_path) in expected_paths.items():
        candidate = Path(raw_path)
        expected = expected_path
        if (
            not raw_path
            or ".." in candidate.parts
            or not candidate.is_absolute()
            or candidate != expected
        ):
            raise RuntimeError(f"Небезопасный путь тестового режима {label}: {raw_path}")

        current = Path(candidate.anchor)
        for component in candidate.parts[1:]:
            current = current / component
            try:
                info = current.lstat()
            except OSError as error:
                raise RuntimeError(f"Путь тестового режима недоступен {label}: {current}") from error
            if stat.S_ISLNK(info.st_mode):
                raise RuntimeError(f"Символическая ссылка запрещена в пути тестового режима {label}: {current}")
        if not candidate.is_dir():
            raise RuntimeError(f"Каталог тестового режима недоступен {label}: {candidate}")


validate_isolated_test_paths()

CATEGORIES = {
    "Программы": {"dmg", "pkg", "app", "appimage", "exe", "msi", "deb", "rpm", "apk", "aab", "ipa", "xip", "iso"},
    "Изображения": {"png", "jpg", "jpeg", "jfif", "heic", "heif", "webp", "gif", "apng", "svg", "svgz", "tiff", "tif", "bmp", "avif", "jxl", "dng", "cr2", "cr3", "nef", "arw", "raf", "psd", "psb", "ico", "icns"},
    "Документы": {"pdf", "doc", "docx", "txt", "rtf", "pages", "numbers", "key", "xls", "xlsx", "ppt", "pptx", "csv", "tsv", "epub", "md", "odt", "ods", "odp", "webarchive"},
    "Архивы": {"zip", "rar", "7z", "tar", "gz", "bz2", "xz", "zst", "tgz", "tbz", "txz", "lz", "lzma", "lz4", "br", "cab", "z", "sit", "sitx"},
    "Торренты": {"torrent"},
    "Видео": {"mp4", "mov", "mkv", "avi", "webm", "m4v", "mpg", "mpeg", "mpe", "wmv", "flv", "f4v", "ts", "mts", "m2ts", "3gp", "ogv", "vob", "mxf", "asf"},
    "Аудио": {"mp3", "wav", "flac", "aac", "m4a", "ogg", "opus", "aiff", "aif", "wma", "alac", "mid", "midi", "amr", "ape"},
    "Код": {"py", "js", "jsx", "ts", "tsx", "json", "sh", "bash", "zsh", "html", "css", "scss", "go", "rs", "swift", "yaml", "yml", "toml", "xml", "sql", "ipynb", "java", "kt", "c", "h", "cpp", "hpp", "rb", "php", "pl", "lua", "r"},
}
def managed_category_resource_path(script_path=__file__):
    script = Path(script_path).resolve()
    resources_root = script.parents[1]
    candidates = (
        resources_root
        / "SiloWell_SiloWellApp.bundle/Contents/Resources/managed_categories.json",
        resources_root
        / "App/Sources/SiloWellApp/Resources/managed_categories.json",
    )
    for candidate in candidates:
        if candidate.is_file():
            return candidate
    raise FileNotFoundError(
        "managed_categories.json was not found next to the SwiftPM resource bundle "
        f"or in the project source tree (checked: {', '.join(map(str, candidates))})"
    )


CATEGORY_RESOURCE = managed_category_resource_path()
with CATEGORY_RESOURCE.open("r", encoding="utf-8") as category_file:
    MANAGED_CATEGORIES = json.load(category_file)
if (
    not isinstance(MANAGED_CATEGORIES, list)
    or len(MANAGED_CATEGORIES) != 9
    or len(set(MANAGED_CATEGORIES)) != len(MANAGED_CATEGORIES)
    or MANAGED_CATEGORIES[-1] != "Остальное"
    or set(MANAGED_CATEGORIES[:-1]) != set(CATEGORIES)
):
    raise RuntimeError(f"Некорректный общий список категорий: {CATEGORY_RESOURCE}")

TEMP_EXTENSIONS = {"download", "crdownload", "part", "tmp"}


def sha256(path):
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def get_category(extension):
    for category, extensions in CATEGORIES.items():
        if extension in extensions:
            return category
    return MANAGED_CATEGORIES[-1]


def candidates(input_dir=INPUT):
    if not input_dir.is_dir() or input_dir.is_symlink():
        raise RuntimeError(f"Папка Downloads недоступна или является ссылкой: {input_dir}")
    return sorted(
        (p for p in input_dir.iterdir()
         if not p.name.startswith(".") and p.suffix.lower().lstrip(".") not in TEMP_EXTENSIONS
         and ((p.is_file() and not p.is_symlink())
              or independent_history.is_valid_app_bundle(p))),
        key=lambda p: (p.name.casefold(), p.name),
    )


def ensure_output_dir(output_dir, category=None):
    if output_dir.is_symlink() or (output_dir.exists() and not output_dir.is_dir()):
        raise RuntimeError(f"Папка Output недоступна или является ссылкой: {output_dir}")
    if category is not None:
        folder = output_dir / category
        if folder.is_symlink() or (folder.exists() and not folder.is_dir()):
            raise RuntimeError(f"Папка категории недоступна или является ссылкой: {folder}")


def planned_target(source, output_dir=OUTPUT, reserved=None):
    category = get_category(source.suffix.lower().lstrip("."))
    folder = output_dir / category
    target = folder / source.name
    reserved = reserved if reserved is not None else set()
    counter = 2
    while target.exists() or target.is_symlink() or target in reserved:
        target = folder / f"{source.stem} ({counter}){source.suffix}"
        counter += 1
    return category, target


def preview(input_dir=INPUT, output_dir=OUTPUT):
    files = candidates(input_dir)
    reserved = set()
    for source in files:
        category, target = planned_target(source, output_dir, reserved)
        try:
            suggested_name = get_proposal(source)
        except (OSError, ValueError, RuntimeError):
            suggested_name = None
        if suggested_name:
            proposed_target = target.with_name(suggested_name)
            if (
                proposed_target not in reserved
                and not proposed_target.exists()
                and not proposed_target.is_symlink()
            ):
                target = proposed_target
        reserved.add(target)
        print(f"{source.name} → {category}/{target.name}")
    if not files:
        print("В Downloads нет файлов для сортировки.")


def _rename_exclusive(source, target, source_dir_fd=None, target_dir_fd=None):
    """Atomically rename without replacement, optionally relative to pinned directories."""
    if sys.platform != "darwin":
        raise RuntimeError("Безопасное перемещение поддерживается только через macOS renamex_np")
    libc = ctypes.CDLL(None, use_errno=True)
    flags = 0x00000004  # Darwin RENAME_EXCL
    if source_dir_fd is not None or target_dir_fd is not None:
        if source_dir_fd is None or target_dir_fd is None:
            raise RuntimeError("Оба дескриптора каталогов обязательны")
        rename = getattr(libc, "renameatx_np", None)
        if rename is None:
            raise RuntimeError("macOS renameatx_np недоступен; перемещение остановлено")
        rename.argtypes = (ctypes.c_int, ctypes.c_char_p, ctypes.c_int, ctypes.c_char_p, ctypes.c_uint)
        rename.restype = ctypes.c_int
        result = rename(source_dir_fd, os.fsencode(source), target_dir_fd, os.fsencode(target), flags)
    else:
        rename = getattr(libc, "renamex_np", None)
        if rename is None:
            raise RuntimeError("macOS renamex_np недоступен; перемещение остановлено")
        rename.argtypes = (ctypes.c_char_p, ctypes.c_char_p, ctypes.c_uint)
        rename.restype = ctypes.c_int
        result = rename(os.fsencode(source), os.fsencode(target), flags)
    if result != 0:
        error_number = ctypes.get_errno()
        raise OSError(error_number, os.strerror(error_number), os.fspath(target))


def _hash_open_file(fd):
    digest = hashlib.sha256()
    os.lseek(fd, 0, os.SEEK_SET)
    while True:
        chunk = os.read(fd, 1024 * 1024)
        if not chunk:
            return digest.hexdigest()
        digest.update(chunk)


def _restore_staged_file(staged, source, staged_dir_fd=None, source_dir_fd=None):
    """Restore a claimed source only when its original name is still vacant."""
    try:
        _rename_exclusive(
            staged, source, source_dir_fd=staged_dir_fd, target_dir_fd=source_dir_fd,
        )
    except OSError as error:
        raise RuntimeError(
            f"Исходное имя занято конкурентным файлом; сохранённый файл оставлен здесь: {staged}"
        ) from error


def _move_app_bundle_without_overwrite(source, target, expected_hash, expected_file_id=None,
                                      staging_name=None, bundle_name=None):
    source, target = Path(source), Path(target)
    if sys.platform != "darwin":
        raise RuntimeError("Безопасное перемещение пакетов доступно только через macOS renameatx_np")
    if target.parent.parent == source.parent:
        root_path = source.parent
    elif source.parent.parent == target.parent:
        root_path = target.parent
    else:
        raise RuntimeError("Пакет можно перемещать только между Downloads и управляемой категорией")
    flags = os.O_RDONLY | getattr(os, "O_DIRECTORY", 0) | getattr(os, "O_NOFOLLOW", 0)
    root_fd = os.open(root_path, flags)
    source_parent_fd = target_parent_fd = bundle_fd = None
    staged_name = staging_name or f".{source.name}.silowell-{uuid.uuid4().hex}.pending"
    if (Path(staged_name).name != staged_name or staged_name in {".", ".."}
            or not staged_name.startswith(".")):
        os.close(root_fd)
        raise RuntimeError("Недопустимое staging-имя пакета")
    try:
        source_parent_fd = root_fd if source.parent == root_path else os.open(source.parent.name, flags, dir_fd=root_fd)
        if target.parent == root_path:
            target_parent_fd = root_fd
        else:
            try:
                os.mkdir(target.parent.name, dir_fd=root_fd)
            except FileExistsError:
                pass
            target_parent_fd = os.open(target.parent.name, flags, dir_fd=root_fd)
        bundle_fd = os.open(source.name, flags, dir_fd=source_parent_fd)
        initial = os.fstat(bundle_fd)
        bundle_name = bundle_name or source.name
        snapshot = independent_history._app_bundle_snapshot_fd(bundle_fd, bundle_name)
        if snapshot[0] != f"{initial.st_dev}:{initial.st_ino}" or snapshot[1] != expected_hash:
            raise RuntimeError("Пакет приложения изменился перед перемещением")
        if expected_file_id is not None and snapshot[0] != expected_file_id:
            raise RuntimeError("Пакет приложения заменён перед перемещением")

        _rename_exclusive(source.name, staged_name, source_parent_fd, source_parent_fd)
        staged_info = os.stat(staged_name, dir_fd=source_parent_fd, follow_symlinks=False)
        if (not stat.S_ISDIR(staged_info.st_mode)
                or f"{staged_info.st_dev}:{staged_info.st_ino}" != snapshot[0]):
            _restore_staged_file(staged_name, source.name, source_parent_fd, source_parent_fd)
            raise RuntimeError("Пакет заменён при атомарном захвате")
        staged_fd = os.open(staged_name, flags, dir_fd=source_parent_fd)
        try:
            claimed = independent_history._app_bundle_snapshot_fd(staged_fd, bundle_name)
            if claimed != snapshot:
                _restore_staged_file(staged_name, source.name, source_parent_fd, source_parent_fd)
                raise RuntimeError("Содержимое пакета изменилось при атомарном захвате")
        finally:
            os.close(staged_fd)

        if target.parent != root_path:
            current_category = os.stat(target.parent.name, dir_fd=root_fd, follow_symlinks=False)
            opened_category = os.fstat(target_parent_fd)
            if (not stat.S_ISDIR(current_category.st_mode)
                    or (current_category.st_dev, current_category.st_ino)
                    != (opened_category.st_dev, opened_category.st_ino)):
                _restore_staged_file(staged_name, source.name, source_parent_fd, source_parent_fd)
                raise RuntimeError("Папка категории заменена во время перемещения")
        try:
            _rename_exclusive(staged_name, target.name, source_parent_fd, target_parent_fd)
        except BaseException:
            _restore_staged_file(staged_name, source.name, source_parent_fd, source_parent_fd)
            raise
        final_info = os.stat(target.name, dir_fd=target_parent_fd, follow_symlinks=False)
        try:
            final_fd = os.open(target.name, flags, dir_fd=target_parent_fd)
            try:
                final = independent_history._app_bundle_snapshot_fd(final_fd, target.name)
            finally:
                os.close(final_fd)
        except BaseException:
            final = None
        if (not stat.S_ISDIR(final_info.st_mode)
                or f"{final_info.st_dev}:{final_info.st_ino}" != snapshot[0]
                or final != snapshot):
            try:
                _rename_exclusive(target.name, source.name, target_parent_fd, source_parent_fd)
            except OSError as error:
                raise RuntimeError(f"Проверка не прошла; пакет сохранён по пути {target}") from error
            raise RuntimeError("Проверка пакета после перемещения не прошла")
        os.fsync(source_parent_fd)
        if target_parent_fd != source_parent_fd:
            os.fsync(target_parent_fd)
    finally:
        if bundle_fd is not None:
            os.close(bundle_fd)
        if target_parent_fd is not None and target_parent_fd != root_fd:
            os.close(target_parent_fd)
        if source_parent_fd is not None and source_parent_fd != root_fd:
            os.close(source_parent_fd)
        os.close(root_fd)


def move_without_overwrite(source, target, expected_hash, expected_file_id=None,
                           staging_name=None, file_kind="regular", bundle_name=None):
    """Move a verified inode atomically, without replacing either path's data."""
    source = Path(source)
    target = Path(target)
    if file_kind == "app_bundle":
        return _move_app_bundle_without_overwrite(
            source, target, expected_hash, expected_file_id, staging_name, bundle_name
        )
    if file_kind != "regular":
        raise RuntimeError("Неизвестный тип перемещаемого объекта")
    if sys.platform != "darwin":
        raise RuntimeError("Безопасное перемещение без потери данных доступно только на macOS")
    # Sorting and Undo only move between Downloads itself and one managed
    # category directly below it. Opening both directories relative to the
    # pinned Downloads descriptor prevents a category symlink swap from
    # redirecting rename to an outside path.
    if target.parent.parent == source.parent:
        root_path = source.parent
    elif source.parent.parent == target.parent:
        root_path = target.parent
    else:
        raise RuntimeError("Перемещение разрешено только между Downloads и папкой категории")
    nofollow = getattr(os, "O_NOFOLLOW", 0)
    directory_flags = os.O_RDONLY | getattr(os, "O_DIRECTORY", 0) | nofollow
    root_fd = os.open(root_path, directory_flags)
    source_parent_fd = target_parent_fd = descriptor = None
    source_name = source.name
    target_name = target.name
    staged_name = staging_name or f".{source_name}.silowell-{uuid.uuid4().hex}.pending"
    if (not isinstance(staged_name, str) or Path(staged_name).name != staged_name
            or staged_name in {".", ".."} or not staged_name.startswith(".")):
        raise RuntimeError("Недопустимое staging-имя")
    try:
        source_parent_fd = (
            root_fd if source.parent == root_path else
            os.open(source.parent.name, directory_flags, dir_fd=root_fd)
        )
        if target.parent == root_path:
            target_parent_fd = root_fd
        else:
            try:
                os.mkdir(target.parent.name, dir_fd=root_fd)
            except FileExistsError:
                pass
            target_parent_fd = os.open(target.parent.name, directory_flags, dir_fd=root_fd)

        descriptor = os.open(source_name, os.O_RDONLY | nofollow, dir_fd=source_parent_fd)
        opened = os.fstat(descriptor)
        if not stat.S_ISREG(opened.st_mode):
            raise RuntimeError(f"Исходный файл отсутствует или небезопасен: {source}")
        actual_id = f"{opened.st_dev}:{opened.st_ino}"
        if expected_file_id is not None and actual_id != expected_file_id:
            raise RuntimeError("Файл заменён перед перемещением")
        if _hash_open_file(descriptor) != expected_hash:
            raise RuntimeError(f"Хеш файла изменился: {source.name}")

        # Claim the directory entry atomically. A replacement after open is moved
        # to the private name, then detected by inode comparison and never deleted.
        _rename_exclusive(
            source_name, staged_name,
            source_dir_fd=source_parent_fd, target_dir_fd=source_parent_fd,
        )
        claimed = os.stat(staged_name, dir_fd=source_parent_fd, follow_symlinks=False)
        claimed_id = f"{claimed.st_dev}:{claimed.st_ino}"
        if claimed_id != actual_id:
            _restore_staged_file(staged_name, source_name, source_parent_fd, source_parent_fd)
            raise RuntimeError(f"Исходный файл заменён при захвате: {source.name}")
        if _hash_open_file(descriptor) != expected_hash:
            _restore_staged_file(staged_name, source_name, source_parent_fd, source_parent_fd)
            raise RuntimeError(f"Хеш файла изменился во время перемещения: {source.name}")

        if target.parent != root_path:
            current_category = os.stat(target.parent.name, dir_fd=root_fd, follow_symlinks=False)
            opened_category = os.fstat(target_parent_fd)
            if not stat.S_ISDIR(current_category.st_mode) or (
                current_category.st_dev, current_category.st_ino
            ) != (opened_category.st_dev, opened_category.st_ino):
                _restore_staged_file(staged_name, source_name, source_parent_fd, source_parent_fd)
                raise RuntimeError("Папка категории заменена во время перемещения")

        try:
            _rename_exclusive(
                staged_name, target_name,
                source_dir_fd=source_parent_fd, target_dir_fd=target_parent_fd,
            )
        except BaseException:
            _restore_staged_file(staged_name, source_name, source_parent_fd, source_parent_fd)
            raise
        moved = os.stat(target_name, dir_fd=target_parent_fd, follow_symlinks=False)
        category_replaced = False
        if target.parent != root_path:
            try:
                current_category = os.stat(target.parent.name, dir_fd=root_fd, follow_symlinks=False)
                opened_category = os.fstat(target_parent_fd)
                category_replaced = (
                    not stat.S_ISDIR(current_category.st_mode)
                    or (current_category.st_dev, current_category.st_ino)
                    != (opened_category.st_dev, opened_category.st_ino)
                )
            except OSError:
                category_replaced = True
        if (
            category_replaced or f"{moved.st_dev}:{moved.st_ino}" != actual_id
            or _hash_open_file(descriptor) != expected_hash
        ):
            try:
                _rename_exclusive(
                    target_name, source_name,
                    source_dir_fd=target_parent_fd, target_dir_fd=source_parent_fd,
                )
            except OSError as error:
                raise RuntimeError(
                    f"Проверка после перемещения не пройдена; данные сохранены по пути: {target}"
                ) from error
            if category_replaced:
                raise RuntimeError("Папка категории заменена во время перемещения")
            raise RuntimeError(f"Хеш файла изменился во время перемещения: {source.name}")
    finally:
        if descriptor is not None:
            os.close(descriptor)
        if target_parent_fd is not None and target_parent_fd != root_fd:
            os.close(target_parent_fd)
        if source_parent_fd is not None and source_parent_fd != root_fd:
            os.close(source_parent_fd)
        os.close(root_fd)


_PENDING_NAME = re.compile(r"^\.(?P<old_name>.+)\.(?:silowell|tactra)-(?P<token>[0-9a-f]{32})\.pending$")


def inspect_pending_moves(input_dir=INPUT, output_dir=OUTPUT, journal=HISTORY):
    """Report possible interrupted moves without changing any filesystem state.

    The current journal does not record a staging filename or source inode, so
    even a unique name/hash match is only a manual-review proposal, never proof
    that a pending file belongs to this sorter.
    """
    input_dir = Path(input_dir)
    output_dir = Path(output_dir)
    if input_dir.is_symlink() or not input_dir.is_dir():
        raise RuntimeError(f"Папка Downloads недоступна или является ссылкой: {input_dir}")

    journal_error = None
    try:
        operations = read_operations(journal)
    except (OSError, RuntimeError, UnicodeError) as error:
        operations = {}
        journal_error = str(error)

    reports = []
    # Deliberately inspect only direct children. Never descend into categories
    # or unrelated nested directories.
    for staged in sorted(input_dir.iterdir(), key=lambda path: (path.name.casefold(), path.name)):
        if not (staged.name.startswith(".")
                and (".silowell-" in staged.name or ".tactra-" in staged.name)
                and staged.name.endswith(".pending")):
            continue
        name_match = _PENDING_NAME.fullmatch(staged.name)
        entry = {
            "staged": str(staged),
            "decision": "manual_review",
            "reason": "Не удалось доказать происхождение staging-файла; автоматическое перемещение запрещено.",
            "proposals": [],
        }
        try:
            info = staged.lstat()
            if not stat.S_ISREG(info.st_mode):
                entry["reason"] = "Staging-путь не является обычным файлом; содержимое не открывалось."
                reports.append(entry)
                continue
            nofollow = getattr(os, "O_NOFOLLOW", 0)
            fd = os.open(staged, os.O_RDONLY | nofollow)
            try:
                opened = os.fstat(fd)
                if not stat.S_ISREG(opened.st_mode) or (opened.st_dev, opened.st_ino) != (info.st_dev, info.st_ino):
                    entry["reason"] = "Staging-файл изменился во время проверки; требуется ручное решение."
                    reports.append(entry)
                    continue
                digest = _hash_open_file(fd)
                after_hash = os.fstat(fd)
                after_path = staged.lstat()
                stable_fields = lambda item: (
                    item.st_dev, item.st_ino, item.st_size, item.st_mtime_ns, item.st_ctime_ns,
                )
                if (
                    stable_fields(opened) != stable_fields(after_hash)
                    or stable_fields(opened) != stable_fields(after_path)
                ):
                    entry["reason"] = "Staging-файл изменился во время вычисления хеша; требуется ручное решение."
                    reports.append(entry)
                    continue
            finally:
                os.close(fd)
        except OSError as error:
            entry["reason"] = f"Staging-файл недоступен или изменился: {error}"
            reports.append(entry)
            continue

        entry["sha256"] = digest
        if not name_match:
            entry["reason"] = "Имя не соответствует формату staging SiloWell или прежнего Tactra; происхождение неизвестно."
            reports.append(entry)
            continue
        if journal_error:
            entry["reason"] = f"Журнал повреждён или недоступен ({journal_error}); назначение неизвестно."
            reports.append(entry)
            continue

        old_name = name_match.group("old_name")
        if not old_name or Path(old_name).name != old_name or old_name in {".", ".."}:
            entry["reason"] = "Исходное имя в staging-пути небезопасно или неоднозначно."
            reports.append(entry)
            continue

        matching = [
            operation for operation in operations.values()
            if operation.get("event") in {"planned", "failed"}
            and operation.get("old_name") == old_name
            and operation.get("sha256") == digest
            and isinstance(operation.get("new_name"), str)
            and Path(operation["new_name"]).name == operation["new_name"]
            and operation.get("category") in set(MANAGED_CATEGORIES)
        ]
        if len(matching) != 1:
            entry["reason"] = (
                "Нет единственной незавершённой записи журнала с совпадающими именем и хешем."
                if not matching else
                "Несколько записей журнала подходят; назначение неоднозначно."
            )
            reports.append(entry)
            continue

        operation = matching[0]
        proposed_source = input_dir / old_name
        proposed_target = output_dir / operation["category"] / operation["new_name"]
        conflicts = []
        if proposed_source.exists() or proposed_source.is_symlink():
            conflicts.append(f"исходное имя занято: {proposed_source}")
        if output_dir.is_symlink() or (output_dir.exists() and not output_dir.is_dir()):
            conflicts.append(f"папка назначения небезопасна: {output_dir}")
        if proposed_target.exists() or proposed_target.is_symlink():
            conflicts.append(f"целевое имя занято: {proposed_target}")
        if proposed_target.parent.is_symlink() or (
            proposed_target.parent.exists() and not proposed_target.parent.is_dir()
        ):
            conflicts.append(f"папка назначения небезопасна: {proposed_target.parent}")
        proposal = {
            "operation_id": operation["id"],
            "journal_event": operation["event"],
            "possible_source": str(proposed_source),
            "possible_target": str(proposed_target),
            "conflicts": conflicts,
        }
        entry["proposals"].append(proposal)
        entry["reason"] = (
            "Совпадение имени и SHA-256 с одной записью журнала; это только предложение для ручной проверки."
            if not conflicts else
            "Найдено возможное соответствие, но путь назначения конфликтует; требуется ручное решение."
        )
        reports.append(entry)
    return reports


def print_pending_moves(input_dir=INPUT, output_dir=OUTPUT, journal=HISTORY):
    """Print a read-only pending-file report for explicit manual review."""
    reports = inspect_pending_moves(input_dir, output_dir, journal)
    print(json.dumps({"pending_files": reports}, ensure_ascii=False, indent=2))
    return not reports


def _already_sorted(source, journal, expected_file_id, confirmed):
    """Read-only proof under the caller's operation lock; absence alone proves nothing."""
    if not expected_file_id or os.path.lexists(source):
        return False
    matches = []
    for item in read_operations(journal).values():
        if (item.get("independent_version") != 3 or item.get("event") != "applied"
                or item.get("file_id") != expected_file_id
                or item.get("old_name") != source.name
                or item.get("original_location") != "Downloads"
                or item.get("target_location") != item.get("category")):
            continue
        if confirmed is not None and (
                item.get("sha256") != confirmed.get("sha256")
                or item.get("category") != confirmed.get("category")
                or item.get("new_name") != confirmed.get("target_name")
                or item.get("file_kind", "regular") != confirmed.get("file_kind", "regular")):
            continue
        target = independent_history._path(INPUT, f'{item["category"]}/{item["new_name"]}', set(MANAGED_CATEGORIES))
        if not independent_history._matches(target, item):
            continue
        info = target.lstat()
        if f"{info.st_dev}:{info.st_ino}" != expected_file_id:
            continue
        if confirmed is not None:
            size = (independent_history.app_bundle_snapshot(target, bundle_name=item["old_name"], include_logical_size=True)[3]
                    if item.get("file_kind") == "app_bundle" else info.st_size)
            if size != confirmed.get("size") or info.st_mtime_ns != confirmed.get("mtime_ns"):
                continue
        matches.append(item)
    return len(matches) == 1


def sort_file(source, journal=HISTORY, wait_for_stability=True, expected_file_id=None, confirmed=None):
    """Sort one completed incoming file, preserving it on every conflict."""
    source = Path(source)
    if INPUT.is_symlink() or source.parent != INPUT or source.is_symlink():
        return None
    file_kind = "app_bundle" if independent_history.is_valid_app_bundle(source) else "regular"
    try:
        source_stat = source.lstat()
    except FileNotFoundError:
        if _already_sorted(source, journal, expected_file_id, confirmed):
            return SortOutcome.ALREADY_SORTED
        return None
    except OSError:
        return None
    if (file_kind == "regular" and not stat.S_ISREG(source_stat.st_mode)):
        return None
    if source.name.startswith(".") or source.suffix.lower().lstrip(".") in TEMP_EXTENSIONS:
        return None
    initial_stat = source_stat

    if confirmed is None and independent_history.should_suppress_sort(source, journal, set(MANAGED_CATEGORIES)):
        return SortOutcome.SKIPPED_MANUALLY_RETURNED

    if expected_file_id is not None:
        actual_id = f"{initial_stat.st_dev}:{initial_stat.st_ino}"
        if actual_id != expected_file_id:
            print("Файл изменился после обнаружения. Сортировка отменена.")
            return None

    initial_signature = (
        initial_stat.st_dev,
        initial_stat.st_ino,
        initial_stat.st_size,
        initial_stat.st_mtime_ns,
    )

    def identity_snapshot_with_size():
        if file_kind == "app_bundle":
            return independent_history.app_bundle_snapshot(source, include_logical_size=True)
        runtime_id, digest, persistent_id = independent_history._identity_snapshot(source)
        return runtime_id, digest, persistent_id, source.lstat().st_size

    try:
        initial_snapshot = identity_snapshot_with_size()
    except (OSError, RuntimeError, ValueError):
        return None
    if (initial_snapshot[0] != f"{initial_stat.st_dev}:{initial_stat.st_ino}"
            or (file_kind == "regular" and initial_snapshot[3] != initial_stat.st_size)):
        return None
    if wait_for_stability:
        time.sleep(2)
        try:
            stable_stat = source.lstat()
            stable_snapshot = identity_snapshot_with_size()
        except (OSError, RuntimeError, ValueError):
            return None
        stable_signature = (
            stable_stat.st_dev,
            stable_stat.st_ino,
            stable_stat.st_size,
            stable_stat.st_mtime_ns,
        )
        if stable_signature != initial_signature or stable_snapshot != initial_snapshot:
            return None
    category, target = planned_target(source, OUTPUT)

    # Переименование и сортировка — одна операция.
    # Исходное имя сохраняется в журнале для полного Undo.
    try:
        suggested_name = get_proposal(source)
    except (OSError, ValueError, RuntimeError):
        suggested_name = None

    if suggested_name:
        proposed_target = target.with_name(suggested_name)

        # При конфликте безопаснее оставить исходное имя.
        if not proposed_target.exists() and not proposed_target.is_symlink():
            target = proposed_target

    operation_id = uuid.uuid4().hex
    try:
        runtime_file_id, digest, persistent_file_id, logical_size = identity_snapshot_with_size()
    except (OSError, RuntimeError):
        return None
    if runtime_file_id != f"{initial_stat.st_dev}:{initial_stat.st_ino}":
        print("Файл изменился во время проверки. Сортировка отменена.")
        return None

    # Повторная проверка перед записью операции.
    if expected_file_id is not None:
        current_stat = source.stat(follow_symlinks=False)
        actual_id = f"{current_stat.st_dev}:{current_stat.st_ino}"

        if actual_id != expected_file_id:
            print("Файл заменён во время проверки. Сортировка отменена.")
            return None

    if confirmed is not None:
        if (confirmed.get("file_id") != runtime_file_id
                or confirmed.get("sha256") != digest
                or confirmed.get("size") != logical_size
                or confirmed.get("mtime_ns") != initial_stat.st_mtime_ns
                or confirmed.get("name") != source.name
                or confirmed.get("category") != category
                or confirmed.get("file_kind", "regular") != file_kind):
            raise RuntimeError("Файл изменился после предпросмотра. Обновите список.")
        target_name = confirmed.get("target_name")
        if (not isinstance(target_name, str) or not target_name
                or Path(target_name).name != target_name or target_name in {".", ".."}
                or "/" in target_name or "\\" in target_name):
            raise RuntimeError("Недопустимое имя назначения")
        # The user approved this exact destination. A new conflict must fail,
        # never silently change the destination or replace an existing entry.
        target = OUTPUT / category / target_name
        if target.exists() or target.is_symlink():
            raise RuntimeError("Целевое имя занято. Обновите список для свободного имени.")

    file_id = runtime_file_id
    identity_fields = {"persistent_file_id": persistent_file_id} if persistent_file_id else {}
    append_event(
        journal, operation_id, "planned", old_name=source.name,
        category=category, new_name=target.name, sha256=digest,
        independent_version=independent_history.CURRENT_VERSION, file_id=file_id,
        original_location="Downloads", target_location=category,
        name_is_renamed=target.name != source.name, is_categorized=True,
        file_kind=file_kind,
        **identity_fields,
    )
    try:
        move_without_overwrite(source, target, digest, expected_file_id=file_id,
                              file_kind=file_kind)
        append_event(journal, operation_id, "applied")
        print(f"Перемещено: {source.name} → {category}/{target.name}")
        return target
    except (OSError, RuntimeError) as error:
        append_event(journal, operation_id, "failed", error=str(error))
        print(f"Не выполнено: {source.name}: {error}", file=sys.stderr)
        return None


def existing_preview(input_dir=INPUT, output_dir=OUTPUT):
    """Read-only consent snapshot; reuse the sorter's category/name policy."""
    files = candidates(input_dir)
    initial = {}
    for source in files:
        try:
            initial[source] = source.lstat()
        except OSError:
            pass
    if initial:
        time.sleep(2)
    rows = []
    reserved = set()
    for source, before in initial.items():
        try:
            after = source.lstat()
            signature = lambda info: (info.st_dev, info.st_ino, info.st_size, info.st_mtime_ns)
            file_kind = "app_bundle" if independent_history.is_valid_app_bundle(source) else "regular"
            if ((file_kind == "regular" and not stat.S_ISREG(after.st_mode))
                    or signature(before) != signature(after)):
                continue
            first_snapshot = independent_history._identity_snapshot(source)
            time.sleep(0.15)
            if signature(source.lstat()) != signature(before):
                continue
            if file_kind == "app_bundle":
                file_id, digest, _, logical_size = independent_history.app_bundle_snapshot(
                    source, include_logical_size=True
                )
            else:
                file_id, digest, _ = independent_history._identity_snapshot(source)
                logical_size = before.st_size
            if (file_id, digest) != first_snapshot[:2]:
                continue
            if file_id != f"{before.st_dev}:{before.st_ino}" or signature(source.lstat()) != signature(before):
                continue
            category, target = planned_target(source, output_dir, reserved)
            conflict = target.name != source.name
            try:
                suggested = get_proposal(source)
            except (OSError, ValueError, RuntimeError):
                suggested = None
            if suggested:
                proposed = target.with_name(suggested)
                if proposed.exists() or proposed.is_symlink() or proposed in reserved:
                    conflict = True
                else:
                    target = proposed
            reserved.add(target)
            rows.append(dict(name=source.name, file_id=file_id, sha256=digest,
                             size=logical_size, mtime_ns=before.st_mtime_ns,
                             category=category, target_name=target.name, conflict=conflict,
                             file_kind=file_kind))
        except (OSError, RuntimeError, ValueError):
            # Disappeared, replaced, unreadable or still changing: no consent row.
            continue
    return rows


def apply(input_dir=INPUT, output_dir=OUTPUT, journal=HISTORY):
    ensure_output_dir(output_dir)
    read_operations(journal)
    moved = 0
    failed = 0
    for source in candidates(input_dir):
        if independent_history.is_valid_app_bundle(source):
            print(f"Пропущено без отдельного согласия для приложения: {source.name}")
            continue
        if independent_history.should_suppress_sort(source, journal, set(MANAGED_CATEGORIES)):
            print(f"Повторная сортировка пропущена: файл ранее возвращён вручную — {source.name}")
            continue
        category, target = planned_target(source, output_dir)
        try:
            suggested_name = get_proposal(source)
        except (OSError, ValueError, RuntimeError):
            suggested_name = None
        if suggested_name:
            proposed_target = target.with_name(suggested_name)
            if not proposed_target.exists() and not proposed_target.is_symlink():
                target = proposed_target
        operation_id = uuid.uuid4().hex
        initial_stat = source.lstat()
        file_kind = "app_bundle" if independent_history.is_valid_app_bundle(source) else "regular"
        try:
            file_id, digest, persistent_file_id = independent_history._identity_snapshot(source)
        except (OSError, RuntimeError, ValueError):
            failed += 1
            continue
        if file_id != f"{initial_stat.st_dev}:{initial_stat.st_ino}":
            failed += 1
            continue
        identity_fields = {"persistent_file_id": persistent_file_id} if persistent_file_id else {}
        append_event(journal, operation_id, "planned", old_name=source.name,
                     category=category, new_name=target.name, sha256=digest,
                     independent_version=independent_history.CURRENT_VERSION, file_id=file_id,
                     original_location="Downloads", target_location=category,
                     name_is_renamed=target.name != source.name, is_categorized=True,
                     file_kind=file_kind,
                     **identity_fields)
        try:
            move_without_overwrite(source, target, digest, expected_file_id=file_id,
                                   file_kind=file_kind)
            append_event(journal, operation_id, "applied")
            moved += 1
            print(f"Перемещено: {source.name} → {category}/{target.name}")
        except (OSError, RuntimeError) as error:
            append_event(journal, operation_id, "failed", error=str(error))
            print(f"Не выполнено: {source.name}: {error}")
            failed += 1
    if not moved:
        print("Перемещений не выполнено.")
    return failed == 0


def operation_history(input_dir=INPUT, output_dir=OUTPUT, journal=HISTORY, recover_pending=False):
    """Return readable operation rows and whether each can safely be undone now."""
    operations = read_operations(journal)
    rows = []
    independent_rows = {
        row["id"]: row
        for row in independent_history.history(
            sys.modules[__name__], input_dir, journal, set(MANAGED_CATEGORIES),
            recover_pending=recover_pending
        )
    }
    for item in operations.values():
        old_name = item.get("old_name")
        new_name = item.get("new_name")
        category = item.get("category")
        digest = item.get("sha256")
        if (
            not isinstance(old_name, str) or Path(old_name).name != old_name
            or not isinstance(new_name, str) or Path(new_name).name != new_name
            or category not in set(MANAGED_CATEGORIES)
            or not isinstance(digest, str)
        ):
            continue

        moved = output_dir / category / new_name
        original = input_dir / old_name
        unsafe_location = (
            input_dir.is_symlink() or output_dir.is_symlink()
            or moved.parent.is_symlink()
            or (moved.parent.exists() and not moved.parent.is_dir())
        )
        try:
            moved_matches = (
                not unsafe_location and moved.is_file() and not moved.is_symlink()
                and sha256(moved) == digest
            )
        except OSError:
            moved_matches = False
        original_absent = not original.exists() and not original.is_symlink()
        same_file = (
            moved_matches and original.is_file() and not original.is_symlink()
            and os.path.samefile(moved, original)
        )
        is_independent = item.get("independent_version") in independent_history.SUPPORTED_VERSIONS
        pending_recovery = is_independent and item.get("event") in {
            "planned", "failed", "undo_planned", "undo_failed"
        }
        recovery_identity_matches = True
        if pending_recovery and moved_matches and item.get("file_id"):
            recovery_identity_matches = independent_history._matches(moved, item)
        reverse_completed = (
            pending_recovery and item.get("event") in {"undo_planned", "undo_failed"}
            and original.is_file() and not original.is_symlink()
            and not moved.exists() and not moved.is_symlink()
            and sha256(original) == digest
        )
        if reverse_completed and item.get("file_id"):
            reverse_completed = independent_history._matches(original, item)
        undoable = (
            (not is_independent and item.get("event") in {"applied", "undo_planned", "undo_failed"}
             or pending_recovery)
            and ((moved_matches and recovery_identity_matches and (original_absent or same_file))
                 or reverse_completed)
        )
        row = {
            "id": item["id"],
            "old_name": old_name,
            "new_name": new_name,
            "category": category,
            "timestamp": item.get("applied_timestamp") or item.get("planned_timestamp") or item.get("timestamp", ""),
            "event": item.get("event", "planned"),
            "undoable": undoable,
            "file_kind": item.get("file_kind", "regular"),
            "classification_reason_key": independent_history._classification_reason_key(
                sys.modules[__name__], item
            ),
        }
        if is_independent:
            row.update(independent_rows.get(item["id"], {
                "independent_version": item.get("independent_version", 1),
                "name_action_available": False,
                "location_action_available": False,
                "name_reason": "Нет безопасной записи состояния",
                "location_reason": "Нет безопасной записи состояния",
            }))
        rows.append(row)
    rows.sort(key=lambda row: (row["timestamp"], row["id"]), reverse=True)
    return rows


def clear_history(journal=HISTORY):
    """Append a history boundary without rewriting the durable journal."""
    append_event(journal, uuid.uuid4().hex, "history_cleared")
    return True


def undo(input_dir=INPUT, output_dir=OUTPUT, journal=HISTORY, operation_id=None):
    operations = read_operations(journal)
    eligible = []
    for item in operations.values():
        if (
            (item.get("independent_version") in independent_history.SUPPORTED_VERSIONS
             and item.get("event") not in {"planned", "failed", "undo_planned", "undo_failed"})
            or item.get("event") not in {"applied", "planned", "failed", "undo_planned", "undo_failed"}
            or not isinstance(item.get("old_name"), str)
            or Path(item["old_name"]).name != item["old_name"]
            or not isinstance(item.get("new_name"), str)
            or Path(item["new_name"]).name != item["new_name"]
            or item.get("category") not in set(MANAGED_CATEGORIES)
            or not isinstance(item.get("sha256"), str)
        ):
            continue
        if item["event"] in {"applied", "undo_planned", "undo_failed"} and item.get("independent_version") not in independent_history.SUPPORTED_VERSIONS:
            eligible.append(item)
            continue
        moved = output_dir / item["category"] / item["new_name"]
        original = input_dir / item["old_name"]
        moved_matches = (
            moved.is_file() and not moved.is_symlink()
            and (not item.get("file_id") or independent_history._matches(moved, item))
            and sha256(moved) == item["sha256"]
        )
        original_absent = not original.exists() and not original.is_symlink()
        same_file = (
            moved_matches and original.is_file() and not original.is_symlink()
            and os.path.samefile(moved, original)
        )
        reverse_completed = (
            item["event"] in {"undo_planned", "undo_failed"}
            and not original_absent and original.is_file() and not original.is_symlink()
            and sha256(original) == item["sha256"]
            and not moved.exists() and not moved.is_symlink()
        )
        if reverse_completed and item.get("file_id"):
            reverse_completed = independent_history._matches(original, item)
        if (moved_matches and (original_absent or same_file)) or reverse_completed:
            eligible.append(item)
    if operation_id and operation_id != "latest":
        eligible = [item for item in eligible if item["id"] == operation_id]
    if not eligible:
        print("Нет выполненной сортировки, которую можно отменить.")
        return False
    item = max(eligible, key=lambda entry: entry.get("timestamp", ""))
    ensure_output_dir(output_dir, item["category"])
    source = output_dir / item["category"] / item["new_name"]
    target = input_dir / item["old_name"]
    digest = item["sha256"]
    recovery_state = (
        {"name_is_renamed": False, "is_categorized": False}
        if item.get("independent_version") in independent_history.SUPPORTED_VERSIONS else {}
    )
    if target.exists() or target.is_symlink():
        # Recover if the reverse hard-link move completed just before a crash.
        if (
            item.get("event") in {"planned", "failed"}
            and source.is_file() and not source.is_symlink()
            and target.is_file() and not target.is_symlink()
            and os.path.samefile(source, target)
            and sha256(target) == digest
            and (not item.get("file_id") or independent_history._matches(target, item))
        ):
            source.unlink()
            append_event(journal, item["id"], "undone", **recovery_state)
            print(f"Частичное перемещение восстановлено: Downloads/{target.name}")
            return True
        if (
            item.get("event") in {"undo_planned", "undo_failed"}
            and target.is_file() and not target.is_symlink()
            and sha256(target) == digest
            and (not item.get("file_id") or independent_history._matches(target, item))
            and not source.exists() and not source.is_symlink()
        ):
            append_event(journal, item["id"], "undone", **recovery_state)
            print(f"Отмена уже завершена: Downloads/{target.name}")
            return True
        if (
            item.get("event") in {"planned", "failed", "undo_planned", "undo_failed"}
            and source.is_file() and not source.is_symlink()
            and target.is_file() and not target.is_symlink()
            and os.path.samefile(source, target)
            and sha256(target) == digest
            and (not item.get("file_id") or independent_history._matches(target, item))
        ):
            source.unlink()
            append_event(journal, item["id"], "undone", **recovery_state)
            print(f"Отмена завершена после прерывания: Downloads/{target.name}")
            return True
        print(f"Отмена невозможна: исходное имя занято: {target.name}")
        return False
    if source.is_symlink() or not source.is_file():
        print(f"Отмена невозможна: перемещённый файл не найден: {source}")
        return False
    if sha256(source) != digest or (
        item.get("file_id") and not independent_history._matches(source, item)
    ):
        print(f"Отмена невозможна: хеш файла не совпадает: {source.name}")
        return False
    append_event(journal, item["id"], "undo_planned")
    try:
        expected_runtime_id = (
            independent_history._verified_runtime_file_id(source, item)
            if item.get("file_id") else None
        )
        move_without_overwrite(source, target, digest, expected_file_id=expected_runtime_id)
        append_event(journal, item["id"], "undone", **recovery_state)
        print(f"Отменено: {source.name} → Downloads/{target.name}")
        return True
    except (OSError, RuntimeError) as error:
        append_event(journal, item["id"], "undo_failed", error=str(error))
        print(f"Не удалось отменить сортировку: {error}")
        return False


def _execute_cli(args, parser):
    if args.existing_preview:
        print(json.dumps({"files": existing_preview()}, ensure_ascii=False))
        return 0
    if args.existing_file is not None:
        try:
            confirmed = json.loads(args.existing_file)
        except (ValueError, TypeError) as error:
            raise RuntimeError("Некорректное подтверждение файла") from error
        if not isinstance(confirmed, dict):
            raise RuntimeError("Некорректное подтверждение файла")
        name = confirmed.get("name")
        if (not isinstance(name, str) or not name or name in {".", ".."}
                or Path(name).name != name or "/" in name or "\\" in name):
            raise RuntimeError("Недопустимое имя исходного файла")
        diagnostic = io.StringIO()
        try:
            with redirect_stdout(diagnostic), redirect_stderr(diagnostic):
                result = sort_file(INPUT / name, confirmed=confirmed,
                                   expected_file_id=confirmed.get("file_id"))
            outcome = ("already_sorted" if result is SortOutcome.ALREADY_SORTED
                       else "moved" if isinstance(result, Path) else "error")
            message = diagnostic.getvalue().strip()
            if outcome == "error" and not message:
                message = "Файл отсутствует, изменился или недоступен. Обновите список."
        except (OSError, RuntimeError, ValueError) as error:
            outcome, message = "error", str(error)
        print(json.dumps({"outcome": outcome, "message": message}, ensure_ascii=False))
        return 0 if outcome in {"moved", "already_sorted"} else 1
    if args.file is not None:
        name = args.file
        if (
            not name
            or name in {".", ".."}
            or Path(name).name != name
            or "/" in name
            or "\\" in name
        ):
            parser.error("--file принимает только имя файла без пути")

        source = INPUT / name
        if not INPUT.is_dir() or INPUT.is_symlink():
            parser.error("Папка Downloads недоступна")

        result = sort_file(source, expected_file_id=args.expected_file_id)
        if result is SortOutcome.ALREADY_SORTED:
            print("Файл уже отсортирован: " + source.name)
            return 0
        if result is SortOutcome.SKIPPED_MANUALLY_RETURNED:
            print(f"Повторная сортировка пропущена: файл ранее возвращён вручную — {source.name}")
            # Keep the explicit CLI's refusal status. The UI recognizes this
            # precise diagnostic as an expected skip; it is never success or
            # permission to move the file again.
            return 1
        if result is None:
            print("Файл не перемещён.")
            return 1
    elif args.apply:
        return 0 if apply() else 1
    elif args.undo is not None:
        return 0 if undo(operation_id=args.undo) else 1
    elif args.independent_toggle is not None:
        operation_id, axis = args.independent_toggle
        print(independent_history.toggle(
            sys.modules[__name__], INPUT, HISTORY, set(MANAGED_CATEGORIES), operation_id, axis
        ))
    elif args.independent_rename is not None:
        operation_id, requested_name = args.independent_rename
        print(independent_history.rename_manual(
            sys.modules[__name__], INPUT, HISTORY, set(MANAGED_CATEGORIES), operation_id, requested_name
        ))
    elif args.history:
        print(json.dumps({"operations": operation_history(recover_pending=False)}, ensure_ascii=False))
    elif args.recover_history:
        print(json.dumps({"operations": operation_history(recover_pending=True)}, ensure_ascii=False))
    elif args.clear_history:
        clear_history()
        print("История очищена.")
    elif args.pending:
        print_pending_moves()
    else:
        preview()
    return 0


def main(argv=None):
    parser = argparse.ArgumentParser(description="Безопасная сортировка файлов из Downloads в Smart Downloads.")
    modes = parser.add_mutually_exclusive_group()
    modes.add_argument("--existing-preview", action="store_true", help="Read-only JSON consent snapshot")
    modes.add_argument("--existing-file", metavar="JSON", help="Sort one explicitly confirmed snapshot")
    modes.add_argument("--preview", action="store_true", help="Показать план без перемещений (по умолчанию)")
    modes.add_argument("--apply", action="store_true", help="Переместить файлы в Smart Downloads и записать журнал")
    modes.add_argument("--file", metavar="FILENAME", help="Отсортировать один файл из Downloads")
    parser.add_argument("--expected-file-id", metavar="DEVICE:INODE")
    modes.add_argument("--undo", nargs="?", const="latest", metavar="OPERATION_ID", help="Отменить последнюю сортировку или указанную операцию")
    modes.add_argument("--independent-toggle", nargs=2, metavar=("OPERATION_ID", "AXIS"), help="Переключить имя или расположение в безопасной истории")
    modes.add_argument("--independent-rename", nargs=2, metavar=("OPERATION_ID", "NAME"), help="Задать ручное имя для записи с неизменённым именем")
    modes.add_argument("--history", action="store_true", help="Показать журнал операций в формате JSON")
    modes.add_argument("--recover-history", action="store_true", help="Восстановить незавершённые операции и показать журнал")
    modes.add_argument("--clear-history", action="store_true", help="Скрыть старые операции из истории, не меняя файлы")
    modes.add_argument("--pending", action="store_true", help="Показать staging-файлы и предложения для ручного решения")
    args = parser.parse_args(argv)

    # History reads are coordinated but read-only; recovery requires an explicit mode.
    requires_coordination = any((
        args.existing_file is not None,
        args.file is not None,
        args.apply,
        args.undo is not None,
        args.independent_toggle is not None,
        args.independent_rename is not None,
        args.history,
        args.recover_history,
        args.clear_history,
    ))
    if requires_coordination:
        with engine_operation_lock(LAB, exclusive=not args.history):
            return _execute_cli(args, parser)
    return _execute_cli(args, parser)


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (OSError, RuntimeError) as error:
        raise SystemExit(f"Операция остановлена: {error}") from error
