# SiloWell development workflow

The default cycle is **source changes → focused tests → integration checks → accumulated fixes → release candidate only by separate permission**. A code change never implies a new production build or installation.

## Development

1. Read `AGENTS.md` and the applicable skill instructions; record branch, HEAD, and worktree state.
2. Reproduce the defect with synthetic data and add a focused regression test.
3. Make the smallest source change that addresses the reproduction.
4. Run the related test or tests. Compile a debug target when compilation evidence is useful.
5. Keep file-operation fixtures and temporary files under `Tests/DownloadsSandbox`.

Do not change the production build number, create a production candidate, install an app, create a rollback copy, or run against real Downloads as part of an ordinary development fix.

## Integration

At the end of a coherent feature or fix set, check the Swift/Python boundary, history, Undo/Redo, race and conflict behavior, localization, and relevant safety cases. Run the complete Swift and Python suites when the logical stage is ready. Inspect the whole diff, run `git diff --check`, and confirm no test escaped `Tests/DownloadsSandbox`.

Use one reusable SwiftPM cache tree and unique per-run temporary data. For example:

```sh
ROOT="$PWD"
CACHE="$ROOT/Tests/DownloadsSandbox/BuildCache/SwiftPM"
RUN="$ROOT/Tests/DownloadsSandbox/TestRuns/$(date +%Y%m%d-%H%M%S)-$$"
mkdir -p "$CACHE/Cache" "$CACHE/Config" "$CACHE/Security" "$CACHE/Scratch" "$RUN/Temp"
TMPDIR="$RUN/Temp" swift test --package-path App \
  --scratch-path "$CACHE/Scratch" --cache-path "$CACHE/Cache" \
  --config-path "$CACHE/Config" --security-path "$CACHE/Security"
TMPDIR="$RUN/Temp" PYTHONDONTWRITEBYTECODE=1 python3 -B -m unittest discover -s Tests
```

For a focused Swift test, add the supported `--filter <test-name>` option. For Python, select a test module or test case with `python3 -B -m unittest Tests.test_sort_sandbox.SortSandboxIntegrationTests.test_name`. Keep logs and test-owned files in the unique `RUN` directory. Reuse the shared SwiftPM cache across runs; do not duplicate it for every test command.

Review builds are for isolated visual checks only. If requested, use the existing builder's default review mode and launch only with `--downloads-test-mode`. Do not use a normal production-mode launch during development.

## Release

Release work starts only after separate user permission. Then, and only then:

1. Select a monotonically increasing build number and create one candidate in a new `Tests/DownloadsSandbox` directory using `Scripts/build-installable-review-app.sh` with `SILOWELL_BUILD_MODE=production`.
2. Verify metadata, arm64 architecture, resources, Engine modules, absence of review markers/bytecode, and the signature.
3. Run complete Swift and Python suites and inspect the release diff.
4. Arrange manual UI testing and a verified rollback copy before any installation. Installation, commit, and push each require their own authorization.

The existing bundle script remains the single packaging implementation. Review remains its default mode; production mode is explicit. Do not add a second release pipeline or run production launch diagnostics on real user data.

## Disk and retained data

- Store reusable development SwiftPM artifacts in the stable `Tests/DownloadsSandbox/BuildCache/SwiftPM` tree.
- Store each test run's temporary files and logs in a unique `Tests/DownloadsSandbox/TestRuns` child.
- Release candidates keep their own `Build` output beside the candidate so they are self-contained and auditable.
- Never delete caches, fixtures, reports, builds, rollback copies, backups, or ambiguous files as part of development. Cleanup requires a separate scoped request.
- Prefer retaining small test logs and summaries over copying full build trees. Periodically inspect sizes without treating age or location in the sandbox as proof that data is disposable.

## Git checkpoints

Keep related fixes together and independent work separate. Before a proposed checkpoint, verify branch, HEAD, full diff, tests, and staged file list. Do not commit or push automatically; both require separate permission.
