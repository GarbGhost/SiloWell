"""Cross-process coordination between mutating Engine commands and migration."""

from contextlib import contextmanager
import errno
import fcntl
import os
from pathlib import Path
import stat
import time


DEFAULT_WAIT_TIMEOUT_SECONDS = 30.0
_LOCK_FILENAME = ".silowell-downloads-engine-operations.lock"
_PRODUCTION_LOCK_PREFIX = "silowell-downloads-engine-operations-"


class EngineOperationLockError(RuntimeError):
    """The operation lock could not be acquired safely or in time."""


def _is_within(path: Path, root: Path) -> bool:
    try:
        path.relative_to(root)
        return True
    except ValueError:
        return False


def engine_operation_lock_path(data_directory) -> Path:
    """Return a stable production path or a fixture-local sandbox path.

    Production lock identity is per uid and independent of Application Support.
    Synthetic repository tests use a sibling lock next to their explicit Data
    directory, so no test process can contend on the production lock.
    """
    data_path = Path(data_directory).expanduser()
    lexical_data = Path(os.path.abspath(data_path))

    explicit_test_mode = os.environ.get("SMART_DOWNLOADS_TEST_MODE") == "1"
    configured_project = os.environ.get("SMART_DOWNLOADS_PROJECT_ROOT")
    if configured_project:
        project_root = Path(configured_project).expanduser().resolve(strict=True)
    else:
        project_root = Path(__file__).resolve().parent.parent
    sandbox_root = project_root / "Tests/DownloadsSandbox"

    if explicit_test_mode:
        configured_sandbox = os.environ.get("SMART_DOWNLOADS_SANDBOX_ROOT", "")
        if not configured_sandbox:
            raise EngineOperationLockError("Путь тестовой песочницы для Engine не задан.")
        supplied_sandbox = Path(configured_sandbox).expanduser()
        if Path(os.path.abspath(supplied_sandbox)) != sandbox_root:
            raise EngineOperationLockError("Путь тестовой песочницы для Engine не совпадает с проектом.")
        sandbox_root = sandbox_root.resolve(strict=True)
        resolved_data = data_path.resolve(strict=False)
        if not _is_within(resolved_data, sandbox_root):
            raise EngineOperationLockError("Тестовый lock Engine нельзя вынести за пределы DownloadsSandbox.")
        lock_parent = resolved_data.parent
        if not _is_within(lock_parent, sandbox_root):
            lock_parent = sandbox_root / "Temp"
        if not lock_parent.is_dir() or lock_parent.is_symlink():
            raise EngineOperationLockError("Каталог тестового lock Engine небезопасен или недоступен.")
        return lock_parent / _LOCK_FILENAME

    lexical_sandbox = Path(os.path.abspath(sandbox_root))
    if _is_within(lexical_data, lexical_sandbox):
        resolved_sandbox = sandbox_root.resolve(strict=True)
        resolved_data = data_path.resolve(strict=False)
        if not _is_within(resolved_data, resolved_sandbox):
            raise EngineOperationLockError("Путь тестовых данных Engine выходит за DownloadsSandbox.")
        lock_parent = resolved_data.parent
        if not _is_within(lock_parent, resolved_sandbox):
            lock_parent = resolved_sandbox / "Temp"
        if not lock_parent.is_dir() or lock_parent.is_symlink():
            raise EngineOperationLockError("Каталог тестового lock Engine небезопасен или недоступен.")
        return lock_parent / _LOCK_FILENAME

    return Path("/tmp") / f"{_PRODUCTION_LOCK_PREFIX}{os.getuid()}.lock"


@contextmanager
def engine_operation_lock(
    data_directory,
    *,
    exclusive: bool = False,
    timeout: float = DEFAULT_WAIT_TIMEOUT_SECONDS,
):
    """Hold a shared Engine-operation lock, or exclusive migration lock.

    A bounded nonblocking flock loop keeps callers cancellable by process
    termination and prevents an Engine subprocess from waiting indefinitely.
    The lock file is persistent and carries no PID; kernel flock ownership is
    released automatically when the descriptor closes or the process exits.
    """
    if timeout < 0:
        raise ValueError("Тайм-аут блокировки Engine не может быть отрицательным.")
    lock_path = engine_operation_lock_path(data_directory)
    flags = os.O_CREAT | os.O_RDWR | getattr(os, "O_CLOEXEC", 0) | getattr(os, "O_NOFOLLOW", 0)
    try:
        descriptor = os.open(lock_path, flags, 0o600)
    except OSError as error:
        raise EngineOperationLockError(f"Не удалось открыть lock Engine: {error}") from error

    try:
        info = os.fstat(descriptor)
        if not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid() or info.st_nlink != 1:
            raise EngineOperationLockError("Файл lock Engine небезопасен.")
        os.fchmod(descriptor, 0o600)

        expected_mode = fcntl.LOCK_EX if exclusive else fcntl.LOCK_SH
        deadline = time.monotonic() + timeout
        while True:
            try:
                fcntl.flock(descriptor, expected_mode | fcntl.LOCK_NB)
                break
            except OSError as error:
                if error.errno == errno.EINTR:
                    continue
                if error.errno not in (errno.EAGAIN, errno.EACCES):
                    raise EngineOperationLockError(f"Не удалось получить lock Engine: {error}") from error
                remaining = deadline - time.monotonic()
                if remaining <= 0:
                    raise EngineOperationLockError(
                        f"Ожидание блокировки Downloads завершилось по тайм-ауту ({timeout:g} с)."
                    ) from error
                time.sleep(min(0.05, remaining))

        path_info = os.stat(lock_path, follow_symlinks=False)
        if (path_info.st_dev, path_info.st_ino) != (info.st_dev, info.st_ino):
            raise EngineOperationLockError("Файл lock Engine был заменён во время получения блокировки.")
        yield lock_path
    finally:
        try:
            fcntl.flock(descriptor, fcntl.LOCK_UN)
        finally:
            os.close(descriptor)
