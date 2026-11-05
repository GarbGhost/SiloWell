import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

PROJECT = Path(__file__).resolve().parents[1]

class ExistingDownloadsTests(unittest.TestCase):
    def setUp(self):
        parent = PROJECT / "Tests/DownloadsSandbox/Temp"
        parent.mkdir(parents=True, exist_ok=True)
        self.tmp = tempfile.TemporaryDirectory(prefix="existing-downloads-", dir=parent)
        self.root = Path(self.tmp.name)
        self.downloads = self.root / "Downloads"
        self.downloads.mkdir()
        self.data = self.root / "Data"
        self.env = dict(os.environ, SMART_DOWNLOADS_DOWNLOADS=str(self.downloads),
                        SMART_DOWNLOADS_DATA=str(self.data), PYTHONDONTWRITEBYTECODE="1")

    def tearDown(self):
        self.tmp.cleanup()

    def run_engine(self, *args):
        return subprocess.run([sys.executable, "-B", str(PROJECT / "Engine/sort.py"), *args],
                              env=self.env, capture_output=True, text=True, timeout=30)

    def preview(self):
        result = self.run_engine("--existing-preview")
        self.assertEqual(result.returncode, 0, result.stderr)
        return json.loads(result.stdout)["files"]

    def confirm(self, row):
        return self.run_engine("--existing-file", json.dumps(row))

    def test_preview_is_read_only_top_level_and_excludes_links_and_partial_downloads(self):
        for name in ["old.txt", "кириллица 📄.pdf", "unfinished.crdownload"]:
            (self.downloads / name).write_text("fixture")
        (self.downloads / "Mac-Backup").mkdir()
        (self.downloads / "Mac-Backup/keep.pdf").write_text("protected")
        (self.downloads / "Документы").mkdir()
        (self.downloads / "Документы/nested.pdf").write_text("protected")
        (self.downloads / "link.txt").symlink_to(self.downloads / "old.txt")
        os.mkfifo(self.downloads / "pipe")
        rows = self.preview()
        self.assertEqual({r['name'] for r in rows}, {"old.txt", "кириллица 📄.pdf"})
        self.assertFalse(self.data.exists())
        self.assertEqual((self.downloads / "old.txt").read_text(), "fixture")

    def test_only_confirmed_file_moves_and_history_v3_supports_location_undo_redo(self):
        for name in ["old.txt", "unselected.txt"]: (self.downloads / name).write_text(name)
        row = next(r for r in self.preview() if r['name'] == "old.txt")
        result = self.confirm(row)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertTrue((self.downloads / "unselected.txt").exists())
        self.assertFalse((self.downloads / "old.txt").exists())
        history = json.loads(self.run_engine("--history").stdout)['operations']
        self.assertEqual(len(history), 1)
        self.assertEqual(history[0]['independent_version'], 3)
        for _ in range(2):
            result = self.run_engine("--independent-toggle", history[0]['id'], "location")
            self.assertEqual(result.returncode, 0, result.stderr)
        self.assertTrue((self.downloads / row['category'] / row['target_name']).exists())

    def test_replaced_and_modified_files_are_rejected(self):
        source = self.downloads / "old.txt"
        source.write_text("original")
        row = self.preview()[0]
        original_stat = source.stat()
        source.write_text("replaced")
        os.utime(source, ns=(original_stat.st_atime_ns, original_stat.st_mtime_ns))
        self.assertNotEqual(self.confirm(row).returncode, 0)
        source.rename(self.downloads / ".saved")
        source.write_text("original")
        self.assertNotEqual(self.confirm(row).returncode, 0)
        self.assertEqual(source.read_text(), "original")

    def test_late_conflict_preserves_both_files_and_other_selection_can_succeed(self):
        for name in ["one.txt", "two.txt"]: (self.downloads / name).write_text(name)
        rows = self.preview()
        first, second = rows
        target = self.downloads / first['category'] / first['target_name']
        target.parent.mkdir()
        target.write_text("existing destination")
        self.assertNotEqual(self.confirm(first).returncode, 0)
        self.assertEqual(self.confirm(second).returncode, 0)
        self.assertEqual(target.read_text(), "existing destination")
        self.assertEqual((self.downloads / first['name']).read_text(), first['name'])

    def test_dangling_symlink_conflict_gets_free_target(self):
        (self.downloads / "old.txt").write_text("old")
        category = self.downloads / "Документы"
        category.mkdir()
        occupied = category / "old.txt"
        occupied.symlink_to(category / "missing")
        row = self.preview()[0]
        self.assertTrue(row['conflict'])
        self.assertNotEqual(row['target_name'], "old.txt")
        self.assertEqual(self.confirm(row).returncode, 0)
        self.assertTrue(occupied.is_symlink())

    def test_path_traversal_and_category_injection_are_rejected(self):
        source = self.downloads / "old.txt"
        source.write_text("protected")
        row = self.preview()[0]
        for key, value in [('name', '../outside.txt'), ('target_name', '../outside.txt'), ('category', '../outside')]:
            with self.subTest(key=key):
                self.assertNotEqual(self.confirm(dict(row, **{key: value})).returncode, 0)
        self.assertEqual(source.read_text(), "protected")

    def test_category_symlink_and_source_symlink_replacements_preserve_data(self):
        source = self.downloads / "old.txt"
        source.write_text("protected")
        row = self.preview()[0]
        outside = self.root / "outside"
        outside.mkdir()
        (self.downloads / row['category']).symlink_to(outside)
        self.assertNotEqual(self.confirm(row).returncode, 0)
        self.assertEqual(list(outside.iterdir()), [])
        source.rename(self.downloads / ".saved")
        source.symlink_to(self.downloads / ".saved")
        self.assertNotEqual(self.confirm(row).returncode, 0)
        self.assertEqual((self.downloads / ".saved").read_text(), "protected")

    def test_simultaneous_confirmation_is_applied_once(self):
        (self.downloads / "old.txt").write_text("only once")
        row = self.preview()[0]
        args = [sys.executable, "-B", str(PROJECT / "Engine/sort.py"), "--existing-file", json.dumps(row)]
        processes = [subprocess.Popen(args, env=self.env, stdout=subprocess.PIPE, stderr=subprocess.PIPE) for _ in range(2)]
        outputs = [p.communicate(timeout=30) for p in processes]
        self.assertEqual(sorted(p.returncode for p in processes), [0, 0])
        self.assertEqual(sorted(json.loads(output[0])["outcome"] for output in outputs),
                         ["already_sorted", "moved"])
        history = json.loads(self.run_engine("--history").stdout)['operations']
        self.assertEqual(len(history), 1)

    def test_formats_empty_large_unicode_and_duplicates(self):
        names = ['пустой.txt', 'image.png', 'archive.zip', 'movie.mp4', 'sound.mp3', 'installer.dmg', 'unknown.blob']
        for name in names: (self.downloads / name).write_bytes(b'')
        (self.downloads / 'large.bin').write_bytes(b'x' * (8 * 1024 * 1024))
        rows = self.preview()
        self.assertEqual(len(rows), 8)
        for row in rows:
            result = self.confirm(row)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual((self.downloads / row['category'] / row['target_name']).stat().st_size, row['size'])

    def test_requested_pdf_conflict_allows_another_manual_name_and_undo_redo(self):
        name = 'Open Source Mac Apps - Indie Goodies (2).pdf'
        requested = 'Open Source Mac Apps - Indie Goodies.pdf'
        alternative = 'Open Source Mac Apps - Indie Goodies personal.pdf'
        (self.downloads / name).write_bytes(b'PDF fixture')
        category = self.downloads / 'Документы'
        category.mkdir()
        occupied = category / requested
        occupied.write_bytes(b'original protected PDF')
        row = self.preview()[0]
        self.assertEqual(self.confirm(row).returncode, 0)
        item = json.loads(self.run_engine('--history').stdout)['operations'][0]
        conflict = self.run_engine('--independent-rename', item['id'], requested)
        self.assertNotEqual(conflict.returncode, 0)
        self.assertIn('Целевой путь занят', conflict.stderr)
        self.assertEqual(occupied.read_bytes(), b'original protected PDF')
        refreshed = json.loads(self.run_engine('--history').stdout)['operations'][0]
        self.assertTrue(refreshed['needs_manual_name'])
        result = self.run_engine('--independent-rename', item['id'], alternative)
        self.assertEqual(result.returncode, 0, result.stderr)
        for axis in ['name', 'name', 'location', 'location']:
            result = self.run_engine('--independent-toggle', item['id'], axis)
            self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual((category / alternative).read_bytes(), b'PDF fixture')
        self.assertEqual(self.run_engine('--clear-history').returncode, 0)
        self.assertEqual(json.loads(self.run_engine('--history').stdout)['operations'], [])
        self.assertNotEqual(self.run_engine('--independent-toggle', item['id'], 'name').returncode, 0)

    def test_explicit_consent_can_sort_a_previously_returned_file(self):
        (self.downloads / 'old.txt').write_text('old')
        self.assertEqual(self.confirm(self.preview()[0]).returncode, 0)
        item = json.loads(self.run_engine('--history').stdout)['operations'][0]
        self.assertEqual(self.run_engine('--independent-toggle', item['id'], 'location').returncode, 0)
        # Automatic retry remains suppressed; a new explicit confirmation can proceed.
        self.assertNotEqual(self.run_engine('--file', 'old.txt').returncode, 0)
        self.assertEqual(self.confirm(self.preview()[0]).returncode, 0)

    def test_preview_excludes_file_changed_during_stability_interval(self):
        from unittest.mock import patch
        sys.path.insert(0, str(PROJECT / 'Engine'))
        try:
            import sort as sorter
        finally:
            sys.path.remove(str(PROJECT / 'Engine'))
        source = self.downloads / 'growing.txt'
        source.write_text('partial')
        with patch.object(sorter.time, 'sleep', side_effect=lambda _: source.write_text('still downloading')):
            self.assertEqual(sorter.existing_preview(self.downloads, self.downloads), [])
        self.assertEqual(source.read_text(), 'still downloading')

if __name__ == '__main__': unittest.main()
