import json
import os
import subprocess
import sys
import unittest
from Tests import test_sort_sandbox as fixtures


class ManualWatchIntegrationTests(unittest.TestCase):
    setUp = fixtures.SortSandboxIntegrationTests.setUp
    tearDown = fixtures.SortSandboxIntegrationTests.tearDown
    run_sorter = fixtures.SortSandboxIntegrationTests.run_sorter
    make_app_bundle = fixtures.SortSandboxIntegrationTests.make_app_bundle
    sorter_module = fixtures.SortSandboxIntegrationTests.sorter_module

    def consent(self, name="watch-debug-test"):
        (self.downloads / name).write_bytes(b"synthetic unknown file")
        result = self.run_sorter("--existing-preview")
        self.assertEqual(result.returncode, 0, result.stderr)
        return next(row for row in json.loads(result.stdout)["files"] if row["name"] == name)

    def manual(self, row):
        return self.run_sorter("--existing-file", json.dumps(row))

    def auto(self, row):
        return self.run_sorter("--file", row["name"], "--expected-file-id", row["file_id"])

    def assert_operations(self, count):
        journal = self.data / "sort_history.jsonl"
        records = [json.loads(line) for line in journal.read_text().splitlines()]
        self.assertEqual(sum(row["event"] == "planned" for row in records), count)
        self.assertEqual(sum(row["event"] == "applied" for row in records), count)
        self.assertTrue(all(row.get("independent_version") == 3 for row in records if row["event"] == "planned"))

    def test_manual_first_watcher_acknowledges_without_duplicate(self):
        row = self.consent()
        self.assertEqual(json.loads(self.manual(row).stdout)["outcome"], "moved")
        watched = self.auto(row)
        self.assertEqual(watched.returncode, 0, watched.stderr)
        self.assertIn("Файл уже отсортирован", watched.stdout)
        self.assertEqual(json.loads(self.manual(row).stdout)["outcome"], "already_sorted")
        self.assert_operations(1)

    def test_simultaneous_commands_use_existing_exclusive_operation_lock(self):
        row = self.consent()
        sorter = self.sorter_module()
        # Both real command processes wait at an explicit pipe barrier while
        # the parent holds the same existing operation lock. No scheduling sleep.
        code = ("import sys; sys.path.insert(0, sys.argv.pop(1)); import sort; "
                "print('ready', flush=True); sys.stdin.readline(); "
                "raise SystemExit(sort.main(sys.argv[1:]))")
        children = []
        try:
            with sorter.engine_operation_lock(self.data, exclusive=True):
                for args in [["--existing-file", json.dumps(row)],
                             ["--file", row["name"], "--expected-file-id", row["file_id"]]]:
                    process = subprocess.Popen([sys.executable, "-B", "-c", code, str(fixtures.PROJECT / "Engine"), *args],
                        env=self.environment, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
                    children.append(process)
                    self.assertEqual(process.stdout.readline().strip(), "ready")
                for process in children:
                    process.stdin.write("go\n")
                    process.stdin.flush()
            results = [process.communicate(timeout=15) for process in children]
            for process, (out, err) in zip(children, results):
                self.assertEqual(process.returncode, 0, out + err)
            self.assertIn(json.loads(results[0][0])["outcome"], {"moved", "already_sorted"})
            self.assert_operations(1)
        finally:
            for process in children:
                if process.poll() is None: process.kill()
                process.wait()

    def test_changed_source_requires_refresh(self):
        row = self.consent()
        (self.downloads / row["name"]).write_bytes(b"changed contents")
        result = self.manual(row)
        self.assertEqual(result.returncode, 1)
        self.assertEqual(json.loads(result.stdout)["outcome"], "error")
        self.assertIn("Обновите", json.loads(result.stdout)["message"])
        self.assertEqual((self.downloads / row["name"]).read_bytes(), b"changed contents")

    def test_replaced_source_is_not_sorted_under_old_consent(self):
        row = self.consent()
        path = self.downloads / row["name"]
        path.rename(self.downloads / ".old")
        path.write_bytes(b"synthetic unknown file")
        self.assertEqual(self.manual(row).returncode, 1)
        self.assertTrue(path.exists())

    def test_destination_conflict_preserves_both_objects(self):
        row = self.consent()
        target = self.downloads / row["category"] / row["target_name"]
        target.parent.mkdir()
        target.write_bytes(b"unrelated object")
        result = self.manual(row)
        self.assertEqual(result.returncode, 1)
        self.assertEqual(json.loads(result.stdout)["outcome"], "error")
        self.assertEqual(target.read_bytes(), b"unrelated object")
        self.assertTrue((self.downloads / row["name"]).exists())

    def test_missing_source_without_journal_is_not_success(self):
        row = self.consent()
        (self.downloads / row["name"]).rename(self.downloads / ".elsewhere")
        self.assertEqual(self.manual(row).returncode, 1)

    def test_changed_target_does_not_count_as_already_sorted(self):
        row = self.consent()
        self.assertEqual(self.auto(row).returncode, 0)
        (self.downloads / row["category"] / row["target_name"]).write_bytes(b"tampered")
        self.assertEqual(self.manual(row).returncode, 1)
        self.assert_operations(1)

    def test_target_symlink_cannot_prove_success(self):
        row = self.consent()
        self.assertEqual(self.auto(row).returncode, 0)
        target = self.downloads / row["category"] / row["target_name"]
        saved = target.with_name("saved")
        target.rename(saved)
        target.symlink_to(saved.name)
        self.assertEqual(self.manual(row).returncode, 1)
        self.assertTrue(saved.exists())

    def test_replaced_target_with_identical_bytes_cannot_prove_success(self):
        row = self.consent()
        self.assertEqual(self.auto(row).returncode, 0)
        target = self.downloads / row["category"] / row["target_name"]
        target.rename(target.with_name("original"))
        target.write_bytes(b"synthetic unknown file")
        self.assertEqual(self.manual(row).returncode, 1)

    def test_watcher_first_app_is_verified_as_a_complete_bundle(self):
        bundle = self.make_app_bundle("Pretype.app")
        row = json.loads(self.run_sorter("--existing-preview").stdout)["files"][0]
        self.assertEqual(self.auto(row).returncode, 0)
        result = self.manual(row)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(json.loads(result.stdout)["outcome"], "already_sorted")
        self.assertFalse(bundle.exists())
        self.assert_operations(1)

    def test_corrupt_journal_cannot_prove_success(self):
        row = self.consent()
        self.assertEqual(self.auto(row).returncode, 0)
        with (self.data / "sort_history.jsonl").open("a") as stream: stream.write("invalid json\n")
        self.assertEqual(self.manual(row).returncode, 1)

    def test_wrong_destination_and_file_id_do_not_prove_success(self):
        row = self.consent()
        self.assertEqual(self.auto(row).returncode, 0)
        wrong = dict(row, target_name="other-name")
        self.assertEqual(self.manual(wrong).returncode, 1)
        wrong = dict(row, file_id="1:2")
        self.assertEqual(self.manual(wrong).returncode, 1)

    def test_cleared_history_does_not_prove_prior_sort(self):
        row = self.consent()
        self.assertEqual(self.auto(row).returncode, 0)
        self.assertEqual(self.run_sorter("--clear-history").returncode, 0)
        self.assertEqual(self.manual(row).returncode, 1)

    def test_returned_file_skips_auto_but_new_manual_consent_and_undo_redo_work(self):
        row = self.consent()
        self.assertEqual(self.manual(row).returncode, 0)
        history = json.loads(self.run_sorter("--history").stdout)["operations"]
        operation_id = history[0]["id"]
        for _ in range(3):
            self.assertEqual(self.run_sorter("--independent-toggle", operation_id, "location").returncode, 0)
        skipped = self.auto(row)
        self.assertEqual(skipped.returncode, 1)
        self.assertIn("Повторная сортировка пропущена", skipped.stdout)
        preview = json.loads(self.run_sorter("--existing-preview").stdout)["files"]
        self.assertEqual(json.loads(self.manual(preview[0]).stdout)["outcome"], "moved")
        self.assert_operations(2)

    def test_watcher_first_then_manual_app_and_extensionless_batch(self):
        self.make_app_bundle("SiloWell-Test-Pretype.app")
        (self.downloads / "watch-debug-test").write_bytes(b"synthetic unknown file")
        preview = self.run_sorter("--existing-preview")
        self.assertEqual(preview.returncode, 0, preview.stderr)
        rows = {row["name"]: row for row in json.loads(preview.stdout)["files"]}
        watched = self.run_sorter("--file", "watch-debug-test",
                                  "--expected-file-id", rows["watch-debug-test"]["file_id"])
        self.assertEqual(watched.returncode, 0, watched.stderr)
        app = self.run_sorter("--existing-file", json.dumps(rows["SiloWell-Test-Pretype.app"]))
        self.assertEqual(app.returncode, 0, app.stderr)
        manual = self.run_sorter("--existing-file", json.dumps(rows["watch-debug-test"]))
        self.assertEqual(manual.returncode, 0, "Already committed by watcher: " + manual.stdout + manual.stderr)
        self.assertEqual(json.loads(manual.stdout)["outcome"], "already_sorted")
        self.assert_operations(2)
