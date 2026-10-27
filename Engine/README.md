# Sorting engine

`sort.py` previews, applies, and undoes sorting operations. By default it reads and writes only `Tests/DownloadsSandbox`; the app additionally supplies explicit sandbox input and data paths for every call.

The SwiftUI Downloads listing remains read-only for `~/Downloads`. In regular mode, the explicitly enabled watcher monitors the configured Downloads root and sends only new completed files to the sorter. Files present when the watcher starts are excluded. Automatic sorting is disabled at startup. With `--downloads-test-mode`, the watcher and sorter use only `Tests/DownloadsSandbox`.

The append-only journal is stored in the selected data directory. Undo verifies the journal entry and file digest before restoring a file. Temporary download suffixes are ignored, and one-file sorting checks the file identity and stability before moving it.
