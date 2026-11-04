#!/opt/homebrew/bin/python3.12
"""Conservative, journaled renaming for technical filenames in Smart Downloads."""

from pathlib import Path
import argparse
import ctypes
import hashlib
import os
import stat
import sys
import unicodedata
import uuid
from operation_lock import engine_operation_lock

HOME = Path.home()
LAB = Path(os.environ.get("SMART_DOWNLOADS_DATA", HOME / ".local/share/smart-downloads"))
INPUT = Path(os.environ.get("SMART_DOWNLOADS_DOWNLOADS", HOME / "Downloads"))
HISTORY = LAB / "rename_history.jsonl"

sys.path.insert(0, str(LAB))

from metadata_reader import read_metadata
from name_generator import suggest_name
from filename_analyzer import TECHNICAL_NAMES, YOUTUBE_ID
from rename_journal import append_event as _append_event, read_operations as _read_operations
from download_origin import download_origin_basename
from rename_policy import ALLOWED_EXTENSIONS

CHUNK_SIZE = 1024 * 1024


def sha256(file):
    digest = hashlib.sha256()
    with file.open("rb") as stream:
        for chunk in iter(lambda: stream.read(CHUNK_SIZE), b""):
            digest.update(chunk)
    return digest.hexdigest()


def is_allowed_source_name(name):
    """Validate a journaled source basename without requiring the file to exist."""
    path = Path(name)
    if path.name != name or path.suffix.lower() not in ALLOWED_EXTENSIONS:
        return False
    stem = unicodedata.normalize("NFC", path.stem)
    clean = YOUTUBE_ID.sub("", stem).strip()
    return TECHNICAL_NAMES.fullmatch(clean) is not None


def is_candidate(file):
    """Allow supported media/doc extensions with a technical source name."""
    return (
        not file.is_symlink()
        and file.is_file()
        and is_allowed_source_name(file.name)
    )


def get_proposal(file):
    """Return a safe suggested basename, or None for anything out of scope."""
    if not is_candidate(file):
        return None

    metadata = read_metadata(file)
    suggestion = _validated_suggestion(file, suggest_name(file, metadata))
    if suggestion:
        return suggestion
    return _validated_suggestion(file, download_origin_basename(file))


def _validated_suggestion(file, suggestion):
    if not suggestion:
        return None
    suggestion = unicodedata.normalize("NFC", suggestion)
    if (Path(suggestion).name != suggestion or suggestion in {".", ".."}
            or suggestion.startswith(".")):
        return None
    if Path(suggestion).suffix.lower() != file.suffix.lower():
        return None
    if (
        any(unicodedata.category(char).startswith("C") for char in suggestion)
        or any(char in '<>:"/\\|?*' for char in suggestion)
        or suggestion.endswith((".", " "))
        or suggestion.split(".", 1)[0].upper() in {
            "CON", "PRN", "AUX", "NUL",
            *(f"COM{index}" for index in range(1, 10)),
            *(f"LPT{index}" for index in range(1, 10)),
        }
    ):
        return None
    if suggestion.casefold() == unicodedata.normalize("NFC", file.name).casefold():
        return None
    return suggestion


def _safe_regular_file(path):
    return not path.is_symlink() and path.is_file()


def _rename_exclusive(source_name, target_name, directory_fd):
    """Rename names within one pinned directory without replacing a target."""
    if sys.platform != "darwin":
        raise RuntimeError("Безопасное переименование поддерживается только через macOS renameatx_np")
    libc = ctypes.CDLL(None, use_errno=True)
    rename = getattr(libc, "renameatx_np", None)
    if rename is None:
        raise RuntimeError("macOS renameatx_np недоступен; переименование остановлено")
    rename.argtypes = (
        ctypes.c_int, ctypes.c_char_p, ctypes.c_int, ctypes.c_char_p, ctypes.c_uint,
    )
    rename.restype = ctypes.c_int
    result = rename(
        directory_fd, os.fsencode(source_name),
        directory_fd, os.fsencode(target_name), 0x00000004,  # Darwin RENAME_EXCL
    )
    if result != 0:
        error_number = ctypes.get_errno()
        raise OSError(error_number, os.strerror(error_number), target_name)


def _hash_open_file(descriptor):
    digest = hashlib.sha256()
    os.lseek(descriptor, 0, os.SEEK_SET)
    while True:
        chunk = os.read(descriptor, CHUNK_SIZE)
        if not chunk:
            return digest.hexdigest()
        digest.update(chunk)


def _restore_claimed_file(directory_fd, staged_name, source_name):
    try:
        _rename_exclusive(staged_name, source_name, directory_fd)
    except OSError as error:
        raise RuntimeError(
            "Исходное имя занято конкурентным файлом; сохранённый файл оставлен "
            f"по пути staging: {staged_name}"
        ) from error


def _move_without_overwrite(source, target, expected_hash):
    """Claim and rename one verified directory entry without replacing names."""
    source = Path(source)
    target = Path(target)
    if source.parent != target.parent:
        raise RuntimeError("Безопасное переименование разрешено только внутри одной папки")
    if sys.platform != "darwin":
        raise RuntimeError("Безопасное переименование доступно только на macOS")

    nofollow = getattr(os, "O_NOFOLLOW", 0)
    directory_fd = os.open(
        source.parent,
        os.O_RDONLY | getattr(os, "O_DIRECTORY", 0) | nofollow,
    )
    descriptor = None
    staged_name = f".silowell-rename-{uuid.uuid4().hex}.pending"
    try:
        descriptor = os.open(source.name, os.O_RDONLY | nofollow, dir_fd=directory_fd)
        opened = os.fstat(descriptor)
        if not stat.S_ISREG(opened.st_mode):
            raise RuntimeError(f"Исходный файл отсутствует или небезопасен: {source.name}")
        identity = (opened.st_dev, opened.st_ino)
        if _hash_open_file(descriptor) != expected_hash:
            raise RuntimeError(f"Хеш файла изменился: {source.name}")

        # This atomic claim moves whichever entry currently owns the source name.
        # Comparing it with the already-open descriptor detects a raced replacement.
        _rename_exclusive(source.name, staged_name, directory_fd)
        claimed = os.stat(staged_name, dir_fd=directory_fd, follow_symlinks=False)
        if (claimed.st_dev, claimed.st_ino) != identity:
            _restore_claimed_file(directory_fd, staged_name, source.name)
            raise RuntimeError(f"Исходный файл заменён при захвате: {source.name}")
        if _hash_open_file(descriptor) != expected_hash:
            _restore_claimed_file(directory_fd, staged_name, source.name)
            raise RuntimeError(f"Хеш файла изменился во время операции: {source.name}")
        try:
            os.stat(source.name, dir_fd=directory_fd, follow_symlinks=False)
        except FileNotFoundError:
            pass
        else:
            _restore_claimed_file(directory_fd, staged_name, source.name)
            raise RuntimeError(f"Исходное имя занято конкурентным файлом: {source.name}")

        try:
            _rename_exclusive(staged_name, target.name, directory_fd)
        except BaseException:
            _restore_claimed_file(directory_fd, staged_name, source.name)
            raise

        moved = os.stat(target.name, dir_fd=directory_fd, follow_symlinks=False)
        source_replaced = False
        try:
            os.stat(source.name, dir_fd=directory_fd, follow_symlinks=False)
            source_replaced = True
        except FileNotFoundError:
            pass
        if (
            source_replaced or (moved.st_dev, moved.st_ino) != identity
            or _hash_open_file(descriptor) != expected_hash
        ):
            try:
                _rename_exclusive(target.name, source.name, directory_fd)
            except OSError as error:
                raise RuntimeError(
                    "Проверка после переименования не пройдена; исходные данные "
                    f"сохранены по пути: {target}"
                ) from error
            raise RuntimeError(f"Исходное имя или содержимое изменилось: {source.name}")
    finally:
        if descriptor is not None:
            os.close(descriptor)
        os.close(directory_fd)


def preview(input_dir=INPUT):
    candidates = sorted(
        (file for file in input_dir.iterdir() if is_candidate(file)),
        key=lambda file: (file.name.casefold(), file.name),
    )
    for file in candidates:
        name = file.name
        suggestion = get_proposal(file)
        if not suggestion:
            print(f"Пропущено: {name} (нет безопасного предложения или файл недоступен)")
            continue
        target = input_dir / suggestion
        if target.exists() or target.is_symlink():
            print(f"Конфликт имени: {name} → {suggestion}")
            continue
        print(f"Было:   {name}\nСтанет: {suggestion}\nПредварительный просмотр — файл не изменён.")
    if not candidates:
        print("Технические имена среди поддерживаемых файлов не найдены.")


def apply_file(source, journal=HISTORY):
    """Rename one stable incoming file; return its current path on every outcome."""
    source = Path(source)
    if source.parent != INPUT or not is_candidate(source):
        return source
    suggestion = get_proposal(source)
    if not suggestion:
        return source
    target = source.with_name(suggestion)
    if target.exists() or target.is_symlink():
        print(f"Конфликт имени: {source.name} → {target.name}")
        return source

    digest = sha256(source)
    operation_id = uuid.uuid4().hex
    _append_event(
        journal, operation_id, "planned", old_name=source.name,
        new_name=suggestion, sha256=digest,
    )
    try:
        _move_without_overwrite(source, target, digest)
        _append_event(journal, operation_id, "applied")
        print(f"Переименовано: {source.name} → {target.name} (операция {operation_id})")
        return target
    except (OSError, RuntimeError) as error:
        _append_event(journal, operation_id, "failed", error=str(error))
        print(f"Не выполнено: {source.name}: {error}")
        return source


def apply_renames(input_dir=INPUT, journal=HISTORY):
    # Never append to a journal whose existing history cannot be interpreted.
    _read_operations(journal)
    operations = 0
    candidates = sorted(
        (file for file in input_dir.iterdir() if is_candidate(file)),
        key=lambda file: (file.name.casefold(), file.name),
    )
    for source in candidates:
        if apply_file(source, journal) != source:
            operations += 1
    if not operations:
        print("Переименований не выполнено.")


def undo(input_dir=INPUT, journal=HISTORY, operation_id=None):
    operations = _read_operations(journal)
    eligible = []
    for item in operations.values():
        if (
            item.get("event") not in {
                "applied", "planned", "failed", "undo_planned", "undo_failed"
            }
            or not isinstance(item.get("old_name"), str)
            or not is_allowed_source_name(item["old_name"])
            or not isinstance(item.get("new_name"), str)
            or Path(item["new_name"]).name != item["new_name"]
            or not isinstance(item.get("sha256"), str)
        ):
            continue
        if item["event"] in {"applied", "undo_planned", "undo_failed"}:
            eligible.append(item)
            continue
        moved = input_dir / item["new_name"]
        original = input_dir / item["old_name"]
        moved_matches = _safe_regular_file(moved) and sha256(moved) == item["sha256"]
        original_absent = not original.exists() and not original.is_symlink()
        same_file = (
            moved_matches and _safe_regular_file(original)
            and os.path.samefile(moved, original)
        )
        reverse_completed = (
            item["event"] in {"undo_planned", "undo_failed"}
            and original_absent is False
            and _safe_regular_file(original)
            and sha256(original) == item["sha256"]
            and not moved.exists() and not moved.is_symlink()
        )
        if (moved_matches and (original_absent or same_file)) or reverse_completed:
            eligible.append(item)
    if operation_id and operation_id != "latest":
        eligible = [item for item in eligible if item["id"] == operation_id]
    if not eligible:
        print("Нет выполненной операции, которую можно отменить.")
        return False

    item = max(eligible, key=lambda entry: entry.get("timestamp", ""))
    source = input_dir / item["new_name"]
    target = input_dir / item["old_name"]
    digest = item["sha256"]
    if target.exists() or target.is_symlink():
        # Recover the narrow crash window where the reverse move finished but
        # the final journal event was not flushed.
        if (
            item.get("event") in {"planned", "failed"}
            and _safe_regular_file(source)
            and _safe_regular_file(target)
            and os.path.samefile(source, target)
            and sha256(target) == digest
        ):
            source.unlink()
            _append_event(journal, item["id"], "undone")
            print(f"Частичное переименование восстановлено: {target.name}")
            return True
        if (
            item.get("event") in {
                "undo_planned", "undo_failed"
            }
            and _safe_regular_file(target)
            and sha256(target) == digest
            and not source.exists()
            and not source.is_symlink()
        ):
            _append_event(journal, item["id"], "undone")
            print(f"Отмена уже завершена: {target.name}")
            return True
        print(f"Отмена невозможна: исходное имя занято: {target.name}")
        return False
    if not _safe_regular_file(source):
        print(f"Отмена невозможна: переименованный файл отсутствует или небезопасен: {source.name}")
        return False
    if sha256(source) != digest:
        print(f"Отмена невозможна: хеш файла не совпадает: {source.name}")
        return False

    _append_event(journal, item["id"], "undo_planned")
    try:
        _move_without_overwrite(source, target, digest)
        _append_event(journal, item["id"], "undone")
        print(f"Отменено: {source.name} → {target.name}")
        return True
    except (OSError, RuntimeError) as error:
        _append_event(journal, item["id"], "undo_failed", error=str(error))
        print(f"Не удалось отменить переименование: {error}")
        return False


def main(argv=None):
    parser = argparse.ArgumentParser(description="Безопасное переименование файлов с техническими именами в Smart Downloads.")
    modes = parser.add_mutually_exclusive_group()
    modes.add_argument("--preview", action="store_true", help="Показать предложения без изменений (режим по умолчанию)")
    modes.add_argument("--apply", action="store_true", help="Применить безопасные переименования")
    modes.add_argument("--undo", nargs="?", const="latest", metavar="OPERATION_ID", help="Отменить последнее переименование или указанную операцию")
    args = parser.parse_args(argv)

    if not INPUT.is_dir() or INPUT.is_symlink():
        raise SystemExit(f"Папка загрузок недоступна или является ссылкой: {INPUT}")
    try:
        def execute():
            if args.apply:
                apply_renames()
            elif args.undo is not None:
                undo(operation_id=args.undo)
            else:
                preview()

        if args.apply or args.undo is not None:
            with engine_operation_lock(LAB):
                execute()
        else:
            execute()
    except (OSError, RuntimeError) as error:
        raise SystemExit(f"Операция остановлена: {error}") from error


if __name__ == "__main__":
    main()
