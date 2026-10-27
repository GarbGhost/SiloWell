#!/opt/homebrew/bin/python3.12
"""Read a small, allowlisted set of file metadata through ExifTool."""

from pathlib import Path
import os
import json
import shutil
import subprocess

HOME = Path.home()
LAB = Path(os.environ.get("SMART_DOWNLOADS_DATA", HOME / ".local/share/smart-downloads"))
INPUT = Path(os.environ.get("SMART_DOWNLOADS_DOWNLOADS", HOME / "Downloads"))
EXIFTOOL = shutil.which("exiftool") or (
    "/opt/homebrew/bin/exiftool"
    if Path("/opt/homebrew/bin/exiftool").is_file()
    else None
)
FIELDS = [
    "Title", "Subject", "Description", "Artist", "Author", "Creator", "Album",
    "Track", "DateTimeOriginal", "CreateDate", "MediaCreateDate",
]


def read_metadata(file):
    if EXIFTOOL is None:
        return {}
    try:
        result = subprocess.run(
            [EXIFTOOL, "-json", "-s", *[f"-{field}" for field in FIELDS], str(file)],
            capture_output=True, text=True, check=False, timeout=30,
        )
    except (OSError, subprocess.TimeoutExpired, UnicodeError):
        return {}
    if result.returncode != 0:
        return {}
    try:
        payload = json.loads(result.stdout)
    except (ValueError, TypeError):
        return {}
    if not isinstance(payload, list) or len(payload) != 1 or not isinstance(payload[0], dict):
        return {}
    data = payload[0]
    cleaned = {}
    for field in FIELDS:
        value = data.get(field)
        # ExifTool can return arrays/objects for malformed or unexpected data.
        # Those are not reliable naming metadata and must never be stringified.
        if not isinstance(value, str):
            continue
        value = value.strip()
        if not value or value.startswith("0000:00:00"):
            continue
        cleaned[field] = value
    return cleaned


def main():
    if not INPUT.is_dir():
        raise SystemExit(f"Папка Downloads не найдена: {INPUT}")
    for file in sorted(INPUT.iterdir()):
        if not file.is_file() or file.is_symlink():
            continue
        print(f"\nФайл: {file.name}")
        metadata = read_metadata(file)
        if metadata:
            for key, value in metadata.items():
                print(f"  {key}: {value}")
        else:
            print("  Полезные метаданные отсутствуют")


if __name__ == "__main__":
    main()
