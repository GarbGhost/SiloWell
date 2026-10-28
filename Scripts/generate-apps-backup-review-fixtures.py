#!/usr/bin/env python3
"""Create backup comparison examples using only existing synthetic Apps fixtures."""
import json
import plistlib
import unicodedata
from pathlib import Path

PROJECT = Path(__file__).resolve().parents[1]
SANDBOX = PROJECT / 'Tests/DownloadsSandbox'
SOURCE = SANDBOX / 'AppsInventoryReview/Fixtures'
OUTPUT = SANDBOX / 'AppsBackupRestoreReview/Fixtures'


def contained(path):
    if path.resolve() != path.absolute() or SANDBOX.resolve() not in path.resolve().parents:
        raise SystemExit(f'Refusing unsafe fixture path: {path}')
    return path


def main():
    contained(SOURCE)
    contained(OUTPUT).mkdir(parents=True, exist_ok=True)
    entries = []
    apps = list(SOURCE.glob('*.app')) + list((SOURCE / 'Utilities').glob('*.app'))
    for app in apps:
        if app.is_symlink():
            continue
        info = contained(app / 'Contents/Info.plist')
        if not info.is_file():
            continue
        try:
            data = plistlib.loads(info.read_bytes())
        except (plistlib.InvalidFileException, ValueError):
            continue
        if not isinstance(data.get('CFBundleIdentifier'), str):
            continue
        entries.append({
            'name': unicodedata.normalize('NFC', data.get('CFBundleDisplayName', data.get('CFBundleName', app.stem))),
            'bundleIdentifier': data['CFBundleIdentifier'],
            'version': data.get('CFBundleShortVersionString', data.get('CFBundleVersion', '—')),
        })
    if len(entries) != 10:
        raise SystemExit('Expected the existing ten synthetic Apps inventory fixtures')
    comparison = [dict(entry) for entry in entries]
    for entry in comparison:
        if entry['bundleIdentifier'] == 'test.silowell.notes':
            entry['version'] = '0.5'
    comparison += [
        {'name': 'Отсутствующее приложение 🚀', 'bundleIdentifier': 'test.silowell.missing', 'version': '1'},
        {'name': 'Café Atelier', 'version': '1'},
    ]
    examples = {
        'Synthetic-Apps-Backup.json': entries,
        'Synthetic-Comparison.json': comparison,
        'Empty-Apps-Backup.json': [],
    }
    for name, applications in examples.items():
        path = contained(OUTPUT / name)
        payload = {'schemaVersion': 1, 'createdAt': '2026-10-28T00:00:00Z',
                   'applications': sorted(applications, key=lambda x: (x['name'], x.get('bundleIdentifier', ''), x['version']))}
        # Never replace a reviewer's existing file.
        with path.open('x', encoding='utf-8') as stream:
            json.dump(payload, stream, ensure_ascii=False, indent=2, sort_keys=True)
            stream.write('\n')
        print(path)


if __name__ == '__main__':
    main()
