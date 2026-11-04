# Architecture

- `SiloWellApp` owns one `DownloadsApplicationState` for the process. Its native `MenuBarExtra` and the on-demand `Window` share the same active watcher and status.
- Closing the main window leaves the app and watcher running. Application termination stops the watcher.
- `DownloadsRuntimeContext` selects either the regular Downloads route or, when `--downloads-test-mode` is present, the isolated `Tests/DownloadsSandbox` route before the UI is built.
- In test mode, file listings, Python data, and `TMPDIR` stay under `Tests/DownloadsSandbox`. Watcher settings are process-local through an isolated preference store; the app does not construct a watcher backed by the user's regular preferences.
- In regular mode, `DownloadsDirectory` provides a read-only listing of the top level of `~/Downloads`. The real watcher only starts after the user explicitly enables automatic sorting from the menu or window.
- `SandboxWatcher` detects newly completed regular files, checks that they remain stable, and can launch the one-file sorter.
- `FileReadiness` rejects hidden files, temporary download extensions, symbolic links, and files whose content or identity changes while being observed.
- `Engine/sort.py` defaults to the test sandbox. The app passes sandbox paths explicitly for preview, batch sort, one-file sort, and Undo.
- Sorting operations are journaled and Undo verifies the recorded digest before restoring a file.
- The menu does not provide an "Open Downloads" action, so test mode cannot accidentally open the real folder.

Login launch uses `SMAppService.mainApp`, reflects the system registration status, and is off until the user explicitly enables it. Registration is available only from the installed `/Applications/SiloWell.app`; `--downloads-test-mode` and staging builds cannot register. The bundle ID is `com.silowell.app`; `UserDefaultsMigration` reads the previous `com.tactra.app` defaults domain before settings initialize. The active data path is `Application Support/SiloWell`; the old Tactra path is consulted only by the explicit guarded migration flow and is never a regular-launch fallback.
