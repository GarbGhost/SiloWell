import json
import os
from pathlib import Path
import select
import subprocess
import sys
import tempfile
import time
import unittest


PROJECT = Path(__file__).resolve().parents[1]
ENGINE = PROJECT / "Engine"
SANDBOX = PROJECT / "Tests/DownloadsSandbox"
SORT_SCRIPT = ENGINE / "sort.py"
RENAME_SCRIPT = ENGINE / "safe_rename.py"


class EngineOperationLockTests(unittest.TestCase):
    def setUp(self):
        temp_root = SANDBOX / "Temp"
        temp_root.mkdir(parents=True, exist_ok=True)
        self.temporary = tempfile.TemporaryDirectory(prefix="engine-operation-lock-", dir=temp_root)
        self.root = Path(self.temporary.name)
        self.downloads = self.root / "Downloads"
        self.data = self.root / "Data"
        self.downloads.mkdir()
        self.environment = os.environ.copy()
        self.environment.update({
            "SMART_DOWNLOADS_DOWNLOADS": str(self.downloads),
            "SMART_DOWNLOADS_DATA": str(self.data),
            "PYTHONDONTWRITEBYTECODE": "1",
        })
        self.holders = []

    def tearDown(self):
        for holder in self.holders:
            if holder.poll() is None:
                if holder.stdin:
                    holder.stdin.close()
                try:
                    holder.wait(timeout=3)
                except subprocess.TimeoutExpired:
                    holder.terminate()
                    holder.wait(timeout=3)
            for stream in (holder.stdin, holder.stdout, holder.stderr):
                if stream and not stream.closed:
                    stream.close()
        self.temporary.cleanup()

    def run_engine(self, script, *arguments, timeout=8):
        return subprocess.run(
            [sys.executable, "-B", str(script), *arguments],
            env=self.environment,
            capture_output=True,
            text=True,
            timeout=timeout,
        )

    @staticmethod
    def collect_process(process, timeout=5):
        try:
            return process.communicate(timeout=timeout)
        finally:
            for stream in (process.stdin, process.stdout, process.stderr):
                if stream and not stream.closed:
                    stream.close()

    def start_lock_holder(self, *, exclusive, crash=False):
        script = (
            "import os, sys\n"
            "from pathlib import Path\n"
            "sys.path.insert(0, sys.argv[1])\n"
            "from operation_lock import engine_operation_lock\n"
            "with engine_operation_lock(Path(os.environ['SMART_DOWNLOADS_DATA']), "
            "exclusive=sys.argv[2] == 'exclusive', timeout=2):\n"
            " print('LOCKED', flush=True)\n"
            + (" os._exit(23)\n" if crash else " sys.stdin.read(1)\n")
        )
        process = subprocess.Popen(
            [sys.executable, "-B", "-c", script, str(ENGINE), "exclusive" if exclusive else "shared"],
            env=self.environment,
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
        )
        self.holders.append(process)
        ready, _, _ = select.select([process.stdout], [], [], 3)
        self.assertTrue(ready, "Процесс не подтвердил получение тестового lock")
        self.assertEqual(process.stdout.readline().strip(), "LOCKED")
        return process

    @staticmethod
    def release_holder(process):
        if process.stdin:
            process.stdin.write("x")
            process.stdin.close()
        process.wait(timeout=3)
        for stream in (process.stdout, process.stderr):
            if stream and not stream.closed:
                stream.close()

    def test_test_lock_is_fixture_local_persistent_and_exception_safe(self):
        sys.path.insert(0, str(ENGINE))
        try:
            from operation_lock import engine_operation_lock, engine_operation_lock_path
        finally:
            sys.path.remove(str(ENGINE))

        lock_path = engine_operation_lock_path(self.data)
        self.assertTrue(lock_path.resolve().is_relative_to(SANDBOX.resolve()))
        with self.assertRaisesRegex(RuntimeError, "fixture exception"):
            with engine_operation_lock(self.data, exclusive=True, timeout=0.2):
                raise RuntimeError("fixture exception")
        self.assertTrue(lock_path.is_file())
        self.assertEqual(lock_path.read_bytes(), b"")
        with engine_operation_lock(self.data, exclusive=True, timeout=0.2):
            pass

    def test_two_independent_engine_processes_share_the_barrier_without_deadlock(self):
        first_file = self.downloads / "first.pdf"
        second_file = self.downloads / "second.pdf"
        first_file.write_bytes(b"first synthetic payload")
        second_file.write_bytes(b"second synthetic payload")

        first = subprocess.Popen(
            [sys.executable, "-B", str(SORT_SCRIPT), "--file", first_file.name],
            env=self.environment, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
        )
        second = subprocess.Popen(
            [sys.executable, "-B", str(SORT_SCRIPT), "--file", second_file.name],
            env=self.environment, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
        )
        first_output = self.collect_process(first, timeout=8)
        second_output = self.collect_process(second, timeout=8)
        self.assertEqual(first.returncode, 0, first_output)
        self.assertEqual(second.returncode, 0, second_output)

        history = [json.loads(line) for line in (self.data / "sort_history.jsonl").read_text().splitlines()]
        self.assertEqual({entry["old_name"] for entry in history if entry["event"] == "planned"}, {"first.pdf", "second.pdf"})
        self.assertTrue((self.downloads / "Документы/first.pdf").is_file())
        self.assertTrue((self.downloads / "Документы/second.pdf").is_file())

    def test_mutating_sort_waits_for_exclusive_lock_before_first_write(self):
        source = self.downloads / "wait-for-lock.pdf"
        source.write_bytes(b"synthetic bytes")
        holder = self.start_lock_holder(exclusive=True)
        process = subprocess.Popen(
            [sys.executable, "-B", str(SORT_SCRIPT), "--apply"],
            env=self.environment, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
        )
        try:
            with self.assertRaises(subprocess.TimeoutExpired):
                process.wait(timeout=0.2)
            self.assertTrue(source.is_file())
            self.assertFalse((self.data / "sort_history.jsonl").exists())
            self.assertFalse((self.downloads / "Документы/wait-for-lock.pdf").exists())
        finally:
            self.release_holder(holder)
        output = self.collect_process(process)
        self.assertEqual(process.returncode, 0, output)
        self.assertFalse(source.exists())
        self.assertTrue((self.downloads / "Документы/wait-for-lock.pdf").is_file())

    def test_lock_wait_has_a_bounded_timeout(self):
        sys.path.insert(0, str(ENGINE))
        try:
            from operation_lock import EngineOperationLockError, engine_operation_lock
        finally:
            sys.path.remove(str(ENGINE))

        holder = self.start_lock_holder(exclusive=True)
        started = time.monotonic()
        try:
            with self.assertRaisesRegex(EngineOperationLockError, "тайм-аут"):
                with engine_operation_lock(self.data, timeout=0.12):
                    self.fail("Ожидание должно завершиться тайм-аутом")
        finally:
            self.release_holder(holder)
        elapsed = time.monotonic() - started
        self.assertGreaterEqual(elapsed, 0.10)
        self.assertLess(elapsed, 1.0)

    def test_abrupt_lock_owner_exit_releases_kernel_lock_without_deleting_file(self):
        holder = self.start_lock_holder(exclusive=True, crash=True)
        self.assertEqual(holder.wait(timeout=3), 23)
        lock_path = self.root / ".silowell-downloads-engine-operations.lock"
        self.assertTrue(lock_path.is_file())

        sys.path.insert(0, str(ENGINE))
        try:
            from operation_lock import engine_operation_lock
        finally:
            sys.path.remove(str(ENGINE))
        with engine_operation_lock(self.data, exclusive=True, timeout=0.5):
            pass
        self.assertTrue(lock_path.is_file())

    def test_history_and_undo_redo_are_coordinated(self):
        source = self.downloads / "undo-redo.pdf"
        source.write_bytes(b"undo redo synthetic payload")
        applied = self.run_engine(SORT_SCRIPT, "--apply")
        self.assertEqual(applied.returncode, 0, applied.stderr)
        destination = self.downloads / "Документы/undo-redo.pdf"
        history_path = self.data / "sort_history.jsonl"
        operations = [json.loads(line) for line in history_path.read_text().splitlines()]
        operation_id = next(item["id"] for item in operations if item["event"] == "applied")

        holder = self.start_lock_holder(exclusive=True)
        history_process = subprocess.Popen(
            [sys.executable, "-B", str(SORT_SCRIPT), "--history"],
            env=self.environment, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
        )
        undo_process = subprocess.Popen(
            [sys.executable, "-B", str(SORT_SCRIPT), "--independent-toggle", operation_id, "location"],
            env=self.environment, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
        )
        try:
            with self.assertRaises(subprocess.TimeoutExpired):
                history_process.wait(timeout=0.2)
            with self.assertRaises(subprocess.TimeoutExpired):
                undo_process.wait(timeout=0.2)
            self.assertTrue(destination.is_file())
            self.assertFalse(source.exists())
        finally:
            self.release_holder(holder)
        history_output = self.collect_process(history_process)
        undo_output = self.collect_process(undo_process)
        self.assertNotEqual(history_output[0], "")
        self.assertNotEqual(undo_output[0], "")
        self.assertEqual(history_process.returncode, 0)
        self.assertEqual(undo_process.returncode, 0)
        self.assertTrue(source.is_file())
        self.assertFalse(destination.exists())

        redone = self.run_engine(SORT_SCRIPT, "--independent-toggle", operation_id, "location")
        self.assertEqual(redone.returncode, 0, redone.stderr)
        self.assertFalse(source.exists())
        self.assertTrue(destination.is_file())

        journal_before_clear = history_path.read_bytes()
        holder = self.start_lock_holder(exclusive=True)
        clear_process = subprocess.Popen(
            [sys.executable, "-B", str(SORT_SCRIPT), "--clear-history"],
            env=self.environment, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
        )
        try:
            with self.assertRaises(subprocess.TimeoutExpired):
                clear_process.wait(timeout=0.2)
            self.assertEqual(history_path.read_bytes(), journal_before_clear)
        finally:
            self.release_holder(holder)
        self.assertNotEqual(self.collect_process(clear_process)[0], "")
        self.assertEqual(clear_process.returncode, 0)
        self.assertIn(b'"event":"history_cleared"', history_path.read_bytes())

    def test_safe_rename_entrypoint_waits_for_exclusive_lock(self):
        source = self.downloads / "download_8831.pdf"
        source.write_bytes(b"safe rename synthetic payload")
        fake_bin = self.root / "bin"
        fake_bin.mkdir()
        fake_exiftool = fake_bin / "exiftool"
        fake_exiftool.write_text("#!/bin/sh\nprintf '%s\\n' '[{\"Title\":\"Synthetic Report\"}]'\n")
        fake_exiftool.chmod(0o755)
        self.environment["PATH"] = str(fake_bin) + os.pathsep + self.environment.get("PATH", "")
        holder = self.start_lock_holder(exclusive=True)
        process = subprocess.Popen(
            [sys.executable, "-B", str(RENAME_SCRIPT), "--apply"],
            env=self.environment, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
        )
        try:
            with self.assertRaises(subprocess.TimeoutExpired):
                process.wait(timeout=0.2)
            self.assertTrue(source.is_file())
            self.assertFalse((self.data / "rename_history.jsonl").exists())
        finally:
            self.release_holder(holder)
        output = self.collect_process(process)
        self.assertEqual(process.returncode, 0, output)
        self.assertFalse(source.exists())
        self.assertTrue((self.downloads / "Synthetic Report.pdf").is_file())

    def test_sandbox_symlink_cannot_redirect_the_test_lock_outside(self):
        sys.path.insert(0, str(ENGINE))
        try:
            from operation_lock import EngineOperationLockError, engine_operation_lock_path
        finally:
            sys.path.remove(str(ENGINE))

        escaped = self.root / "escaped-data"
        escaped.symlink_to(PROJECT / "App", target_is_directory=True)
        with self.assertRaises(EngineOperationLockError):
            engine_operation_lock_path(escaped)


if __name__ == "__main__":
    unittest.main()
