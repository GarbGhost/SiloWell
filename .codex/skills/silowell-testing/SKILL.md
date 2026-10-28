---
name: silowell-testing
description: Use when running or diagnosing SiloWell SwiftPM/SwiftUI regressions or Python Engine tests, including synthetic fixtures, Downloads test mode, and test isolation.
---

# SiloWell testing workflow

Use this skill for test requests and regression work. Read the repository `AGENTS.md` first and inspect the current branch and `git status --short --branch`. Keep changes limited to the requested scope; do not overwrite unrelated work. `AGENTS.md` is the source of global project safety rules; follow it rather than copying or weakening it here.

## Isolation is required

- Run file-operation tests only against synthetic fixtures inside `Tests/DownloadsSandbox`. Swift fixtures must be rooted in project test fixtures (use `App/Tests/TactraTests/TestFixtureSupport.swift`); Python fixtures belong under the project sandbox.
- Set `TMPDIR` to a project-local directory under `Tests/DownloadsSandbox/Temp` for test commands. Keep SwiftPM scratch, cache, config, and security paths inside `Tests/DownloadsSandbox` too. Use `PYTHONDONTWRITEBYTECODE=1` and `python3 -B` for Python tests.
- Never let tests use `FileManager.default.temporaryDirectory` as a fixture root or write temporary files outside the sandbox. Inspect relevant test setup and subprocess environments before running tests; if a test can escape the sandbox, stop and report the gap rather than running it.
- `--downloads-test-mode` must constrain **both** Downloads and Apps to synthetic sandbox fixtures. It must never scan real `~/Downloads`, installed Apps roots, or user Application Support history/preferences.
- Do not launch normal-mode GUI or watchers for testing. If GUI verification is explicitly requested, first ask the user to manually quit any active SiloWell, then launch only with `--downloads-test-mode`. Never kill or quit it automatically.
- Preserve existing sandbox contents. Do not clean fixtures, caches, backups, or review builds.

## Run tests

From the repository root, establish a unique run directory under the existing `Tests/DownloadsSandbox` (for example `Tests/DownloadsSandbox/TestRuns/swift-<date>-<time>`), then create its `Temp`, `SwiftPM`, `Cache`, `Config`, and `Security` subdirectories. Do not remove or reuse existing data. Export `TMPDIR` to that run's `Temp` for each invocation.

Focused Swift tests use SwiftPM's supported `--filter` option; replace `<TestSuiteOrMethod>` with the actual XCTest class or method name:

```sh
RUN="$PWD/Tests/DownloadsSandbox/TestRuns/swift-<date>-<time>"
mkdir -p "$RUN/Temp" "$RUN/SwiftPM" "$RUN/Cache" "$RUN/Config" "$RUN/Security"
TMPDIR="$RUN/Temp" swift test --package-path App \
  --scratch-path "$RUN/SwiftPM" --cache-path "$RUN/Cache" \
  --config-path "$RUN/Config" --security-path "$RUN/Security" \
  --filter '<TestSuiteOrMethod>'
```

Run the complete Swift suite by omitting `--filter` from that command. Current tests are in `App/Tests/TactraTests/`; inspect test names before choosing a focused filter.

Run one Python test module or the full discovered suite with project-local temporary files and no bytecode writes:

```sh
RUN="$PWD/Tests/DownloadsSandbox/TestRuns/python-<date>-<time>"
mkdir -p "$RUN/Temp"
TMPDIR="$RUN/Temp" PYTHONDONTWRITEBYTECODE=1 python3 -B -m unittest Tests.test_safe_rename_sandbox
TMPDIR="$RUN/Temp" PYTHONDONTWRITEBYTECODE=1 python3 -B -m unittest discover -s Tests
```

Focused Python modules include `Tests.test_sort_sandbox`, `Tests.test_safe_rename_sandbox`, and `Tests.test_independent_history_sandbox`. `Tests.test_signed_bundle_no_bytecode` checks an existing signed review bundle; run it only when relevant and inspect its fixture paths first.

Do not run the full Swift or Python suite for documentation-only changes unless the user asks. Do not invent SwiftPM flags. Release build, bundle, or signature validation belongs to release-scoped work; inspect `Scripts/build-installable-review-app.sh` and coordinate with the release workflow rather than duplicating it here.

## Regression coverage

When the changed behavior applies, select focused coverage for long filenames and rename collisions; `history_cleared` preventing old Undo; Apps symlink containment, duplicate bundle IDs, Unicode names/search, and malformed `Info.plist`; cancellation and concurrent operations. Locate current test names with `rg` before filtering. Do not assume fixed test counts.

For new cases, use synthetic fixtures only and keep Swift fixture roots in the project sandbox. Verify the test itself cannot touch real Downloads, real app bundles, or user support data. Do not change unrelated app behavior or fixtures just to validate this skill.

## Failures and report

Capture complete command output and elapsed time. On failure, preserve the failing output, identify the first actionable error, inspect whether it is an isolation issue, product regression, build/environment issue, or possible flake, and report that diagnosis. Rerun only after investigating a plausible transient cause; never suppress or relabel a failure as a pass. Report commands exactly as run, pass/fail result and timing when tests ran, sandbox fixtures read or changed, relevant codepaths not exercised, and remaining risks. For documentation-only work, say builds and test suites were not run.
