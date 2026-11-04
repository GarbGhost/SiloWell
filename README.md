# SiloWell

SiloWell is a macOS menu bar app with an on-demand main window for organizing files in Downloads. The menu bar provides the automatic sorting status and toggle, an **Open SiloWell** command, and a safe **Quit SiloWell** command. The **Apps** screen provides a read-only inventory of `.app` bundles found directly in `/Applications`, `/System/Applications`, and `~/Applications`, plus apps directly inside `/System/Applications/Utilities`.

## Project layout

- `App/` — SwiftUI app and app resources
- `App/Sources/SiloWellApp/Features/Downloads/` — Downloads screen
- `App/Sources/SiloWellApp/Features/Apps/` — read-only installed app inventory
- `App/Sources/SiloWellApp/Services/` — app services
- `Engine/` — Python sorter invoked only with explicit sandbox paths from the app
- `Tests/` — isolated Downloads sandbox and Python integration tests
- `docs/` — project notes

The Downloads view lists the top level of `~/Downloads` read-only. Completion monitoring and automatic sorting of new, completed files in the real Downloads folder begin only after the user explicitly enables the live sorting toggle. Files present when monitoring starts are left untouched. Automatic sorting is off by default. Closing the main window keeps SiloWell and its watcher running; quitting SiloWell stops the watcher. The `--downloads-test-mode` launch argument confines file operations and Python temporary files to `Tests/DownloadsSandbox`; Apps inventory in this mode reads only the sandbox's `AppsInventoryReview/Fixtures` directory and never scans installed applications. Watcher settings are process-local and do not access regular user preferences. Login launch is off by default and is registered only after the user enables it from an installed copy in `/Applications`.

Apps is limited to application bundles in those folders. It does not inventory Homebrew command-line formulas, npm tools, or applications outside the listed roots; no installation or removal actions are available.

## Build

The SwiftUI app uses native `MenuBarExtra` and `Window` scenes (macOS 13+) and is a Swift Package in `App/`. It can be built and tested with Swift Package Manager.

## Engine copy

The sorter defaults to the project sandbox. The packaged Python Engine is loaded from `Contents/Resources/Engine`; mutable history and settings remain in `~/Library/Application Support/SiloWell/DownloadsAutomation`. In regular mode, the app passes the configured `~/Downloads` input and support data paths only after the user explicitly enables live sorting; one-file automatic handling is limited to newly completed files. With `--downloads-test-mode`, every file operation uses `Tests/DownloadsSandbox` paths.
