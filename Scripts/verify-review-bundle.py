"""Read-only verification of a review bundle. Does not use Launch Services or start GUI."""
import argparse
import hashlib
import json
from pathlib import Path
import plistlib
import stat
import subprocess


def verify(app, version, build):
    app = Path(app)
    info = plistlib.loads((app / 'Contents/Info.plist').read_bytes())
    expected = {'CFBundleIdentifier': 'com.silowell.app', 'CFBundleExecutable': 'SiloWell',
                'CFBundlePackageType': 'APPL', 'CFBundleIconFile': 'AppIcon',
                'CFBundleShortVersionString': version, 'CFBundleVersion': build,
                'SiloWellReviewBuild': True}
    for key, value in expected.items():
        if info.get(key) != value:
            raise ValueError(f'{key}: expected {value!r}, got {info.get(key)!r}')
    executable = app / 'Contents/MacOS/SiloWell'
    metadata = executable.lstat()
    if not stat.S_ISREG(metadata.st_mode) or stat.S_IMODE(metadata.st_mode) != 0o755:
        raise ValueError('Executable must be a regular file with mode 755')
    architecture = subprocess.check_output(['lipo', '-archs', str(executable)], text=True).strip()
    if architecture != 'arm64':
        raise ValueError(f'Unexpected architecture: {architecture}')
    dependencies = subprocess.check_output(['otool', '-L', str(executable)], text=True)
    resources = app / 'Contents/Resources'
    expected_engine = {name + '.py' for name in ('sort', 'rename_journal', 'safe_rename', 'independent_history',
                       'operation_lock', 'metadata_reader', 'download_origin', 'filename_analyzer', 'name_generator', 'rename_policy')}
    if {p.name for p in (resources / 'Engine').glob('*.py')} != expected_engine:
        raise ValueError('The ten Engine modules must be present')
    swift_resources = resources / 'SiloWell_SiloWellApp.bundle/Contents/Resources'
    categories = json.loads((swift_resources / 'managed_categories.json').read_text())
    if len(categories) != 9 or len(set(categories)) != 9:
        raise ValueError('Expected nine unique categories')
    for root in (resources, swift_resources):
        for language in ('ru', 'en'):
            if not (root / f'{language}.lproj/Localizable.strings').is_file():
                raise ValueError(f'Missing localization: {root}/{language}')
    approved_icon = '84be44dcc968f852f9f405f5a81af33050096ef74ca166c5edea77205430d363'
    for root in (resources, swift_resources):
        if hashlib.sha256((root / 'AppIcon.icns').read_bytes()).hexdigest() != approved_icon:
            raise ValueError(f'Icon B mismatch: {root}')
    for path in app.rglob('*'):
        if path.is_symlink() or path.name == '__pycache__' or path.suffix == '.pyc':
            raise ValueError(f'Unexpected symlink or Python bytecode: {path}')
    subprocess.run(['plutil', '-lint', str(app / 'Contents/Info.plist')], check=True, capture_output=True)
    subprocess.run(['codesign', '--verify', '--deep', '--strict', str(app)], check=True, capture_output=True)
    return {'app': str(app), 'version': version, 'build': build, 'architecture': architecture,
            'executableMode': '755', 'engineModules': len(expected_engine), 'categories': len(categories),
            'iconSHA256': approved_icon, 'signatureVerified': True, 'dependencies': dependencies,
            'guiLaunched': False}


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('app')
    parser.add_argument('--version', required=True)
    parser.add_argument('--build', required=True)
    args = parser.parse_args()
    print(json.dumps(verify(args.app, args.version, args.build), ensure_ascii=False, indent=2))
