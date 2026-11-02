"""Runs explicitly selected review/production candidate binaries only in non-GUI diagnostics."""
import hashlib
import json
import os
from pathlib import Path
import plistlib
import subprocess
import unittest

PROJECT = Path(__file__).resolve().parents[1]
SANDBOX = PROJECT / 'Tests/DownloadsSandbox'


class ReviewLaunchDiagnosticsTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        selected = os.environ.get('SILOWELL_LAUNCH_DIAGNOSTICS_APP')
        if not selected:
            raise unittest.SkipTest('No headless-capable review candidate explicitly selected')
        cls.app = Path(selected).resolve()
        cls.app.relative_to(SANDBOX)
        info = plistlib.loads((cls.app / 'Contents/Info.plist').read_bytes())
        if info.get('SiloWellReviewBuild') is not True:
            raise RuntimeError('Refusing to invoke an unmarked or old candidate, which could start GUI')
        Path(os.environ['TMPDIR']).resolve().relative_to(SANDBOX)

    def invoke(self, *arguments):
        before = self.snapshot()
        result = subprocess.run(
            [str(self.app / 'Contents/MacOS/SiloWell'), '--diagnose-launch', *arguments],
            capture_output=True, text=True, timeout=15,
            env=os.environ | {'PYTHONDONTWRITEBYTECODE': '1'})
        self.assertEqual(self.snapshot(), before)
        return result

    def snapshot(self):
        return {str(p.relative_to(self.app)): hashlib.sha256(p.read_bytes()).hexdigest()
                for p in self.app.rglob('*') if p.is_file()}

    def assert_isolated(self, result):
        self.assertEqual(result.returncode, 0, result.stderr)
        report = json.loads(result.stdout)
        self.assertEqual(report['mode'], 'isolatedTest')
        self.assertTrue(report['reviewBuild'])
        for key in ('guiStarted', 'watcherStarted', 'preferencesAccessed'):
            self.assertFalse(report[key])
        self.assertFalse(report['appsScanned'])
        for key, directory in [('downloads', 'Downloads'), ('data', 'Data'), ('temporary', 'Temp')]:
            self.assertEqual(report[key], str(SANDBOX / directory))
        self.assertEqual(report['appsRoots'], [str(SANDBOX / 'AppsInventoryReview/Fixtures')])
        self.assertEqual(report['engine'], str(self.app / 'Contents/Resources/Engine/sort.py'))
        self.assertEqual(report['managedCategoryCount'], 9)

    def test_review_without_test_argument_is_still_isolated(self):
        self.assert_isolated(self.invoke())

    def test_explicit_test_argument_uses_the_same_isolated_routes(self):
        self.assert_isolated(self.invoke('--downloads-test-mode'))

    def test_malformed_test_argument_exits_before_swiftui(self):
        result = self.invoke('--downloads-test-mode=false')
        self.assertEqual(result.returncode, 2)
        self.assertIn('--downloads-test-mode', result.stderr)
        self.assertEqual(result.stdout, '')


    def test_real_apps_review_diagnostics_keep_downloads_synthetic_without_scanning(self):
        result = self.invoke('--apps-real-inventory-review')
        self.assertEqual(result.returncode, 0, result.stderr)
        report = json.loads(result.stdout)
        self.assertEqual(report['mode'], 'appsRealInventoryReview')
        self.assertTrue(report['reviewBuild'])
        self.assertFalse(report['appsScanned'])
        self.assertFalse(report['watcherStarted'])
        self.assertFalse(report['preferencesAccessed'])
        self.assertEqual(report['downloads'], str(SANDBOX / 'Downloads'))
        self.assertEqual(report['data'], str(SANDBOX / 'Data'))
        self.assertEqual(report['appsRoots'], [
            '/Applications', '/System/Applications', '/System/Applications/Utilities',
            str(Path.home() / 'Applications')
        ])

    def test_real_apps_review_flag_fails_closed_outside_review_binary(self):
        result = self.invoke('--apps-real-inventory-review=false')
        self.assertEqual(result.returncode, 2)
        self.assertIn('--apps-real-inventory-review', result.stderr)
        self.assertEqual(result.stdout, '')


class ProductionCandidateDiagnosticsTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        selected = os.environ.get('SILOWELL_PRODUCTION_CANDIDATE')
        if not selected:
            raise unittest.SkipTest('No sandbox-local production candidate explicitly selected')
        cls.app = Path(selected).resolve()
        cls.app.relative_to(SANDBOX)
        info = plistlib.loads((cls.app / 'Contents/Info.plist').read_bytes())
        if 'SiloWellReviewBuild' in info or 'SiloWellAppsSyntheticReview' in info:
            raise RuntimeError('Production candidate contains a review isolation marker')
        Path(os.environ['TMPDIR']).resolve().relative_to(SANDBOX)

    def test_production_apps_routing_diagnostic_does_not_scan_real_apps(self):
        before = {
            str(path.relative_to(self.app)): hashlib.sha256(path.read_bytes()).hexdigest()
            for path in self.app.rglob('*') if path.is_file()
        }
        result = subprocess.run(
            [str(self.app / 'Contents/MacOS/SiloWell'), '--diagnose-launch', '--apps-real-inventory-review'],
            capture_output=True, text=True, timeout=15,
            env=os.environ | {'PYTHONDONTWRITEBYTECODE': '1'},
        )
        after = {
            str(path.relative_to(self.app)): hashlib.sha256(path.read_bytes()).hexdigest()
            for path in self.app.rglob('*') if path.is_file()
        }
        self.assertEqual(after, before)
        self.assertEqual(result.returncode, 0, result.stderr)
        report = json.loads(result.stdout)
        self.assertEqual(report['mode'], 'appsRealInventoryReview')
        self.assertTrue(report['reviewBuild'])  # sandbox location forces storage isolation
        self.assertFalse(report['appsScanned'])
        self.assertFalse(report['guiStarted'])
        self.assertFalse(report['watcherStarted'])
        self.assertFalse(report['preferencesAccessed'])
        self.assertEqual(report['downloads'], str(SANDBOX / 'Downloads'))
        self.assertEqual(report['data'], str(SANDBOX / 'Data'))
        self.assertEqual(report['temporary'], str(SANDBOX / 'Temp'))
        self.assertEqual(report['appsRoots'], [
            '/Applications', '/System/Applications', '/System/Applications/Utilities',
            str(Path.home() / 'Applications')
        ])
