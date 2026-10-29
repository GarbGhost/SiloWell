"""Regression checks for mandatory, well-formed review build metadata."""
import os
from pathlib import Path
import subprocess
import unittest

PROJECT = Path(__file__).resolve().parents[1]
SCRIPT = PROJECT / "Scripts/build-installable-review-app.sh"


class ReviewBuildMetadataTests(unittest.TestCase):
    def run_script(self, version=None, build=None):
        environment = os.environ.copy()
        environment.pop("SILOWELL_VERSION", None)
        environment.pop("SILOWELL_BUILD_NUMBER", None)
        environment["SILOWELL_REVIEW_DIRECTORY"] = str(
            PROJECT / "Tests/DownloadsSandbox/MetadataValidationMustNotBuild"
        )
        if version is not None:
            environment["SILOWELL_VERSION"] = version
        if build is not None:
            environment["SILOWELL_BUILD_NUMBER"] = build
        return subprocess.run(
            ["zsh", str(SCRIPT)], cwd=PROJECT, env=environment,
            capture_output=True, text=True, timeout=10,
        )

    def test_missing_explicit_version_fails_before_build(self):
        result = self.run_script(build="17")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Set SILOWELL_VERSION explicitly", result.stderr)

    def test_malformed_version_fails_before_build(self):
        result = self.run_script(version="1.0", build="17")
        self.assertEqual(result.returncode, 2, result.stderr)
        self.assertIn("expected numeric MAJOR.MINOR.PATCH", result.stderr)

    def test_non_positive_or_non_numeric_build_fails_before_build(self):
        result = self.run_script(version="1.0.10", build="12x")
        self.assertEqual(result.returncode, 2, result.stderr)
        self.assertIn("expected a positive integer", result.stderr)


if __name__ == "__main__":
    unittest.main()
