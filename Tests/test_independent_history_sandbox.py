"""Production independent history integration tests; fixtures stay in DownloadsSandbox/Temp."""
import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import threading
import unittest
from unittest.mock import patch

PROJECT = Path(__file__).resolve().parents[1]
ENGINE = PROJECT / "Engine"
FIXTURES = PROJECT / "Tests/DownloadsSandbox/Temp"
sys.path.insert(0, str(ENGINE))
import sort as sorter
import independent_history as independent
from rename_journal import append_event, read_operations
sys.path.remove(str(ENGINE))


class IndependentHistoryIntegrationTests(unittest.TestCase):
    def setUp(self):
        FIXTURES.mkdir(parents=True, exist_ok=True)
        self.temp = tempfile.TemporaryDirectory(prefix="independent-history-", dir=FIXTURES)
        self.root = Path(self.temp.name) / "Downloads"
        self.data = Path(self.temp.name) / "Data"
        self.root.mkdir()
        self.data.mkdir()
        self.journal = self.data / "sort_history.jsonl"
        self.categories = set(sorter.MANAGED_CATEGORIES)
        self.old_input, self.old_output = sorter.INPUT, sorter.OUTPUT
        sorter.INPUT = self.root
        sorter.OUTPUT = self.root
        self._patcher = patch.object(sorter, "get_proposal", return_value="Сводка.pdf")
        self._patcher.start()

    def tearDown(self):
        self._patcher.stop()
        sorter.INPUT, sorter.OUTPUT = self.old_input, self.old_output
        self.temp.cleanup()

    def make_operation(self, name="IMG_8392.pdf", payload=b"controlled fixture"):
        source = self.root / name
        source.write_bytes(payload)
        target = sorter.sort_file(source, self.journal, wait_for_stability=False)
        self.assertIsNotNone(target)
        row = read_operations(self.journal)[next(iter(read_operations(self.journal)))]
        return row, target, payload

    def run_sorter(self, *arguments):
        environment = os.environ.copy()
        environment["SMART_DOWNLOADS_DOWNLOADS"] = str(self.root)
        environment["SMART_DOWNLOADS_DATA"] = str(self.data)
        environment["PYTHONDONTWRITEBYTECODE"] = "1"
        return subprocess.run(
            [sys.executable, "-B", str(ENGINE / "sort.py"), *arguments],
            env=environment, capture_output=True, text=True, timeout=15,
        )

    def toggle(self, row, axis):
        return independent.toggle(sorter, self.root, self.journal, self.categories, row["id"], axis)

    def current_row(self, operation_id):
        return next(row for row in independent.history(sorter, self.root, self.journal, self.categories)
                    if row["id"] == operation_id)

    def simulate_reboot_device_change(self, row, current_path):
        current_stat = current_path.stat()
        replacement_device = current_stat.st_dev + 1
        if replacement_device == int(row["file_id"].split(":", 1)[0]):
            replacement_device += 1
        append_event(
            self.journal, row["id"], "applied",
            file_id=f"{replacement_device}:{current_stat.st_ino}",
        )
        return read_operations(self.journal)[row["id"]]

    def test_persistent_identity_keeps_rename_move_undo_redo_available_after_device_change(self):
        row, categorized, payload = self.make_operation()
        if not row.get("persistent_file_id"):
            self.skipTest("Sandbox volume does not expose persistent object IDs")

        row = self.simulate_reboot_device_change(row, categorized)
        self.assertNotEqual(row["file_id"].split(":", 1)[0], str(categorized.stat().st_dev))
        self.assertTrue(independent._matches(categorized, row))
        self.assertTrue(self.current_row(row["id"])["name_action_available"])
        self.assertTrue(self.toggle(row, "name"))
        renamed_back = self.root / "Документы/IMG_8392.pdf"
        self.assertEqual(renamed_back.read_bytes(), payload)
        self.assertTrue(self.toggle(row, "name"))
        self.assertTrue((self.root / "Документы/Сводка.pdf").exists())

        # Each journal reload models a fresh process after another boot.
        row = read_operations(self.journal)[row["id"]]
        row = self.simulate_reboot_device_change(row, self.root / "Документы/Сводка.pdf")
        self.assertTrue(self.current_row(row["id"])["location_action_available"])
        self.assertTrue(self.toggle(row, "location"))
        in_downloads = self.root / "Сводка.pdf"
        self.assertEqual(in_downloads.read_bytes(), payload)
        row = read_operations(self.journal)[row["id"]]
        row = self.simulate_reboot_device_change(row, in_downloads)
        self.assertTrue(self.toggle(row, "location"))
        self.assertEqual((self.root / "Документы/Сводка.pdf").read_bytes(), payload)
        self.assertEqual(read_operations(self.journal)[row["id"]]["event"], "independent_committed")

    def test_legacy_identity_mismatch_stays_blocked_even_when_inode_and_hash_match(self):
        row, categorized, _payload = self.make_operation()
        row = self.simulate_reboot_device_change(row, categorized)
        append_event(self.journal, row["id"], "applied", persistent_file_id=None)
        legacy_row = read_operations(self.journal)[row["id"]]

        self.assertFalse(independent._matches(categorized, legacy_row))
        with self.assertRaisesRegex(RuntimeError, "идентификатор"):
            self.toggle(legacy_row, "name")
        self.assertTrue(categorized.exists())

    def test_persistent_identity_change_between_check_and_rename_is_blocked(self):
        row, categorized, payload = self.make_operation()
        if not row.get("persistent_file_id"):
            self.skipTest("Sandbox volume does not expose persistent object IDs")
        stable_id = row["persistent_file_id"]
        changed_id = "f" * 32 + ":1:1"
        identities = iter([stable_id, stable_id, changed_id, stable_id])

        with patch.object(independent, "_persistent_file_id", side_effect=lambda *_: next(identities)):
            with self.assertRaisesRegex(RuntimeError, "Постоянный идентификатор"):
                self.toggle(row, "name")

        self.assertEqual(categorized.read_bytes(), payload)
        recovered = read_operations(self.journal)[row["id"]]
        self.assertEqual(recovered["event"], "independent_aborted")
        self.assertFalse((categorized.parent / "IMG_8392.pdf").exists())

    def test_unsupported_persistent_ids_fall_back_to_strict_runtime_identity(self):
        source = self.root / "unsupported-id.pdf"
        source.write_bytes(b"unsupported filesystem fixture")
        source_stat = source.stat()
        runtime_id = f"{source_stat.st_dev}:{source_stat.st_ino}"
        digest = hashlib.sha256(source.read_bytes()).hexdigest()
        operation = {"file_id": runtime_id, "sha256": digest, "persistent_file_id": None}

        with patch.object(independent, "_get_fd_attributes", return_value=None):
            self.assertTrue(independent._matches(source, operation))
            changed_device = dict(operation, file_id=f"{source_stat.st_dev + 1}:{source_stat.st_ino}")
            self.assertFalse(independent._matches(source, changed_device))
            changed_digest = dict(operation, sha256="0" * 64)
            self.assertFalse(independent._matches(source, changed_digest))

    def test_four_axis_states_repeated_toggles_and_restart_history(self):
        row, categorized, payload = self.make_operation()
        self.assertEqual(row["file_id"], f"{categorized.stat().st_dev}:{categorized.stat().st_ino}")
        self.assertEqual(row["sha256"], hashlib.sha256(payload).hexdigest())
        self.assertEqual((row["old_name"], row["new_name"], row["original_location"], row["target_location"]),
                         ("IMG_8392.pdf", "Сводка.pdf", "Downloads", "Документы"))

        self.toggle(row, "name")
        renamed_back = self.root / "Документы/IMG_8392.pdf"
        self.assertTrue(renamed_back.exists())
        self.toggle(row, "location")
        downloads_original = self.root / "IMG_8392.pdf"
        self.assertTrue(downloads_original.exists())
        self.assertEqual(downloads_original.read_bytes(), payload)
        self.assertTrue(independent.should_suppress_sort(downloads_original, self.journal, self.categories))
        # A fresh history read reconstructs state only from the append-only log.
        self.assertFalse(self.current_row(row["id"])["name_is_renamed"])
        self.assertFalse(self.current_row(row["id"])["is_categorized"])
        journal_size = self.journal.stat().st_size
        self.assertIs(sorter.sort_file(downloads_original, self.journal, wait_for_stability=False),
                       sorter.SortOutcome.SKIPPED_MANUALLY_RETURNED)
        cli_skip = self.run_sorter("--file", downloads_original.name)
        self.assertNotEqual(cli_skip.returncode, 0, "The CLI must keep refusing the automatic retry.")
        self.assertIn("Повторная сортировка пропущена", cli_skip.stdout)
        self.assertTrue(downloads_original.is_file())
        self.assertEqual(self.journal.stat().st_size, journal_size)
        self.assertTrue(sorter.apply(self.root, self.root, self.journal))
        self.assertEqual(downloads_original.read_bytes(), payload)
        self.assertEqual(self.journal.stat().st_size, journal_size)

        self.toggle(row, "name")
        self.toggle(row, "location")
        state = self.current_row(row["id"])
        self.assertTrue(state["name_is_renamed"])
        self.assertTrue(state["is_categorized"])
        final = self.root / "Документы/Сводка.pdf"
        self.assertEqual(hashlib.sha256(final.read_bytes()).hexdigest(), row["sha256"])
        events = [json.loads(line) for line in self.journal.read_text(encoding="utf-8").splitlines()]
        self.assertEqual(sum(event["event"] == "independent_committed" for event in events), 4)

    def test_unknown_file_can_return_from_downloads_to_confirmed_other_category(self):
        source = self.root / "watch"
        source.write_bytes(b"unknown extension synthetic fixture")
        with patch.object(sorter, "get_proposal", return_value=None):
            categorized = sorter.sort_file(source, self.journal, wait_for_stability=False)
        self.assertEqual(categorized, self.root / "Остальное" / "watch")
        row = next(iter(read_operations(self.journal).values()))
        self.assertEqual(row["original_location"], "Downloads")
        self.assertEqual(row["target_location"], "Остальное")
        visible = self.current_row(row["id"])
        self.assertTrue(visible["location_action_available"])
        self.assertEqual(visible["classification_reason_key"], "history.unknownTypeReason")

        self.toggle(row, "location")
        returned = self.current_row(row["id"])
        self.assertEqual((returned["current_location"], returned["current_name"]), ("Downloads", "watch"))
        self.assertTrue(returned["location_action_available"])
        self.assertEqual(returned["location_reason"], "")
        self.toggle(row, "location")
        categorized_again = self.current_row(row["id"])
        self.assertEqual((categorized_again["current_location"], categorized_again["current_name"]),
                         ("Остальное", "watch"))
        self.assertTrue((self.root / "Остальное" / "watch").is_file())

        recognized = self.root / "known.pdf"
        recognized.write_bytes(b"known type")
        with patch.object(sorter, "get_proposal", return_value=None):
            sorter.sort_file(recognized, self.journal, wait_for_stability=False)
        known = next(item for item in read_operations(self.journal).values() if item["old_name"] == "known.pdf")
        self.assertIsNone(self.current_row(known["id"])["classification_reason_key"])

        sorter.clear_history(self.journal)
        self.assertEqual(independent.history(sorter, self.root, self.journal, self.categories), [])
        with self.assertRaisesRegex(RuntimeError, "нет достаточных данных"):
            self.toggle(row, "location")

    def test_legacy_rows_keep_old_undo_and_have_no_independent_actions(self):
        row, target, _ = self.make_operation()
        # Build an old-format record with no identity/version fields in a separate append-only journal.
        legacy = self.data / "legacy.jsonl"
        legacy_target = self.root / "Документы/new.pdf"
        legacy_target.parent.mkdir(exist_ok=True)
        legacy_target.write_bytes(b"legacy")
        legacy_id = "aabbccddeeff00112233445566778899"
        legacy.write_text(json.dumps({
            "id": legacy_id, "timestamp": "2026-01-01T00:00:00Z", "event": "planned",
            "old_name": "old.pdf", "new_name": "new.pdf", "category": "Документы",
            "sha256": hashlib.sha256(b"legacy").hexdigest(),
        }) + "\n" + json.dumps({"id": legacy_id, "timestamp": "2026-01-01T00:00:01Z", "event": "applied"}) + "\n")
        result = sorter.operation_history(self.root, self.root, legacy)
        legacy_row = next(item for item in result if item["id"] == legacy_id)
        self.assertTrue(legacy_row["undoable"])
        self.assertNotIn("independent_version", legacy_row)
        with self.assertRaisesRegex(RuntimeError, "достаточных данных"):
            independent.toggle(sorter, self.root, legacy, self.categories, legacy_id, "name")
        self.assertTrue(target.exists())

    def test_extension_policy_blocks_new_manual_name_action_inside_documents_but_keeps_recorded_toggle(self):
        from rename_journal import append_event

        blocked = self.root / "Документы" / "deploy_8392.sh"
        blocked.parent.mkdir()
        blocked.write_bytes(b"script fixture")
        blocked_stat = blocked.stat()
        blocked_digest = hashlib.sha256(blocked.read_bytes()).hexdigest()
        blocked_id = "d" * 32
        append_event(
            self.journal, blocked_id, "planned", old_name=blocked.name, new_name=blocked.name,
            category="Документы", sha256=blocked_digest, independent_version=2,
            file_id=f"{blocked_stat.st_dev}:{blocked_stat.st_ino}",
            original_location="Downloads", target_location="Документы",
            name_is_renamed=False, is_categorized=True,
        )
        append_event(self.journal, blocked_id, "applied")
        blocked_row = self.current_row(blocked_id)
        self.assertFalse(blocked_row["name_action_available"])
        self.assertEqual(blocked_row["name_reason"], "Переименование недоступно для этого типа")
        with self.assertRaisesRegex(RuntimeError, "недоступно для этого типа"):
            independent.rename_manual(
                sorter, self.root, self.journal, self.categories,
                blocked_id, "new-deployment.sh",
            )
        self.assertTrue(blocked.exists())

        historical = self.root / "Программы" / "Install Tool.dmg"
        historical.parent.mkdir()
        historical.write_bytes(b"historical app fixture")
        historical_stat = historical.stat()
        historical_digest = hashlib.sha256(historical.read_bytes()).hexdigest()
        historical_id = "e" * 32
        append_event(
            self.journal, historical_id, "planned", old_name="install_8392.dmg",
            new_name=historical.name, category="Программы", sha256=historical_digest,
            independent_version=2, file_id=f"{historical_stat.st_dev}:{historical_stat.st_ino}",
            original_location="Downloads", target_location="Программы",
            name_is_renamed=True, is_categorized=True,
        )
        append_event(self.journal, historical_id, "applied")
        historical_row = self.current_row(historical_id)
        self.assertTrue(historical_row["name_action_available"])
        self.toggle({"id": historical_id}, "name")
        restored = self.root / "Программы" / "install_8392.dmg"
        self.assertTrue(restored.exists())
        self.toggle({"id": historical_id}, "name")
        self.assertTrue(historical.exists())

    def test_collision_content_change_inode_replacement_and_symlink_are_blocked(self):
        row, target, payload = self.make_operation()
        occupied = self.root / "Сводка.pdf"
        occupied.write_bytes(b"existing user data")
        with self.assertRaises(FileExistsError):
            self.toggle(row, "location")
        self.assertEqual(occupied.read_bytes(), b"existing user data")
        occupied.unlink()

        target.write_bytes(b"changed bytes")
        with self.assertRaisesRegex(RuntimeError, "SHA-256"):
            self.toggle(row, "name")
        target.write_bytes(payload)
        target.unlink()
        target.write_bytes(payload)
        with self.assertRaisesRegex(RuntimeError, "SHA-256 или файловый идентификатор изменились"):
            self.toggle(row, "name")
        target.unlink()
        link = self.root / "Документы/Сводка.pdf"
        link.symlink_to(self.root / "outside")
        with self.assertRaisesRegex(RuntimeError, "изменились"):
            self.toggle(row, "name")
        self.assertTrue(link.is_symlink())

    def test_concurrent_toggles_serialize_without_losing_file(self):
        row, target, payload = self.make_operation()
        failures = []
        barrier = threading.Barrier(3)

        def run_toggle():
            barrier.wait()
            try:
                self.toggle(row, "name")
            except Exception as error:  # surfaced in the assertion below
                failures.append(error)

        threads = [threading.Thread(target=run_toggle) for _ in range(2)]
        for thread in threads:
            thread.start()
        barrier.wait()
        for thread in threads:
            thread.join(timeout=10)
        self.assertFalse(any(thread.is_alive() for thread in threads))
        self.assertFalse(failures, failures)
        self.assertEqual(self.current_row(row["id"])["name_is_renamed"], True)
        self.assertEqual(target.read_bytes(), payload)

    def test_journal_failure_leaves_recoverable_pending_and_corruption_fails_closed(self):
        row, target, payload = self.make_operation()
        original_append = independent.append_event
        failed_once = {"value": False}

        def fail_commit(journal, operation_id, event, **fields):
            if event == "independent_committed" and not failed_once["value"]:
                failed_once["value"] = True
                raise OSError("injected journal failure")
            return original_append(journal, operation_id, event, **fields)

        with patch.object(independent, "append_event", side_effect=fail_commit):
            with self.assertRaisesRegex(OSError, "injected journal failure"):
                self.toggle(row, "name")
        recovered = self.current_row(row["id"])
        self.assertFalse(recovered["name_is_renamed"])
        self.assertEqual((self.root / "Документы/IMG_8392.pdf").read_bytes(), payload)

        self.toggle(row, "location")
        returned = self.root / "IMG_8392.pdf"
        self.assertTrue(independent.should_suppress_sort(returned, self.journal, self.categories))
        self.journal.write_text("{torn journal\n", encoding="utf-8")
        with self.assertRaisesRegex(RuntimeError, "Повреждён журнал"):
            independent.should_suppress_sort(returned, self.journal, self.categories)

    def test_interrupted_staging_is_restored_without_overwriting_and_category_symlink_is_rejected(self):
        row, target, payload = self.make_operation()
        staging = f".tactra-independent-{row['id'][:8]}-crash.pending"
        pending_fields = {
            "axis": "name", "independent_from_path": "Документы/Сводка.pdf",
            "independent_to_path": "Документы/IMG_8392.pdf",
            "independent_staging_path": f"Документы/{staging}",
            "independent_name_is_renamed": False, "independent_is_categorized": True,
        }
        from rename_journal import append_event
        append_event(self.journal, row["id"], "independent_planned", **pending_fields)
        category_fd = os.open(target.parent, os.O_RDONLY | getattr(os, "O_DIRECTORY", 0))
        try:
            sorter._rename_exclusive(target.name, staging, category_fd, category_fd)
        finally:
            os.close(category_fd)

        rows = independent.history(sorter, self.root, self.journal, self.categories, recover_pending=True)
        self.assertEqual(rows[0]["event"], "independent_aborted")
        self.assertEqual((target.parent / "Сводка.pdf").read_bytes(), payload)
        self.assertFalse((target.parent / staging).exists())

        outside = Path(self.temp.name) / "outside"
        outside.mkdir()
        (outside / "do-not-touch.pdf").write_bytes(b"outside guard")
        category = self.root / "Документы"
        moved_category = self.root / "Документы-held"
        category.rename(moved_category)
        category.symlink_to(outside, target_is_directory=True)
        with self.assertRaisesRegex(RuntimeError, "является ссылкой"):
            self.toggle(row, "name")
        self.assertEqual((outside / "do-not-touch.pdf").read_bytes(), b"outside guard")
        self.assertEqual((moved_category / "Сводка.pdf").read_bytes(), payload)


if __name__ == "__main__":
    unittest.main()
