from __future__ import annotations

import hashlib
import json
import os
import plistlib
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest
import uuid

PROJECT = Path(__file__).resolve().parents[1]
APP = Path(os.environ.get(
    "SILOWELL_RELEASE_APP",
    str(PROJECT / "Tests/DownloadsSandbox/HistoryGlassIconReview/SiloWell.app"),
)).resolve()
REVIEW = Path(os.environ.get("SILOWELL_RELEASE_WORKSPACE", str(APP.parent))).resolve()
ENGINE = APP / "Contents/Resources/Engine"


class SignedBundleBytecodeRegressionTests(unittest.TestCase):
    def test_packaged_engine_history_sort_rename_undo_preserve_bundle_signature(self):
        if not APP.is_dir():
            self.skipTest("Release candidate has not been built")

        sort_script = ENGINE / "sort.py"
        safe_rename_script = ENGINE / "safe_rename.py"
        self.assertEqual(len(list(ENGINE.glob("*.py"))), 9)
        categories = next((candidate for candidate in (
            APP / "Contents/Resources/SiloWell_SiloWellApp.bundle/Contents/Resources/managed_categories.json",
            APP / "Contents/Resources/Tactra_SiloWellApp.bundle/Contents/Resources/managed_categories.json",
            APP / "Contents/Resources/Tactra_TactraApp.bundle/Contents/Resources/managed_categories.json",
        ) if candidate.is_file()), None)
        self.assertIsNotNone(categories)
        self.assertTrue(categories.is_file())
        with (APP / "Contents/Info.plist").open("rb") as stream:
            info = plistlib.load(stream)
        self.assertEqual(info["CFBundleIdentifier"], "com.tactra.app")
        self.assertEqual(info["CFBundleShortVersionString"], os.environ.get("SILOWELL_EXPECTED_VERSION", "1.0.5"))
        self.assertEqual(info["CFBundleVersion"], os.environ.get("SILOWELL_EXPECTED_BUILD", "6"))
        self.assertEqual(info["CFBundleIconFile"], "AppIcon")
        icon = APP / "Contents/Resources/AppIcon.icns"
        self.assertTrue(icon.is_file())

        def snapshot_bundle():
            tree = {}
            for path in sorted(APP.rglob("*")):
                relative = str(path.relative_to(APP))
                if path.is_symlink():
                    tree[relative] = ("symlink", os.readlink(path))
                elif path.is_file():
                    tree[relative] = ("file", hashlib.sha256(path.read_bytes()).hexdigest())
                elif path.is_dir():
                    tree[relative] = ("dir",)
            return tree

        before = snapshot_bundle()
        subprocess.run(["codesign", "--verify", "--deep", "--strict", str(APP)], check=True)
        workspace = REVIEW / "PythonBytecodeRegression"
        workspace.mkdir(parents=True, exist_ok=True)
        fixture = Path(tempfile.mkdtemp(prefix="run-", dir=workspace))
        downloads = fixture / "Downloads"
        data = fixture / "Data"
        temporary = fixture / "Temp"
        for directory in (downloads, data, temporary):
            directory.mkdir()
        source = downloads / "fixture.txt"
        payload = b"signed app bytecode regression fixture\n"
        source.write_bytes(payload)

        environment = os.environ.copy()
        environment.update({
            "PYTHONDONTWRITEBYTECODE": "1",
            "SMART_DOWNLOADS_DOWNLOADS": str(downloads),
            "SMART_DOWNLOADS_DATA": str(data),
            "TMPDIR": str(temporary),
        })
        environment.pop("SMART_DOWNLOADS_TEST_MODE", None)

        def invoke(script: Path, *arguments: str) -> subprocess.CompletedProcess[str]:
            return subprocess.run(
                [sys.executable, "-B", str(script), *arguments],
                cwd=fixture, env=environment, capture_output=True, text=True, check=True,
            )

        try:
            invoke(sort_script, "--preview")
            invoke(sort_script, "--apply")
            rows = json.loads(invoke(sort_script, "--history").stdout)["operations"]
            operation_id = rows[0]["id"]
            invoke(sort_script, "--independent-rename", operation_id, "Synthetic Release Name.txt")
            invoke(sort_script, "--independent-toggle", operation_id, "name")
            invoke(sort_script, "--independent-toggle", operation_id, "location")
            for _ in range(5):
                invoke(sort_script, "--history")
            invoke(sort_script, "--clear-history")
            self.assertEqual(json.loads(invoke(sort_script, "--history").stdout)["operations"], [])
            rejected = subprocess.run(
                [sys.executable, "-B", str(sort_script), "--undo", operation_id],
                cwd=fixture, env=environment, capture_output=True, text=True,
            )
            self.assertEqual(rejected.returncode, 1)
            self.assertEqual(list(ENGINE.rglob("__pycache__")), [])
            self.assertEqual(list(ENGINE.rglob("*.pyc")), [])
            (downloads / "IMG_8392.pdf").write_bytes(b"safe rename preview fixture")
            invoke(safe_rename_script, "--preview")
            self.assertEqual(source.read_bytes(), payload)
            self.assertEqual(list(ENGINE.rglob("__pycache__")), [])
            self.assertEqual(list(ENGINE.rglob("*.pyc")), [])
            self.assertEqual(snapshot_bundle(), before)
            subprocess.run(["codesign", "--verify", "--deep", "--strict", str(APP)], check=True)
        finally:
            shutil.rmtree(fixture, ignore_errors=True)


if __name__ == "__main__":
    unittest.main()
