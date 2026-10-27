import json
import hashlib
import os
import plistlib
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch


PROJECT = Path(__file__).resolve().parents[1]
RENAME_SCRIPT = PROJECT / "Engine/safe_rename.py"
SORT_SCRIPT = PROJECT / "Engine/sort.py"


class SafeRenameSandboxTests(unittest.TestCase):
    def setUp(self):
        fixture_parent = PROJECT / "Tests/DownloadsSandbox/Temp"
        fixture_parent.mkdir(parents=True, exist_ok=True)
        self.temp = tempfile.TemporaryDirectory(
            prefix="tactra-rename-",
            dir=fixture_parent,
        )
        self.root = Path(self.temp.name)
        self.downloads = self.root / "Downloads"
        self.data = self.root / "Data"
        self.bin = self.root / "bin"
        self.downloads.mkdir()
        self.bin.mkdir()
        self.exiftool = self.bin / "exiftool"
        self.exiftool.write_text(
            "#!/usr/bin/env python3\n"
            "import os\n"
            "print(os.environ.get('FAKE_EXIFTOOL_JSON', '[]'))\n",
            encoding="utf-8",
        )
        self.exiftool.chmod(0o755)
        self.environment = os.environ.copy()
        self.environment["SMART_DOWNLOADS_DOWNLOADS"] = str(self.downloads)
        self.environment["SMART_DOWNLOADS_DATA"] = str(self.data)
        self.environment["PATH"] = str(self.bin) + os.pathsep + self.environment.get("PATH", "")

    def tearDown(self):
        self.temp.cleanup()

    def run_script(self, script, *arguments, metadata=None):
        environment = self.environment.copy()
        if metadata is not None:
            environment["FAKE_EXIFTOOL_JSON"] = metadata
        return subprocess.run(
            [sys.executable, str(script), *arguments],
            env=environment,
            capture_output=True,
            text=True,
            timeout=15,
        )

    def rename_module(self):
        environment = self.environment.copy()
        environment["FAKE_EXIFTOOL_JSON"] = json.dumps([{"Title": "Annual Report"}])
        with patch.dict(os.environ, environment):
            engine = str(PROJECT / "Engine")
            sys.path.insert(0, engine)
            try:
                for name in ("safe_rename", "name_generator", "metadata_reader"):
                    sys.modules.pop(name, None)
                import importlib
                return importlib.import_module("safe_rename")
            finally:
                sys.path.remove(engine)

    def apply_with_fixture_metadata(self, module, source, journal):
        environment = self.environment.copy()
        environment["FAKE_EXIFTOOL_JSON"] = json.dumps([{"Title": "Annual Report"}])
        with patch.dict(os.environ, environment):
            return module.apply_file(source, journal)

    def set_origin_urls(self, file, urls):
        payload = plistlib.dumps(urls, fmt=plistlib.FMT_BINARY)
        subprocess.run(
            ["xattr", "-wx", "com.apple.metadata:kMDItemWhereFroms", payload.hex(), str(file)],
            check=True,
            capture_output=True,
        )

    def test_rename_policy_is_extension_based_and_matches_four_allowed_categories(self):
        module = self.rename_module()
        from rename_policy import is_rename_allowed

        engine_path = str(PROJECT / "Engine")
        sys.path.insert(0, engine_path)
        try:
            import sort as sorter
        finally:
            sys.path.remove(engine_path)

        allowed = {
            ".pdf", ".txt", ".docx", ".jpg", ".png", ".webp", ".avif",
            ".mp4", ".mov", ".mp3", ".m4a", ".flac",
        }
        denied = {".dmg", ".pkg", ".app", ".zip", ".7z", ".rar", ".torrent", ".sh", ".py", ".js", ".swift", ".ts", ".unknown"}
        for extension in allowed:
            with self.subTest(extension=extension):
                self.assertTrue(is_rename_allowed(extension))
                self.assertIn(extension, module.ALLOWED_EXTENSIONS)
        for extension in denied:
            with self.subTest(extension=extension):
                self.assertFalse(is_rename_allowed(extension))
                self.assertNotIn(extension, module.ALLOWED_EXTENSIONS)
        allowed_categories = {"Документы", "Изображения", "Видео", "Аудио"}
        for category in allowed_categories:
            for extension in sorter.CATEGORIES[category]:
                expected = not (category == "Видео" and extension == "ts")
                with self.subTest(category=category, extension=extension):
                    self.assertEqual(is_rename_allowed("." + extension), expected)
        for category in {"Архивы", "Программы", "Торренты", "Код"}:
            for extension in sorter.CATEGORIES[category]:
                with self.subTest(category=category, extension=extension):
                    self.assertFalse(is_rename_allowed("." + extension))

    def test_automatic_metadata_rename_allowlist_covers_documents_images_video_and_audio(self):
        module = self.rename_module()
        cases = (
            ("document_1.pdf", {"Title": "Annual Report"}, "Annual Report.pdf"),
            ("IMG_8392.jpg", {"DateTimeOriginal": "2024:03:02 11:07:09"}, "2024-03-02_11-07.jpg"),
            ("video_8392.mp4", {"Title": "Solar Eclipse"}, "Solar Eclipse.mp4"),
            ("track_8392.mp3", {"Title": "Moonlight", "Artist": "Ada"}, "Ada - Moonlight.mp3"),
            ("document_8392.txt", {"Title": "Plain Text Notes"}, "Plain Text Notes.txt"),
        )
        for index, (filename, metadata, expected) in enumerate(cases):
            with self.subTest(filename=filename):
                source = self.downloads / filename
                source.write_bytes(f"fixture-{index}".encode())
                environment = self.environment | {"FAKE_EXIFTOOL_JSON": json.dumps([metadata])}
                with patch.dict(os.environ, environment):
                    self.assertEqual(module.get_proposal(source), expected)

    def test_url_origin_is_fallback_after_embedded_metadata_and_meaningful_names_are_preserved(self):
        module = self.rename_module()
        technical = self.downloads / "download_8392.pdf"
        technical.write_bytes(b"synthetic report")
        self.set_origin_urls(technical, [
            "https://example.com/reports/annual-report-2026.pdf?token=private-secret",
            "https://example.com/reports/",
        ])

        with patch.dict(os.environ, self.environment | {"FAKE_EXIFTOOL_JSON": json.dumps([{"Title": "Embedded Report"}])}):
            self.assertEqual(module.get_proposal(technical), "Embedded Report.pdf")
        with patch.dict(os.environ, self.environment | {"FAKE_EXIFTOOL_JSON": "[]"}):
            self.assertEqual(module.get_proposal(technical), "annual-report-2026.pdf")

        meaningful = self.downloads / "final-quarterly-report.pdf"
        meaningful.write_bytes(b"already named")
        self.set_origin_urls(meaningful, ["https://example.com/other-report.pdf"])
        with patch.object(module, "read_metadata", side_effect=AssertionError("meaningful source name must short-circuit")):
            self.assertIsNone(module.get_proposal(meaningful))

    def test_url_origin_rejects_ambiguous_missing_malformed_and_unsafe_candidates(self):
        module = self.rename_module()
        cases = (
            ("ambiguous", ["https://a.example/one.pdf", "https://b.example/two.pdf"]),
            ("domain-only", ["https://example.com/?token=private-secret"]),
            ("encoded-slash", ["https://example.com/files/%2Fescape.pdf"]),
            ("encoded-backslash", ["https://example.com/files/%5Cescape.pdf"]),
            ("traversal", ["https://example.com/files/../annual.pdf"]),
            ("encoded-traversal", ["https://example.com/files/%2e%2e/annual.pdf"]),
            ("invalid-utf8", ["https://example.com/files/%FF.pdf"]),
            ("invalid-escape", ["https://example.com/files/%ZZ.pdf"]),
            ("wrong-extension", ["https://example.com/annual.docx"]),
            ("hidden-basename", ["https://example.com/.private.pdf"]),
        )
        for label, urls in cases:
            with self.subTest(label=label):
                source = self.downloads / f"download_{label.replace('-', '_')}.pdf"
                source.write_bytes(b"fixture")
                self.set_origin_urls(source, urls)
                with patch.dict(os.environ, self.environment | {"FAKE_EXIFTOOL_JSON": "[]"}):
                    self.assertIsNone(module.get_proposal(source))

        source_without_origin = self.downloads / "download_399.pdf"
        source_without_origin.write_bytes(b"fixture")
        with patch.dict(os.environ, self.environment | {"FAKE_EXIFTOOL_JSON": "[]"}):
            self.assertIsNone(module.get_proposal(source_without_origin))

    def test_url_origin_uses_nfc_and_ignores_query_and_fragment(self):
        module = self.rename_module()
        source = self.downloads / "download_123.pdf"
        source.write_bytes(b"unicode fixture")
        self.set_origin_urls(source, ["https://example.com/reports/Cafe%CC%81-report.pdf?token=secret#fragment"])
        with patch.dict(os.environ, self.environment | {"FAKE_EXIFTOOL_JSON": "[]"}):
            self.assertEqual(module.get_proposal(source), "Café-report.pdf")

    def test_forbidden_types_are_still_sorted_with_their_original_names(self):
        source = self.downloads / "installer_8392.dmg"
        payload = b"synthetic application package"
        source.write_bytes(payload)
        result = self.run_script(SORT_SCRIPT, "--file", source.name, metadata=json.dumps([{"Title": "Do Not Use This"}]))
        target = self.downloads / "Программы/installer_8392.dmg"
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertTrue(target.exists())
        self.assertEqual(target.read_bytes(), payload)
        operations = [json.loads(line) for line in (self.data / "sort_history.jsonl").read_text(encoding="utf-8").splitlines()]
        self.assertEqual(operations[0]["old_name"], operations[0]["new_name"])
        self.assertEqual(operations[0]["category"], "Программы")

    def test_url_target_collision_keeps_both_files_and_preserves_original_upload_name(self):
        source = self.downloads / "download_765.pdf"
        source_bytes = b"download bytes"
        target = self.downloads / "Документы/annual-report.pdf"
        target_bytes = b"pre-existing target"
        target.parent.mkdir()
        source.write_bytes(source_bytes)
        target.write_bytes(target_bytes)
        self.set_origin_urls(source, ["https://example.com/annual-report.pdf?token=not-logged"])

        result = self.run_script(SORT_SCRIPT, "--file", source.name, metadata="[]")
        fallback = self.downloads / "Документы/download_765.pdf"
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertTrue(fallback.exists())
        self.assertEqual(fallback.read_bytes(), source_bytes)
        self.assertEqual(target.read_bytes(), target_bytes)
        self.assertEqual(hashlib.sha256(fallback.read_bytes()).hexdigest(), hashlib.sha256(source_bytes).hexdigest())

    def test_parallel_downloads_with_same_url_basename_never_overwrite(self):
        sources = [self.downloads / "download_111.pdf", self.downloads / "download_222.pdf"]
        payloads = [b"first concurrent file", b"second concurrent file"]
        for source, payload in zip(sources, payloads):
            source.write_bytes(payload)
            self.set_origin_urls(source, ["https://example.com/reports/shared-report.pdf?token=private"])

        processes = [
            subprocess.Popen(
                [sys.executable, str(SORT_SCRIPT), "--file", source.name],
                env=self.environment | {"FAKE_EXIFTOOL_JSON": "[]"},
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                text=True,
            )
            for source in sources
        ]
        results = [process.communicate(timeout=15) + (process.returncode,) for process in processes]
        self.assertIn([result[2] for result in results], ([0, 0], [0, 1], [1, 0]))
        category_files = list((self.downloads / "Документы").glob("shared-report*.pdf"))
        remaining = [source for source in sources if source.exists()]
        self.assertGreaterEqual(len(category_files), 1)
        self.assertEqual(len(category_files) + len(remaining), 2)
        final_hashes = {
            hashlib.sha256(file.read_bytes()).hexdigest()
            for file in category_files + remaining
        }
        self.assertEqual(final_hashes, {hashlib.sha256(payload).hexdigest() for payload in payloads})
        records = [json.loads(line) for line in (self.data / "sort_history.jsonl").read_text(encoding="utf-8").splitlines()]
        outcomes = [record["event"] for record in records if record["event"] in {"applied", "failed"}]
        self.assertEqual(len(outcomes), 2)
        self.assertIn("applied", outcomes)
        self.assertNotIn("private", (self.data / "sort_history.jsonl").read_text(encoding="utf-8"))

    def test_sort_pipeline_uses_url_fallback_without_logging_url_and_preserves_undo_redo(self):
        source = self.downloads / "download_8392.pdf"
        payload = b"synthetic end-to-end download"
        source.write_bytes(payload)
        self.set_origin_urls(source, ["https://example.com/reports/annual-report-2026.pdf?token=do-not-log"])

        applied = self.run_script(SORT_SCRIPT, "--file", source.name, metadata="[]")
        renamed = self.downloads / "Документы/annual-report-2026.pdf"
        self.assertEqual(applied.returncode, 0, applied.stderr)
        self.assertTrue(renamed.exists())
        expected_hash = hashlib.sha256(payload).hexdigest()
        self.assertEqual(hashlib.sha256(renamed.read_bytes()).hexdigest(), expected_hash)
        records = [json.loads(line) for line in (self.data / "sort_history.jsonl").read_text(encoding="utf-8").splitlines()]
        self.assertEqual(records[-1]["event"], "applied")
        self.assertEqual(records[0]["new_name"], renamed.name)
        self.assertNotIn("do-not-log", (self.data / "sort_history.jsonl").read_text(encoding="utf-8"))

        history = self.run_script(SORT_SCRIPT, "--history")
        operation_id = json.loads(history.stdout)["operations"][0]["id"]
        for axis in ("name", "location"):
            toggled = self.run_script(SORT_SCRIPT, "--independent-toggle", operation_id, axis)
            self.assertEqual(toggled.returncode, 0, toggled.stderr)
        original = self.downloads / "download_8392.pdf"
        self.assertTrue(original.exists())
        self.assertEqual(hashlib.sha256(original.read_bytes()).hexdigest(), expected_hash)
        for axis in ("location", "name"):
            toggled = self.run_script(SORT_SCRIPT, "--independent-toggle", operation_id, axis)
            self.assertEqual(toggled.returncode, 0, toggled.stderr)
        self.assertTrue(renamed.exists())
        self.assertEqual(hashlib.sha256(renamed.read_bytes()).hexdigest(), expected_hash)

    def test_normal_filename_is_unchanged_even_with_metadata(self):
        source = self.downloads / "my report.pdf"
        source.write_bytes(b"normal named document")

        result = self.run_script(
            RENAME_SCRIPT,
            "--apply",
            metadata=json.dumps([{"Title": "Different metadata title"}]),
        )

        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertTrue(source.exists())
        self.assertEqual(source.read_bytes(), b"normal named document")
        self.assertFalse(self.data.exists())

    def test_pdf_subject_rename_is_lossless_and_undo_restores_source_name(self):
        source = self.downloads / "document.pdf"
        source.write_bytes(b"pdf fixture bytes")

        applied = self.run_script(
            RENAME_SCRIPT,
            "--apply",
            metadata=json.dumps([{"Title": "", "Subject": "Research: Q4/2026"}]),
        )

        renamed = self.downloads / "Research Q4 2026.pdf"
        self.assertEqual(applied.returncode, 0, applied.stderr)
        self.assertFalse(source.exists())
        self.assertEqual(renamed.read_bytes(), b"pdf fixture bytes")
        expected_hash = hashlib.sha256(b"pdf fixture bytes").hexdigest()
        records = [
            json.loads(line)
            for line in (self.data / "rename_history.jsonl").read_text(encoding="utf-8").splitlines()
        ]
        planned = next(record for record in records if record["event"] == "planned")
        self.assertEqual(planned["old_name"], "document.pdf")
        self.assertEqual(planned["new_name"], renamed.name)
        self.assertEqual(planned["sha256"], expected_hash)
        self.assertEqual(records[-1]["event"], "applied")

        undone = self.run_script(RENAME_SCRIPT, "--undo")
        self.assertEqual(undone.returncode, 0, undone.stderr)
        self.assertTrue(source.exists())
        self.assertFalse(renamed.exists())
        self.assertEqual(source.read_bytes(), b"pdf fixture bytes")
        self.assertEqual(hashlib.sha256(source.read_bytes()).hexdigest(), expected_hash)
        self.assertEqual(
            json.loads((self.data / "rename_history.jsonl").read_text(encoding="utf-8").splitlines()[-1])["event"],
            "undone",
        )

    def test_source_replacement_before_atomic_claim_preserves_both_and_logs_failure(self):
        module = self.rename_module()
        source = self.downloads / "document.pdf"
        retained = self.downloads / "retained-original.pdf"
        source.write_bytes(b"original bytes")
        expected_original_hash = hashlib.sha256(source.read_bytes()).hexdigest()
        replacement_bytes = b"raced replacement bytes"
        real_rename = module._rename_exclusive
        raced = False

        def replace_before_claim(source_name, target_name, directory_fd):
            nonlocal raced
            if not raced and source_name == source.name:
                raced = True
                source.rename(retained)
                source.write_bytes(replacement_bytes)
            return real_rename(source_name, target_name, directory_fd)

        with patch.object(module, "_rename_exclusive", side_effect=replace_before_claim):
            result = self.apply_with_fixture_metadata(module, source, self.data / "rename_history.jsonl")

        self.assertEqual(result, source)
        self.assertEqual(source.read_bytes(), replacement_bytes)
        self.assertEqual(retained.read_bytes(), b"original bytes")
        self.assertEqual(hashlib.sha256(retained.read_bytes()).hexdigest(), expected_original_hash)
        self.assertFalse((self.downloads / "Annual Report.pdf").exists())
        operations = module._read_operations(self.data / "rename_history.jsonl")
        operation = next(iter(operations.values()))
        self.assertEqual(operation["event"], "failed")
        self.assertNotIn("applied_timestamp", operation)

    def test_source_replacement_after_atomic_claim_keeps_replacement_and_staged_original(self):
        module = self.rename_module()
        source = self.downloads / "document.pdf"
        original = b"original bytes after claim"
        replacement = b"new user file after claim"
        source.write_bytes(original)
        real_rename = module._rename_exclusive
        raced = False

        def replace_after_claim(source_name, target_name, directory_fd):
            nonlocal raced
            result = real_rename(source_name, target_name, directory_fd)
            if not raced and source_name == source.name:
                raced = True
                source.write_bytes(replacement)
            return result

        with patch.object(module, "_rename_exclusive", side_effect=replace_after_claim):
            result = self.apply_with_fixture_metadata(module, source, self.data / "rename_history.jsonl")

        self.assertEqual(result, source)
        self.assertEqual(source.read_bytes(), replacement)
        staged_files = list(self.downloads.glob(".tactra-rename-*.pending"))
        self.assertEqual(len(staged_files), 1)
        self.assertEqual(staged_files[0].read_bytes(), original)
        self.assertEqual(hashlib.sha256(staged_files[0].read_bytes()).hexdigest(), hashlib.sha256(original).hexdigest())
        operations = module._read_operations(self.data / "rename_history.jsonl")
        operation = next(iter(operations.values()))
        self.assertEqual(operation["event"], "failed")
        self.assertNotIn("applied_timestamp", operation)
        self.assertFalse((self.downloads / "Annual Report.pdf").exists())

    def test_destination_created_during_move_is_preserved_and_source_restored(self):
        module = self.rename_module()
        source = self.downloads / "document.pdf"
        target = self.downloads / "Annual Report.pdf"
        source_bytes = b"source bytes"
        target_bytes = b"concurrent destination bytes"
        source.write_bytes(source_bytes)
        real_rename = module._rename_exclusive
        moves = 0

        def occupy_destination(source_name, target_name, directory_fd):
            nonlocal moves
            moves += 1
            if moves == 2:
                target.write_bytes(target_bytes)
            return real_rename(source_name, target_name, directory_fd)

        with patch.object(module, "_rename_exclusive", side_effect=occupy_destination):
            result = self.apply_with_fixture_metadata(module, source, self.data / "rename_history.jsonl")

        self.assertEqual(result, source)
        self.assertEqual(source.read_bytes(), source_bytes)
        self.assertEqual(target.read_bytes(), target_bytes)
        operations = module._read_operations(self.data / "rename_history.jsonl")
        operation = next(iter(operations.values()))
        self.assertEqual(operation["event"], "failed")
        self.assertEqual(operation["sha256"], hashlib.sha256(source_bytes).hexdigest())
        self.assertNotIn("applied_timestamp", operation)

    def test_image_capture_date_renames_only_from_valid_embedded_date(self):
        source = self.downloads / "IMG_0042.jpg"
        source.write_bytes(b"jpeg fixture")

        result = self.run_script(
            RENAME_SCRIPT,
            "--apply",
            metadata=json.dumps([{"DateTimeOriginal": "2024:03:02 11:07:09"}]),
        )

        renamed = self.downloads / "2024-03-02_11-07.jpg"
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertTrue(renamed.exists())
        self.assertEqual(renamed.read_bytes(), b"jpeg fixture")

    def test_missing_or_malformed_metadata_leaves_technical_file_untouched(self):
        responses = (
            "not json",
            "{}",
            "[]",
            json.dumps([None]),
            json.dumps([{"Title": ["not a scalar title"]}]),
            json.dumps([{"DateTimeOriginal": "2024:99:99 28:75:00"}]),
        )
        for index, response in enumerate(responses):
            with self.subTest(response=response):
                source = self.downloads / f"document{index}.pdf"
                source.write_bytes(b"must remain intact")
                result = self.run_script(RENAME_SCRIPT, "--apply", metadata=response)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertTrue(source.exists())
                self.assertEqual(source.read_bytes(), b"must remain intact")

    def test_collision_preserves_both_files(self):
        source = self.downloads / "document.pdf"
        target = self.downloads / "Annual Report.pdf"
        source.write_bytes(b"source bytes")
        target.write_bytes(b"preexisting destination")

        result = self.run_script(
            RENAME_SCRIPT,
            "--apply",
            metadata=json.dumps([{"Title": "Annual Report"}]),
        )

        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(source.read_bytes(), b"source bytes")
        self.assertEqual(target.read_bytes(), b"preexisting destination")

    def test_reserved_generated_name_is_rejected(self):
        source = self.downloads / "document.pdf"
        source.write_bytes(b"keep original name")

        result = self.run_script(
            RENAME_SCRIPT,
            "--apply",
            metadata=json.dumps([{"Title": "CON"}]),
        )

        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertTrue(source.exists())
        self.assertEqual(source.read_bytes(), b"keep original name")
        self.assertFalse((self.downloads / "CON.pdf").exists())

    def test_batch_sort_uses_same_safe_name_and_independent_axes_restore_original(self):
        source = self.downloads / "document.pdf"
        source.write_bytes(b"batch pdf fixture")

        applied = self.run_script(
            SORT_SCRIPT,
            "--apply",
            metadata=json.dumps([{"Title": "Annual Report"}]),
        )

        renamed = self.downloads / "Документы/Annual Report.pdf"
        self.assertEqual(applied.returncode, 0, applied.stderr)
        self.assertTrue(renamed.exists())
        self.assertEqual(renamed.read_bytes(), b"batch pdf fixture")
        history = self.run_script(SORT_SCRIPT, "--history")
        self.assertEqual(history.returncode, 0, history.stderr)
        operation_id = json.loads(history.stdout)["operations"][0]["id"]
        name_undone = self.run_script(SORT_SCRIPT, "--independent-toggle", operation_id, "name")
        self.assertEqual(name_undone.returncode, 0, name_undone.stderr)
        location_undone = self.run_script(SORT_SCRIPT, "--independent-toggle", operation_id, "location")
        self.assertEqual(location_undone.returncode, 0, location_undone.stderr)
        self.assertTrue(source.exists())
        self.assertFalse(renamed.exists())
        self.assertEqual(source.read_bytes(), b"batch pdf fixture")


if __name__ == "__main__":
    unittest.main()
