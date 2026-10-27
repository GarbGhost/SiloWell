#!/opt/homebrew/bin/python3.12

from pathlib import Path
import os
from datetime import datetime
import re
import unicodedata

from metadata_reader import read_metadata
from rename_policy import AUDIO, DOCUMENTS, IMAGES, VIDEOS

HOME = Path.home()
LAB = Path(os.environ.get("SMART_DOWNLOADS_DATA", HOME / ".local/share/smart-downloads"))
INPUT = Path(os.environ.get("SMART_DOWNLOADS_DOWNLOADS", HOME / "Downloads"))

def safe_name(value):
    if not isinstance(value, str):
        return ""
    value = unicodedata.normalize("NFC", value)
    value = "".join(
        " " if unicodedata.category(char).startswith("C") else char
        for char in value
    )
    value = re.sub(r'[<>:"/\\|?*]', " ", value)
    value = re.sub(r"\s+", " ", value).strip(" .")
    return value[:160]


def date_from_metadata(metadata):
    for key in ("DateTimeOriginal", "CreateDate"):
        value = metadata.get(key)

        if not isinstance(value, str):
            continue

        match = re.match(
            r"(\d{4}):(\d{2}):(\d{2}) (\d{2}):(\d{2})",
            value
        )

        if match and match.group(1) != "0000":
            try:
                dt = datetime.strptime(
                    ":".join(match.groups()[:3]) + " " +
                    ":".join(match.groups()[3:]),
                    "%Y:%m:%d %H:%M"
                )
                return dt.strftime("%Y-%m-%d_%H-%M")
            except ValueError:
                pass

    return None


def suggest_name(file, metadata):
    if not isinstance(metadata, dict):
        return None
    ext = file.suffix.lower()

    if ext in AUDIO:
        title = metadata.get("Title")
        artist = metadata.get("Artist")

        if isinstance(title, str) and isinstance(artist, str):
            name = safe_name(f"{artist} - {title}")
            if name:
                return name + file.suffix

    if ext in IMAGES:
        date = date_from_metadata(metadata)
        if date:
            return date + file.suffix

    if ext in DOCUMENTS | VIDEOS:
        for title in (
            metadata.get("Title"),
            metadata.get("Subject") if ext == ".pdf" else None,
        ):
            if isinstance(title, str):
                name = safe_name(title)
                if name:
                    return name + file.suffix

    return None


def main():
    for file in sorted(INPUT.iterdir()):
        if not file.is_file() or file.is_symlink():
            continue

        metadata = read_metadata(file)
        suggestion = suggest_name(file, metadata)

        print(f"\nФайл: {file.name}")

        if suggestion and suggestion != file.name:
            print(f"Предложение: {suggestion}")
            print("Действие: только предварительный просмотр")
        else:
            print("Предложение: оставить исходное название")


if __name__ == "__main__":
    main()
