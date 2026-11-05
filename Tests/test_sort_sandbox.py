import os
import json
import plistlib
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from contextlib import redirect_stdout
from io import StringIO
from unittest.mock import patch


PROJECT = Path(__file__).resolve().parents[1]
SCRIPT = PROJECT / "Engine/sort.py"


class SortSandboxIntegrationTests(unittest.TestCase):
    def setUp(self):
        fixture_parent = PROJECT / "Tests/DownloadsSandbox/Temp"
        fixture_parent.mkdir(parents=True, exist_ok=True)
        self.temp = tempfile.TemporaryDirectory(
            prefix="silowell-sort-",
            dir=fixture_parent,
        )
        root = Path(self.temp.name)
        self.downloads = root / "Downloads"
        self.data = root / "Data"
        self.downloads.mkdir()
        self.environment = os.environ.copy()
        self.environment["SMART_DOWNLOADS_DOWNLOADS"] = str(self.downloads)
        self.environment["SMART_DOWNLOADS_DATA"] = str(self.data)

    def tearDown(self):
        self.temp.cleanup()

    def run_sorter(self, *arguments):
        return subprocess.run(
            [sys.executable, str(SCRIPT), *arguments],
            env=self.environment,
            capture_output=True,
            text=True,
            timeout=15,
        )

    def sorter_module(self):
        sys.path.insert(0, str(PROJECT / "Engine"))
        try:
            import sort as sorter
        finally:
            sys.path.remove(str(PROJECT / "Engine"))
        return sorter

    def make_app_bundle(self, name="Synthetic.app", root=None, *, valid=True, external_link=False):
        bundle = (root or self.downloads) / name
        contents = bundle / "Contents"
        macos = contents / "MacOS"
        macos.mkdir(parents=True)
        info = {
            "CFBundlePackageType": "APPL",
            "CFBundleExecutable": "FixtureExecutable",
            "CFBundleIdentifier": "test.silowell.fixture",
        }
        if not valid:
            info["CFBundlePackageType"] = "BNDL"
        with (contents / "Info.plist").open("wb") as stream:
            plistlib.dump(info, stream)
        executable = macos / "FixtureExecutable"
        executable.write_bytes(b"synthetic executable; never launched")
        executable.chmod(0o755)
        resource = contents / "Resources"
        resource.mkdir()
        (resource / "payload.txt").write_bytes(b"bundle payload")
        (contents / "Versions").mkdir()
        (contents / "Versions" / "Current").symlink_to("../Resources")
        if external_link:
            (contents / "outside").symlink_to("../../../../outside-user-data")
        return bundle

    def test_app_bundle_validation_preview_sort_history_undo_redo_and_metadata_preservation(self):
        sorter = self.sorter_module()
        bundle = self.make_app_bundle()
        before_mode = bundle.stat().st_mode
        self.assertTrue(sorter.independent_history.is_valid_app_bundle(bundle))
        rows = sorter.existing_preview(self.downloads, self.downloads)
        row = next(item for item in rows if item["name"] == bundle.name)
        self.assertEqual((row["category"], row["file_kind"]), ("Программы", "app_bundle"))
        expected_logical_size = sum(
            path.stat().st_size for path in bundle.rglob("*") if path.is_file() and not path.is_symlink()
        )
        self.assertEqual(row["size"], expected_logical_size)
        journal = self.data / "sort_history.jsonl"
        with patch.object(sorter, "INPUT", self.downloads), patch.object(sorter, "OUTPUT", self.downloads):
            moved = sorter.sort_file(bundle, journal, wait_for_stability=False,
                                     expected_file_id=row["file_id"], confirmed=row)
        self.assertEqual(moved, self.downloads / "Программы" / bundle.name)
        self.assertEqual((moved / "Contents" / "Resources" / "payload.txt").read_bytes(), b"bundle payload")
        self.assertEqual((moved / "Contents" / "Versions" / "Current").readlink(), Path("../Resources"))
        self.assertEqual(moved.stat().st_mode, before_mode)
        operation = next(iter(__import__("rename_journal").read_operations(journal).values()))
        self.assertEqual(operation["file_kind"], "app_bundle")
        history = sorter.operation_history(self.downloads, self.downloads, journal)[0]
        self.assertTrue(history["location_action_available"])

        sorter.independent_history.toggle(sorter, self.downloads, journal,
                                          set(sorter.MANAGED_CATEGORIES), operation["id"], "location")
        returned = self.downloads / bundle.name
        self.assertTrue(returned.is_dir())
        self.assertEqual((returned / "Contents" / "MacOS" / "FixtureExecutable").read_bytes(),
                         b"synthetic executable; never launched")
        sorter.independent_history.toggle(sorter, self.downloads, journal,
                                          set(sorter.MANAGED_CATEGORIES), operation["id"], "location")
        self.assertTrue((self.downloads / "Программы" / bundle.name).is_dir())

    def test_candidates_ignore_ordinary_directories_symlinks_and_incomplete_or_invalid_apps(self):
        sorter = self.sorter_module()
        ordinary = self.downloads / "ordinary.app"
        ordinary.mkdir()
        malformed = self.make_app_bundle("malformed.app", valid=False)
        external = self.make_app_bundle("external.app", external_link=True)
        incomplete = self.downloads / "unfinished.app"
        (incomplete / "Contents" / "MacOS").mkdir(parents=True)
        self.make_app_bundle("valid.app")
        outside = Path(self.temp.name) / "outside.app"
        outside.mkdir()
        (self.downloads / "linked.app").symlink_to(outside, target_is_directory=True)

        eligible = sorter.candidates(self.downloads)
        self.assertEqual([entry.name for entry in eligible], ["valid.app"])
        self.assertFalse(sorter.independent_history.is_valid_app_bundle(malformed))
        self.assertFalse(sorter.independent_history.is_valid_app_bundle(external))
        self.assertNotIn(ordinary, eligible)
        self.assertNotIn(incomplete, eligible)
        self.assertEqual(list(outside.iterdir()), [])

    def test_existing_app_preview_conflict_fails_without_overwriting_either_bundle(self):
        sorter = self.sorter_module()
        source = self.make_app_bundle("Collision.app")
        rows = sorter.existing_preview(self.downloads, self.downloads)
        snapshot = next(item for item in rows if item["name"] == source.name)
        destination = self.downloads / "Программы" / source.name
        existing = self.make_app_bundle(destination.name, root=destination.parent)
        with patch.object(sorter, "INPUT", self.downloads), patch.object(sorter, "OUTPUT", self.downloads):
            with self.assertRaisesRegex(RuntimeError, "Целевое имя занято"):
                sorter.sort_file(source, self.data / "sort_history.jsonl", wait_for_stability=False,
                                 expected_file_id=snapshot["file_id"], confirmed=snapshot)
        self.assertTrue(source.is_dir())
        self.assertTrue(existing.is_dir())
        self.assertTrue((existing / "Contents" / "Resources" / "payload.txt").exists())

    def test_app_bundle_changed_after_snapshot_is_rejected_without_losing_source(self):
        sorter = self.sorter_module()
        source = self.make_app_bundle("Changed.app")
        snapshot = sorter.independent_history.app_bundle_snapshot(source)
        (source / "Contents" / "Resources" / "payload.txt").write_bytes(b"changed after preview")
        target = self.downloads / "Программы" / source.name
        with self.assertRaisesRegex(RuntimeError, "изменился"):
            sorter.move_without_overwrite(source, target, snapshot[1],
                                          expected_file_id=snapshot[0], file_kind="app_bundle")
        self.assertTrue(source.is_dir())
        self.assertFalse(target.exists())
        self.assertEqual((source / "Contents" / "Resources" / "payload.txt").read_bytes(),
                         b"changed after preview")

    def test_concurrent_app_sort_requests_move_exactly_one_bundle(self):
        bundle = self.make_app_bundle("Concurrent.app")
        info = bundle.lstat()
        expected_id = f"{info.st_dev}:{info.st_ino}"
        command = [sys.executable, str(SCRIPT), "--file", bundle.name,
                   "--expected-file-id", expected_id]
        first = subprocess.Popen(command, env=self.environment, stdout=subprocess.PIPE,
                                 stderr=subprocess.PIPE, text=True)
        second = subprocess.Popen(command, env=self.environment, stdout=subprocess.PIPE,
                                  stderr=subprocess.PIPE, text=True)
        first_result = first.communicate(timeout=20)
        second_result = second.communicate(timeout=20)
        self.assertEqual([first.returncode, second.returncode], [0, 0],
                         msg=f"first={first_result}, second={second_result}")
        self.assertEqual(sum("Перемещено:" in result[0] for result in [first_result, second_result]), 1)
        self.assertEqual(sum("Файл уже отсортирован:" in result[0] for result in [first_result, second_result]), 1)
        destination = self.downloads / "Программы" / bundle.name
        self.assertTrue(destination.is_dir())
        self.assertFalse(bundle.exists())
        operations = __import__("rename_journal").read_operations(self.data / "sort_history.jsonl")
        self.assertEqual(len(operations), 1)
        self.assertEqual(next(iter(operations.values()))["event"], "applied")

    def test_filesystem_failures_preserve_source_and_target_bytes(self):
        sorter = self.sorter_module()
        source = self.downloads / "report.pdf"
        target = self.downloads / "Документы/report.pdf"
        source.write_bytes(b"source bytes")
        target.parent.mkdir()
        target.write_bytes(b"pre-existing target bytes")

        with self.assertRaises(FileExistsError):
            sorter.move_without_overwrite(source, target, sorter.sha256(source))

        self.assertEqual(source.read_bytes(), b"source bytes")
        self.assertEqual(target.read_bytes(), b"pre-existing target bytes")

        denied_source = self.downloads / "denied.pdf"
        denied_source.write_bytes(b"permission fixture")
        journal = self.data / "sort_history.jsonl"

        def deny_rename(*args, **kwargs):
            raise PermissionError("injected permission denial")

        with patch.object(sorter, "_rename_exclusive", side_effect=deny_rename):
            result = sorter.apply(self.downloads, self.downloads, journal)

        operations = __import__("rename_journal").read_operations(journal)
        denied = next(item for item in operations.values() if item["old_name"] == "denied.pdf")
        self.assertFalse(result)
        self.assertEqual(denied["event"], "failed")
        self.assertNotIn("applied_timestamp", denied)
        self.assertEqual(denied_source.read_bytes(), b"permission fixture")
        self.assertEqual(target.read_bytes(), b"pre-existing target bytes")

    def test_category_symlink_is_rejected_by_apply_and_file_without_false_applied_rows(self):
        outside = Path(self.temp.name) / "outside"
        outside.mkdir()
        category = self.downloads / "Документы"
        category.symlink_to(outside, target_is_directory=True)
        fixtures = {"batch.pdf": b"apply symlink fixture"}
        before_hashes = {}
        for name, content in fixtures.items():
            source = self.downloads / name
            source.write_bytes(content)
            before_hashes[name] = __import__("hashlib").sha256(content).hexdigest()

        batch = self.run_sorter("--apply")
        self.assertEqual(batch.returncode, 1, batch.stderr)
        single_source = self.downloads / "single.pdf"
        single_content = b"file symlink fixture"
        single_source.write_bytes(single_content)
        before_hashes[single_source.name] = __import__("hashlib").sha256(single_content).hexdigest()
        single = self.run_sorter("--file", "single.pdf")
        self.assertEqual(single.returncode, 1, single.stderr)

        operations = __import__("rename_journal").read_operations(self.data / "sort_history.jsonl")
        self.assertEqual(len(operations), 2)
        self.assertTrue(all(item["event"] == "failed" for item in operations.values()))
        self.assertTrue(all("applied_timestamp" not in item for item in operations.values()))
        for name, expected_hash in before_hashes.items():
            source = self.downloads / name
            self.assertTrue(source.is_file())
            self.assertEqual(__import__("hashlib").sha256(source.read_bytes()).hexdigest(), expected_hash)
            self.assertFalse((outside / name).exists())
        self.assertEqual(list(outside.iterdir()), [])

    def test_category_replacement_during_rename_rolls_back_without_outside_file_or_applied_event(self):
        sorter = self.sorter_module()
        source = self.downloads / "raced.pdf"
        source.write_bytes(b"category replacement race bytes")
        expected_hash = sorter.sha256(source)
        category = self.downloads / "Документы"
        outside = Path(self.temp.name) / "outside"
        outside.mkdir()
        journal = self.data / "sort_history.jsonl"
        real_rename = sorter._rename_exclusive
        swapped = False

        def replace_category_before_target(source_name, target_name, **kwargs):
            nonlocal swapped
            if target_name == "raced.pdf" and not swapped:
                swapped = True
                category.rename(outside / "displaced-category")
                category.symlink_to(outside, target_is_directory=True)
            return real_rename(source_name, target_name, **kwargs)

        with patch.object(sorter, "_rename_exclusive", side_effect=replace_category_before_target):
            self.assertFalse(sorter.apply(self.downloads, self.downloads, journal))

        operation = next(iter(__import__("rename_journal").read_operations(journal).values()))
        self.assertEqual(operation["event"], "failed")
        self.assertNotIn("applied_timestamp", operation)
        self.assertEqual(source.read_bytes(), b"category replacement race bytes")
        self.assertEqual(sorter.sha256(source), expected_hash)
        self.assertFalse((outside / "raced.pdf").exists())
        self.assertFalse((outside / "displaced-category" / "raced.pdf").exists())
        self.assertEqual(list((outside / "displaced-category").iterdir()), [])
        self.assertEqual(list(self.downloads.glob(".*.silowell-*.pending")), [])

    def test_replacement_after_atomic_claim_remains_at_source_and_is_not_deleted(self):
        sorter = self.sorter_module()
        source = self.downloads / "report.pdf"
        target = self.downloads / "Документы/report.pdf"
        source.write_bytes(b"original bytes")
        journal = self.data / "sort_history.jsonl"
        real_rename = sorter._rename_exclusive
        inserted = False

        def replace_after_claim(source_path, target_path, **kwargs):
            nonlocal inserted
            real_rename(source_path, target_path, **kwargs)
            if Path(source_path).name == source.name and not inserted:
                source.write_bytes(b"replacement bytes")
                inserted = True

        with patch.object(sorter, "_rename_exclusive", side_effect=replace_after_claim):
            self.assertTrue(sorter.apply(self.downloads, self.downloads, journal))

        self.assertEqual(source.read_bytes(), b"replacement bytes")
        self.assertEqual(target.read_bytes(), b"original bytes")
        self.assertFalse(list(self.downloads.glob(".*.silowell-*.pending")))
        operations = __import__("rename_journal").read_operations(journal)
        operation = next(iter(operations.values()))
        self.assertEqual(operation["event"], "applied")
        self.assertFalse(sorter.undo(self.downloads, self.downloads, journal, operation["id"]))
        self.assertEqual(source.read_bytes(), b"replacement bytes")
        self.assertEqual(target.read_bytes(), b"original bytes")

    def test_replacement_between_open_and_atomic_claim_fails_closed_with_all_bytes_preserved(self):
        sorter = self.sorter_module()
        source = self.downloads / "report.pdf"
        retained = self.downloads / "retained-original.pdf"
        target = self.downloads / "Документы/report.pdf"
        source.write_bytes(b"original bytes")
        expected = sorter.sha256(source)
        real_rename = sorter._rename_exclusive
        swapped = False

        def replace_before_claim(source_path, target_path, **kwargs):
            nonlocal swapped
            if Path(source_path).name == source.name and not swapped:
                source.rename(retained)
                source.write_bytes(b"replacement bytes")
                swapped = True
            real_rename(source_path, target_path, **kwargs)

        with patch.object(sorter, "_rename_exclusive", side_effect=replace_before_claim):
            with self.assertRaisesRegex(RuntimeError, "заменён при захвате"):
                sorter.move_without_overwrite(source, target, expected)

        staged = list(self.downloads.glob(".*.silowell-*.pending"))
        self.assertEqual(staged, [])
        self.assertEqual(source.read_bytes(), b"replacement bytes")
        self.assertEqual(retained.read_bytes(), b"original bytes")
        self.assertFalse(target.exists())

    def test_replacement_before_atomic_claim_is_detected_and_logged_as_failed(self):
        sorter = self.sorter_module()
        source = self.downloads / "report.pdf"
        source.write_bytes(b"original bytes")
        journal = self.data / "sort_history.jsonl"
        real_rename = sorter._rename_exclusive

        def replace_before_claim(source_path, target_path, **kwargs):
            if Path(source_path).name == source.name:
                source.write_bytes(b"replacement bytes")
            return real_rename(source_path, target_path, **kwargs)

        with patch.object(sorter, "_rename_exclusive", side_effect=replace_before_claim):
            result = sorter.apply(self.downloads, self.downloads, journal)

        operations = __import__("rename_journal").read_operations(journal)
        operation = next(iter(operations.values()))
        self.assertFalse(result)
        self.assertEqual(operation["event"], "failed")
        self.assertNotIn("applied_timestamp", operation)
        self.assertEqual(source.read_bytes(), b"replacement bytes")
        self.assertFalse((self.downloads / "Документы/report.pdf").exists())
        self.assertEqual(len(list(self.downloads.glob(".*.silowell-*.pending"))), 0)

    def test_disappearing_source_is_not_reported_as_applied(self):
        sorter = self.sorter_module()
        source = self.downloads / "report.pdf"
        retained = self.downloads / "retained-after-external-removal.pdf"
        source.write_bytes(b"source removed by injected race")
        journal = self.data / "sort_history.jsonl"
        real_rename = sorter._rename_exclusive

        def remove_source_before_claim(source_path, target_path, **kwargs):
            source.rename(retained)
            return real_rename(source_path, target_path, **kwargs)

        with patch.object(sorter, "_rename_exclusive", side_effect=remove_source_before_claim):
            result = sorter.apply(self.downloads, self.downloads, journal)

        operation = next(iter(__import__("rename_journal").read_operations(journal).values()))
        self.assertFalse(result)
        self.assertEqual(operation["event"], "failed")
        self.assertNotIn("applied_timestamp", operation)
        self.assertEqual(retained.read_bytes(), b"source removed by injected race")
        self.assertFalse((self.downloads / "Документы/report.pdf").exists())

    def test_partial_batch_failure_keeps_success_independently_returnable(self):
        sorter = self.sorter_module()
        first = self.downloads / "first.pdf"
        second = self.downloads / "second.pdf"
        first.write_bytes(b"first batch bytes")
        second.write_bytes(b"second batch bytes")
        journal = self.data / "sort_history.jsonl"
        real_rename = sorter._rename_exclusive

        def fail_second_rename(source_path, target_path, **kwargs):
            if Path(source_path).name == "second.pdf":
                raise PermissionError("injected second-file failure")
            return real_rename(source_path, target_path, **kwargs)

        with patch.object(sorter, "_rename_exclusive", side_effect=fail_second_rename):
            result = sorter.apply(self.downloads, self.downloads, journal)

        operations = __import__("rename_journal").read_operations(journal)
        by_name = {item["old_name"]: item for item in operations.values()}
        moved_first = self.downloads / "Документы/first.pdf"
        self.assertFalse(result)
        self.assertEqual(by_name["first.pdf"]["event"], "applied")
        self.assertEqual(by_name["second.pdf"]["event"], "failed")
        self.assertEqual(moved_first.read_bytes(), b"first batch bytes")
        self.assertEqual(second.read_bytes(), b"second batch bytes")
        sorter.independent_history.toggle(
            sorter, self.downloads, journal, set(sorter.MANAGED_CATEGORIES),
            by_name["first.pdf"]["id"], "location",
        )
        self.assertEqual(first.read_bytes(), b"first batch bytes")
        self.assertEqual(second.read_bytes(), b"second batch bytes")

    def test_applied_history_write_failure_rolls_back_row_and_allows_undo(self):
        sorter = self.sorter_module()
        sys.path.insert(0, str(PROJECT / "Engine"))
        try:
            import rename_journal
        finally:
            sys.path.remove(str(PROJECT / "Engine"))
        source = self.downloads / "report.pdf"
        source.write_bytes(b"history failure fixture")
        journal = self.data / "sort_history.jsonl"
        real_write = os.write
        failed_applied_write = False

        def fail_applied_row(fd, data):
            nonlocal failed_applied_write
            if b'"event":"applied"' in bytes(data) and not failed_applied_write:
                failed_applied_write = True
                real_write(fd, data[:9])
                raise OSError("injected applied-history failure")
            return real_write(fd, data)

        with patch.object(rename_journal.os, "write", side_effect=fail_applied_row):
            result = sorter.apply(self.downloads, self.downloads, journal)

        operations = rename_journal.read_operations(journal)
        operation = next(iter(operations.values()))
        moved = self.downloads / "Документы/report.pdf"
        self.assertFalse(result)
        self.assertTrue(failed_applied_write)
        self.assertEqual(operation["event"], "failed")
        self.assertNotIn("applied_timestamp", operation)
        self.assertEqual(moved.read_bytes(), b"history failure fixture")
        self.assertTrue(sorter.undo(self.downloads, self.downloads, journal, operation["id"]))
        self.assertEqual(source.read_bytes(), b"history failure fixture")
        self.assertFalse(moved.exists())

    def test_partial_history_write_is_rolled_back_without_hiding_prior_rows(self):
        sys.path.insert(0, str(PROJECT / "Engine"))
        try:
            import rename_journal
        finally:
            sys.path.remove(str(PROJECT / "Engine"))
        journal = self.data / "sort_history.jsonl"
        rename_journal.append_event(
            journal, "existing", "planned", old_name="old.pdf", category="Документы",
            new_name="old.pdf", sha256="0" * 64,
        )
        real_write = os.write
        calls = 0

        def partial_then_fail(fd, data):
            nonlocal calls
            calls += 1
            if calls == 1:
                return real_write(fd, data[:7])
            raise OSError("injected journal write failure")

        with patch.object(rename_journal.os, "write", side_effect=partial_then_fail):
            with self.assertRaisesRegex(OSError, "injected journal write failure"):
                rename_journal.append_event(
                    journal, "interrupted", "planned", old_name="new.pdf",
                    category="Документы", new_name="new.pdf", sha256="1" * 64,
                )

        operations = rename_journal.read_operations(journal)
        self.assertEqual(set(operations), {"existing"})
        self.assertTrue(journal.read_bytes().endswith(b"\n"))

    def test_interrupted_batch_keeps_planned_operation_undoable(self):
        sorter = self.sorter_module()
        source = self.downloads / "report.pdf"
        source.write_bytes(b"interrupt fixture")
        journal = self.data / "sort_history.jsonl"
        real_append = sorter.append_event

        def interrupt_after_move(path, operation_id, event, **fields):
            if event == "applied":
                raise KeyboardInterrupt("injected interruption")
            return real_append(path, operation_id, event, **fields)

        with patch.object(sorter, "append_event", side_effect=interrupt_after_move):
            with self.assertRaisesRegex(KeyboardInterrupt, "injected interruption"):
                sorter.apply(self.downloads, self.downloads, journal)

        operations = __import__("rename_journal").read_operations(journal)
        operation = next(iter(operations.values()))
        moved = self.downloads / "Документы/report.pdf"
        self.assertEqual(operation["event"], "planned")
        self.assertEqual(moved.read_bytes(), b"interrupt fixture")
        self.assertTrue(sorter.undo(self.downloads, self.downloads, journal, operation["id"]))
        self.assertEqual(source.read_bytes(), b"interrupt fixture")
        self.assertFalse(moved.exists())

    def test_crash_after_source_claim_is_reported_without_mutation_and_repeat_is_stable(self):
        sorter = self.sorter_module()
        source = self.downloads / "claim-crash.pdf"
        source.write_bytes(b"synthetic crash fixture")
        journal = self.data / "sort_history.jsonl"
        real_rename = sorter._rename_exclusive

        def crash_after_claim(source_path, target_path, **kwargs):
            real_rename(source_path, target_path, **kwargs)
            if Path(source_path).name == source.name:
                raise KeyboardInterrupt("injected process crash after claim")

        with patch.object(sorter, "_rename_exclusive", side_effect=crash_after_claim):
            with self.assertRaisesRegex(KeyboardInterrupt, "after claim"):
                sorter.apply(self.downloads, self.downloads, journal)

        staged = next(self.downloads.glob(".*.silowell-*.pending"))
        original_hash = sorter.sha256(staged)
        first = sorter.inspect_pending_moves(self.downloads, self.downloads, journal)
        second = sorter.inspect_pending_moves(self.downloads, self.downloads, journal)
        self.assertEqual(first, second)
        self.assertEqual(first[0]["decision"], "manual_review")
        self.assertEqual(first[0]["proposals"][0]["possible_source"], str(source))
        self.assertEqual(sorter.sha256(staged), original_hash)
        self.assertTrue(staged.exists())
        self.assertFalse(source.exists())
        operation = next(iter(__import__("rename_journal").read_operations(journal).values()))
        self.assertEqual(operation["event"], "planned")

    def test_crash_before_staging_to_target_is_detected_and_target_is_never_overwritten(self):
        sorter = self.sorter_module()
        source = self.downloads / "target-crash.pdf"
        source.write_bytes(b"second synthetic crash fixture")
        journal = self.data / "sort_history.jsonl"
        crash_script = "\n".join([
            "import os, sys",
            "from pathlib import Path",
            "sys.path.insert(0, sys.argv[1])",
            "import sort",
            "root, journal = Path(sys.argv[2]), Path(sys.argv[3])",
            "real_rename = sort._rename_exclusive",
            "calls = 0",
            "def crash_before_target(source_path, target_path, **kwargs):",
            "    global calls",
            "    calls += 1",
            "    if calls == 2:",
            "        os._exit(77)",
            "    return real_rename(source_path, target_path, **kwargs)",
            "sort._rename_exclusive = crash_before_target",
            "sort.apply(root, root, journal)",
        ])
        crashed = subprocess.run(
            [sys.executable, "-c", crash_script, str(PROJECT / "Engine"), str(self.downloads), str(journal)],
            env=self.environment, capture_output=True, text=True, timeout=15,
        )
        self.assertEqual(crashed.returncode, 77, crashed.stderr)

        staged = next(self.downloads.glob(".*.silowell-*.pending"))
        report = sorter.inspect_pending_moves(self.downloads, self.downloads, journal)
        self.assertEqual(report[0]["decision"], "manual_review")
        self.assertEqual(report[0]["sha256"], sorter.sha256(staged))
        self.assertEqual(staged.read_bytes(), b"second synthetic crash fixture")
        self.assertFalse((self.downloads / "Документы/target-crash.pdf").exists())

    def test_pending_report_marks_occupied_original_and_target_as_conflicts(self):
        sorter = self.sorter_module()
        source = self.downloads / "occupied.pdf"
        source.write_bytes(b"occupied source fixture")
        journal = self.data / "sort_history.jsonl"
        digest = sorter.sha256(source)
        __import__("rename_journal").append_event(
            journal, "occupied-operation", "planned", old_name=source.name,
            category="Документы", new_name="occupied.pdf", sha256=digest,
        )
        staged = self.downloads / f".{source.name}.tactra-{'a' * 32}.pending"
        staged.write_bytes(source.read_bytes())
        target = self.downloads / "Документы/occupied.pdf"
        target.parent.mkdir()
        target.write_bytes(b"pre-existing destination")
        report = sorter.inspect_pending_moves(self.downloads, self.downloads, journal)
        self.assertEqual(len(report[0]["proposals"]), 1)
        self.assertEqual(len(report[0]["proposals"][0]["conflicts"]), 2)
        self.assertEqual(source.read_bytes(), b"occupied source fixture")
        self.assertEqual(staged.read_bytes(), b"occupied source fixture")
        self.assertEqual(target.read_bytes(), b"pre-existing destination")

    def test_pending_report_fails_closed_on_corrupt_journal_and_never_scans_nested_folders(self):
        sorter = self.sorter_module()
        journal = self.data / "sort_history.jsonl"
        journal.parent.mkdir(parents=True)
        journal.write_bytes(b'{"incomplete":')
        staged = self.downloads / f".unknown.pdf.tactra-{'b' * 32}.pending"
        staged.write_bytes(b"unknown synthetic bytes")
        nested = self.downloads / "Документы"
        nested.mkdir()
        (nested / f".hidden.pdf.tactra-{'c' * 32}.pending").write_bytes(b"nested bytes")
        before = {path: path.read_bytes() for path in (staged, nested / f".hidden.pdf.tactra-{'c' * 32}.pending")}
        report = sorter.inspect_pending_moves(self.downloads, self.downloads, journal)
        self.assertEqual([item["staged"] for item in report], [str(staged)])
        self.assertIn("Журнал повреждён", report[0]["reason"])
        self.assertEqual({path: path.read_bytes() for path in before}, before)

    def test_shared_category_source_matches_sorter_and_preserves_classification(self):
        resource = PROJECT / "App/Sources/SiloWellApp/Resources/managed_categories.json"
        names = json.loads(resource.read_text(encoding="utf-8"))
        expected = [
            "Документы", "Изображения", "Видео", "Аудио", "Архивы",
            "Программы", "Торренты", "Код", "Остальное",
        ]
        self.assertEqual(names, expected)

        sys.path.insert(0, str(PROJECT / "Engine"))
        try:
            import sort as sorter
        finally:
            sys.path.remove(str(PROJECT / "Engine"))

        self.assertEqual(set(names), set(sorter.CATEGORIES) | {"Остальное"})
        representative_extensions = {
            "pdf": "Документы", "png": "Изображения", "ts": "Видео",
            "mp3": "Аудио", "zip": "Архивы", "dmg": "Программы",
            "torrent": "Торренты", "py": "Код",
        }
        for extension, category in representative_extensions.items():
            self.assertEqual(sorter.get_category(extension), category)
        self.assertEqual(sorter.get_category("unknown-extension"), "Остальное")

        packaged_resources = (
            Path(self.temp.name)
            / "Contents/Resources/SiloWell_SiloWellApp.bundle/Contents/Resources"
        )
        packaged_resources.mkdir(parents=True)
        packaged_resource = packaged_resources / "managed_categories.json"
        packaged_resource.write_text(json.dumps(names, ensure_ascii=False), encoding="utf-8")
        packaged_script = Path(self.temp.name) / "Contents/Resources/Engine/sort.py"
        self.assertEqual(
            sorter.managed_category_resource_path(packaged_script),
            packaged_resource,
        )

    def test_webarchive_pdf_and_unknown_extensions_keep_expected_categories(self):
        sorter = self.sorter_module()

        self.assertEqual(sorter.get_category("webarchive"), "Документы")
        self.assertEqual(sorter.get_category("pdf"), "Документы")
        self.assertEqual(sorter.get_category("unknown-extension"), "Остальное")

    def test_webarchive_creates_and_reuses_documents_folder_in_sandbox(self):
        first = self.downloads / "first.webarchive"
        first.write_bytes(b"first webarchive fixture")
        documents = self.downloads / "Документы"
        self.assertFalse(documents.exists())

        first_result = self.run_sorter("--file", first.name)

        self.assertEqual(first_result.returncode, 0, first_result.stderr)
        first_destination = documents / first.name
        self.assertTrue(first_destination.is_file())
        self.assertEqual(first_destination.read_bytes(), b"first webarchive fixture")
        self.assertFalse(first.exists())

        second = self.downloads / "second.webarchive"
        second.write_bytes(b"second webarchive fixture")
        second_result = self.run_sorter("--file", second.name)

        self.assertEqual(second_result.returncode, 0, second_result.stderr)
        self.assertTrue(documents.is_dir())
        self.assertTrue(first_destination.is_file())
        self.assertEqual((documents / second.name).read_bytes(), b"second webarchive fixture")
        self.assertFalse(second.exists())

    def test_explicit_test_mode_rejects_external_and_traversal_paths(self):
        sandbox = PROJECT / "Tests/DownloadsSandbox"
        for unsafe_downloads in (
            self.downloads,
            sandbox / "Downloads/../Downloads",
        ):
            with self.subTest(downloads=unsafe_downloads):
                environment = self.environment.copy()
                environment["SMART_DOWNLOADS_TEST_MODE"] = "1"
                environment["SMART_DOWNLOADS_SANDBOX_ROOT"] = str(sandbox)
                environment["SMART_DOWNLOADS_DOWNLOADS"] = str(unsafe_downloads)
                environment["SMART_DOWNLOADS_DATA"] = str(sandbox / "Data")
                environment["TMPDIR"] = str(sandbox / "Temp")
                rejected = subprocess.run(
                    [sys.executable, str(SCRIPT), "--history"],
                    env=environment,
                    capture_output=True,
                    text=True,
                    timeout=15,
                )
                self.assertEqual(rejected.returncode, 1)
                self.assertIn("Небезопасный путь тестового режима SMART_DOWNLOADS_DOWNLOADS", rejected.stderr)

    def test_preview_then_apply_and_undo_stays_in_sandbox(self):
        source = self.downloads / "report.pdf"
        source.write_bytes(b"sandbox fixture")

        preview = self.run_sorter("--preview")
        self.assertEqual(preview.returncode, 0, preview.stderr)
        self.assertTrue(source.exists())
        self.assertFalse((self.downloads / "Документы").exists())

        applied = self.run_sorter("--apply")
        self.assertEqual(applied.returncode, 0, applied.stderr)
        moved = self.downloads / "Документы/report.pdf"
        self.assertTrue(moved.exists())
        self.assertFalse(source.exists())
        self.assertTrue((self.data / "sort_history.jsonl").exists())

        operation_id = next(iter(__import__("rename_journal").read_operations(self.data / "sort_history.jsonl")))
        undone = self.run_sorter("--independent-toggle", operation_id, "location")
        self.assertEqual(undone.returncode, 0, undone.stderr)
        self.assertTrue(source.exists())
        self.assertFalse(moved.exists())
        self.assertEqual(source.read_bytes(), b"sandbox fixture")

    def test_temporary_download_is_never_sorted(self):
        source = self.downloads / "partial.pdf.crdownload"
        source.write_bytes(b"unfinished")

        applied = self.run_sorter("--apply")

        self.assertEqual(applied.returncode, 0, applied.stderr)
        self.assertTrue(source.exists())
        self.assertFalse((self.downloads / "Остальное").exists())

    def test_repeated_apply_does_not_sort_the_same_file_twice(self):
        source = self.downloads / "report.pdf"
        source.write_bytes(b"one completed download")

        first = self.run_sorter("--apply")
        self.assertEqual(first.returncode, 0, first.stderr)
        destination = self.downloads / "Документы/report.pdf"
        self.assertTrue(destination.exists())
        with (self.data / "sort_history.jsonl").open(encoding="utf-8") as history_file:
            first_history = history_file.readlines()

        second = self.run_sorter("--apply")
        self.assertEqual(second.returncode, 0, second.stderr)
        with (self.data / "sort_history.jsonl").open(encoding="utf-8") as history_file:
            second_history = history_file.readlines()

        self.assertEqual(len(second_history), len(first_history))
        self.assertTrue(destination.exists())
        self.assertFalse(source.exists())
        self.assertEqual(destination.read_bytes(), b"one completed download")

    def test_history_identifies_operations_and_targeted_undo_is_safe(self):
        first = self.downloads / "first.pdf"
        second = self.downloads / "second.pdf"
        first.write_bytes(b"first sandbox fixture")
        second.write_bytes(b"second sandbox fixture")

        applied = self.run_sorter("--apply")
        self.assertEqual(applied.returncode, 0, applied.stderr)
        history = self.run_sorter("--history")
        self.assertEqual(history.returncode, 0, history.stderr)
        rows = json.loads(history.stdout)["operations"]
        by_name = {row["old_name"]: row for row in rows}
        first_row = by_name["first.pdf"]
        second_row = by_name["second.pdf"]
        self.assertEqual(first_row["category"], "Документы")
        self.assertTrue(first_row["timestamp"])
        self.assertEqual(first_row["new_name"], "first.pdf")
        self.assertFalse(first_row["undoable"])
        self.assertEqual(first_row["independent_version"], 3)
        self.assertTrue(first_row["location_action_available"])

        undone = self.run_sorter("--independent-toggle", second_row["id"], "location")
        self.assertEqual(undone.returncode, 0, undone.stderr)
        self.assertTrue(second.exists())
        self.assertFalse((self.downloads / "Документы/second.pdf").exists())
        self.assertTrue((self.downloads / "Документы/first.pdf").exists())

        first_moved = self.downloads / "Документы/first.pdf"
        first_moved.write_bytes(b"changed after sorting")
        history = self.run_sorter("--history")
        by_name = {row["old_name"]: row for row in json.loads(history.stdout)["operations"]}
        self.assertFalse(by_name["first.pdf"]["undoable"])
        self.assertFalse(by_name["second.pdf"]["undoable"])

        collision = self.downloads / "first.pdf"
        collision.write_bytes(b"existing destination must stay")
        blocked = self.run_sorter("--independent-toggle", first_row["id"], "location")
        self.assertEqual(blocked.returncode, 1, blocked.stderr)
        self.assertIn("Файл, SHA-256", blocked.stderr)
        self.assertEqual(collision.read_bytes(), b"existing destination must stay")
        self.assertEqual(first_moved.read_bytes(), b"changed after sorting")

    def test_history_read_is_read_only_for_interrupted_independent_operation(self):
        sorter = self.sorter_module()
        source = self.downloads / "interrupted.pdf"
        payload = b"history must not recover this file while browsing"
        source.write_bytes(payload)
        applied = self.run_sorter("--apply")
        self.assertEqual(applied.returncode, 0, applied.stderr)
        journal = self.data / "sort_history.jsonl"
        operation = next(iter(sorter.read_operations(journal).values()))
        current = self.downloads / operation["category"] / operation["new_name"]
        staging = current.with_name(f".tactra-independent-{operation['id'][:8]}-crash.pending")
        sorter.append_event(
            journal,
            operation["id"],
            "independent_planned",
            axis="name",
            independent_from_path=f"{operation['category']}/{operation['new_name']}",
            independent_to_path=f"{operation['category']}/{operation['old_name']}",
            independent_staging_path=f"{operation['category']}/{staging.name}",
            independent_name_is_renamed=False,
            independent_is_categorized=True,
        )
        category_fd = os.open(current.parent, os.O_RDONLY | getattr(os, "O_DIRECTORY", 0))
        try:
            sorter._rename_exclusive(current.name, staging.name, category_fd, category_fd)
        finally:
            os.close(category_fd)
        journal_before = journal.read_bytes()
        staged_before = staging.read_bytes()

        viewed = self.run_sorter("--history")
        self.assertEqual(viewed.returncode, 0, viewed.stderr)
        row = next(item for item in json.loads(viewed.stdout)["operations"] if item["id"] == operation["id"])
        self.assertEqual(row["event"], "independent_planned")
        self.assertFalse(row["undoable"])
        self.assertFalse(row["name_action_available"])
        self.assertFalse(row["location_action_available"])
        self.assertTrue(staging.is_file())
        self.assertFalse(current.exists())
        self.assertEqual(staging.read_bytes(), staged_before)
        self.assertEqual(journal.read_bytes(), journal_before)

        recovered = self.run_sorter("--recover-history")
        self.assertEqual(recovered.returncode, 0, recovered.stderr)
        self.assertTrue(current.is_file())
        self.assertEqual(current.read_bytes(), payload)
        self.assertFalse(staging.exists())
        recovered_row = next(
            item for item in json.loads(recovered.stdout)["operations"] if item["id"] == operation["id"]
        )
        self.assertEqual(recovered_row["event"], "independent_aborted")
        self.assertTrue(journal.read_bytes().startswith(journal_before))
        self.assertGreater(len(journal.read_bytes()), len(journal_before))

    def test_read_only_history_decodes_v2_and_v3_after_history_clear_boundary(self):
        sorter = self.sorter_module()
        journal = self.data / "sort_history.jsonl"
        sorter.append_event(journal, "c" * 32, "history_cleared")
        v2_payload = b"legacy version two history"
        v2_file = self.downloads / "Документы" / "legacy-v2.pdf"
        v2_file.parent.mkdir()
        v2_file.write_bytes(v2_payload)
        v2_stat = v2_file.stat()
        sorter.append_event(
            journal,
            "a" * 32,
            "planned",
            old_name="legacy-v2.pdf",
            new_name="legacy-v2.pdf",
            category="Документы",
            sha256=sorter.sha256(v2_file),
            independent_version=2,
            file_id=f"{v2_stat.st_dev}:{v2_stat.st_ino}",
            original_location="Downloads",
            target_location="Документы",
            name_is_renamed=False,
            is_categorized=True,
        )
        sorter.append_event(journal, "a" * 32, "applied")
        v3_source = self.downloads / "current-v3.pdf"
        v3_source.write_bytes(b"current version three history")
        v3_apply = self.run_sorter("--file", v3_source.name)
        self.assertEqual(v3_apply.returncode, 0, v3_apply.stderr)
        journal_before = journal.read_bytes()
        downloads_before = {
            path.relative_to(self.downloads).as_posix(): path.read_bytes()
            for path in self.downloads.rglob("*")
            if path.is_file() and not path.is_symlink()
        }

        history = self.run_sorter("--history")
        self.assertEqual(history.returncode, 0, history.stderr)
        rows = json.loads(history.stdout)["operations"]
        by_id = {row["id"]: row for row in rows}
        self.assertEqual(by_id["a" * 32]["independent_version"], 2)
        v3 = next(row for row in rows if row["old_name"] == "current-v3.pdf")
        self.assertEqual(v3["independent_version"], 3)
        self.assertEqual(journal.read_bytes(), journal_before)
        downloads_after = {
            path.relative_to(self.downloads).as_posix(): path.read_bytes()
            for path in self.downloads.rglob("*")
            if path.is_file() and not path.is_symlink()
        }
        self.assertEqual(downloads_after, downloads_before)

    def test_clear_history_appends_boundary_hides_old_rows_and_preserves_files(self):
        source = self.downloads / "history-clear.pdf"
        source.write_bytes(b"history clear must not touch this file")
        self.assertEqual(self.run_sorter("--apply").returncode, 0)
        moved = self.downloads / "Документы/history-clear.pdf"
        self.assertTrue(moved.is_file())
        journal = self.data / "sort_history.jsonl"
        journal_before_clear = journal.read_bytes()
        old_rows = json.loads(self.run_sorter("--history").stdout)["operations"]
        old_operation_id = old_rows[0]["id"]

        cleared = self.run_sorter("--clear-history")
        self.assertEqual(cleared.returncode, 0, cleared.stderr)
        journal_after_clear = journal.read_bytes()
        self.assertTrue(journal_after_clear.startswith(journal_before_clear))
        marker = json.loads(journal_after_clear[len(journal_before_clear):].decode("utf-8"))
        self.assertEqual(marker["event"], "history_cleared")

        history = self.run_sorter("--history")
        self.assertEqual(history.returncode, 0, history.stderr)
        self.assertEqual(json.loads(history.stdout)["operations"], [])
        undo_attempt = self.run_sorter("--undo", old_operation_id)
        self.assertEqual(undo_attempt.returncode, 1, undo_attempt.stdout + undo_attempt.stderr)
        independent_undo_attempt = self.run_sorter("--independent-toggle", old_operation_id, "location")
        self.assertEqual(independent_undo_attempt.returncode, 1, independent_undo_attempt.stdout + independent_undo_attempt.stderr)
        # A second clear appends another boundary; it never truncates or rewrites the journal.
        self.assertEqual(self.run_sorter("--clear-history").returncode, 0)
        journal_after_second_clear = journal.read_bytes()
        self.assertTrue(journal_after_second_clear.startswith(journal_after_clear))
        # Marker IDs may collide with an older operation ID; the event kind still forms a hard boundary.
        sorter = self.sorter_module()
        sorter.append_event(journal, old_operation_id, "history_cleared")
        self.assertEqual(json.loads(self.run_sorter("--history").stdout)["operations"], [])
        self.assertFalse(sorter.undo(self.downloads, self.downloads, journal, old_operation_id))
        self.assertTrue(moved.is_file())
        self.assertFalse(source.exists())
        self.assertEqual(moved.read_bytes(), b"history clear must not touch this file")

        source_after_clear = self.downloads / "new-history.pdf"
        source_after_clear.write_bytes(b"operation after history boundary")
        self.assertEqual(self.run_sorter("--apply").returncode, 0)
        rows_after_clear = json.loads(self.run_sorter("--history").stdout)["operations"]
        self.assertEqual([row["old_name"] for row in rows_after_clear], ["new-history.pdf"])


    def test_clear_history_hides_legacy_row_even_when_marker_id_collides(self):
        sorter = self.sorter_module()
        journal = self.data / "sort_history.jsonl"
        category = "Документы"
        moved = self.downloads / category / "legacy.pdf"
        moved.parent.mkdir()
        moved.write_bytes(b"legacy record remains on disk")
        operation_id = "legacy-collision-id"
        digest = sorter.sha256(moved)
        sorter.append_event(
            journal, operation_id, "planned", old_name="legacy.pdf",
            new_name="legacy.pdf", category=category, sha256=digest,
        )
        sorter.append_event(journal, operation_id, "applied")

        rows = sorter.operation_history(self.downloads, self.downloads, journal)
        self.assertEqual([row["id"] for row in rows], [operation_id])
        sorter.append_event(journal, operation_id, "history_cleared")
        self.assertEqual(sorter.operation_history(self.downloads, self.downloads, journal), [])
        self.assertFalse(sorter.undo(self.downloads, self.downloads, journal, operation_id))
        self.assertEqual(moved.read_bytes(), b"legacy record remains on disk")

    def test_preview_includes_safe_metadata_name_and_respects_conflict(self):
        source = self.downloads / "document.pdf"
        source.write_bytes(b"preview fixture")
        sys.path.insert(0, str(PROJECT / "Engine"))
        try:
            import sort as sorter
        finally:
            sys.path.remove(str(PROJECT / "Engine"))

        output = StringIO()
        with patch.object(sorter, "get_proposal", return_value="Annual Report.pdf"):
            with redirect_stdout(output):
                sorter.preview(self.downloads, self.downloads)
        self.assertIn("document.pdf → Документы/Annual Report.pdf", output.getvalue())
        self.assertTrue(source.exists())
        self.assertFalse((self.downloads / "Документы").exists())

        conflict = self.downloads / "Документы"
        conflict.mkdir()
        (conflict / "Annual Report.pdf").write_bytes(b"existing destination")
        output = StringIO()
        with patch.object(sorter, "get_proposal", return_value="Annual Report.pdf"):
            with redirect_stdout(output):
                sorter.preview(self.downloads, self.downloads)
        self.assertIn("document.pdf → Документы/document.pdf", output.getvalue())
        self.assertEqual((conflict / "Annual Report.pdf").read_bytes(), b"existing destination")
        self.assertTrue(source.exists())


if __name__ == "__main__":
    unittest.main()
