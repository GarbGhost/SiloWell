#!/opt/homebrew/bin/python3.12

from pathlib import Path
import os
import re
import unicodedata

HOME = Path.home()
LAB = Path(os.environ.get("SMART_DOWNLOADS_DATA", HOME / ".local/share/smart-downloads"))
INPUT = Path(os.environ.get("SMART_DOWNLOADS_DOWNLOADS", HOME / "Downloads"))

TECHNICAL_NAMES = re.compile(
    r"^(videoplayback|video|download|recording|clip|file|"
    r"image|img|photo|document|scan|track|audio|"
    r"screenshot|screen_shot|dsc|dscf|dji)"
    r"([\s_.()-]*\d+)*$",
    re.IGNORECASE
)

YOUTUBE_ID = re.compile(r"\s*\[([A-Za-z0-9_-]{11})\]$")


def analyze_filename(file):
    original = file.stem
    normalized = unicodedata.normalize("NFC", original)

    if original != normalized:
        print(f"Нормализованное имя: {normalized}")

    match = YOUTUBE_ID.search(normalized)

    if match:
        print(f"Возможный YouTube ID: {match.group(1)}")
        print(f"Название без ID: {normalized[:match.start()].strip()}")

    clean_name = YOUTUBE_ID.sub("", normalized).strip()

    if TECHNICAL_NAMES.fullmatch(clean_name):
        print("Тип имени: техническое")

    else:
        print("Тип имени: предположительно осмысленное")



if __name__ == "__main__":
    for file in sorted(INPUT.iterdir()):
        if file.is_file() and not file.is_symlink():
            analyze_filename(file)
