"""Read a conservative download URL candidate from macOS origin metadata."""

import os
import plistlib
import re
import shutil
import subprocess
import unicodedata
from pathlib import Path
from urllib.parse import unquote_to_bytes, urlsplit

from filename_analyzer import TECHNICAL_NAMES
from rename_policy import is_rename_allowed

WHERE_FROMS_XATTR = "com.apple.metadata:kMDItemWhereFroms"
_BAD_ESCAPE = re.compile(r"%(?![0-9a-fA-F]{2})")
_ENCODED_SEPARATOR = re.compile(r"%(?:2f|5c)", re.IGNORECASE)
_UNSAFE_FILENAME_CHARS = set('<>:"/\\|?*')


def _decode_url_path(value: str) -> str | None:
    if _BAD_ESCAPE.search(value) or _ENCODED_SEPARATOR.search(value):
        return None
    try:
        decoded = unquote_to_bytes(value).decode("utf-8", errors="strict")
    except (UnicodeDecodeError, UnicodeEncodeError):
        return None
    decoded = unicodedata.normalize("NFC", decoded)
    if "\\" in decoded or any(part in {".", ".."} for part in decoded.split("/")):
        return None
    return decoded


def _safe_basename(url_value: str, expected_extension: str) -> str | None:
    try:
        parsed = urlsplit(url_value)
        # Download origin metadata is only used as a local naming hint.
        if (parsed.scheme.lower() not in {"http", "https"} or not parsed.hostname
                or parsed.username is not None or parsed.password is not None):
            return None
        parsed.port  # validate malformed ports without using the value
    except (TypeError, ValueError):
        return None

    decoded_path = _decode_url_path(parsed.path)
    if not decoded_path or decoded_path.endswith("/"):
        return None
    basename = decoded_path.rsplit("/", 1)[-1]
    if (not basename or basename in {".", ".."} or ".." in basename
            or Path(basename).name != basename
            or Path(basename).suffix.casefold() != expected_extension.casefold()):
        return None
    if any(unicodedata.category(char).startswith("C") for char in basename):
        return None
    if any(char in _UNSAFE_FILENAME_CHARS for char in basename) or basename.endswith((".", " ")):
        return None
    reserved = {"CON", "PRN", "AUX", "NUL", *(f"COM{i}" for i in range(1, 10)), *(f"LPT{i}" for i in range(1, 10))}
    if Path(basename).stem.upper() in reserved:
        return None
    if TECHNICAL_NAMES.fullmatch(Path(basename).stem):
        return None
    return basename


def _where_from_values(file: Path) -> list[str]:
    if not is_rename_allowed(file.suffix):
        return []
    try:
        getxattr = getattr(os, "getxattr", None)
        if getxattr is not None:
            raw = getxattr(file, WHERE_FROMS_XATTR, follow_symlinks=False)
        else:
            xattr = shutil.which("xattr")
            if not xattr:
                return []
            result = subprocess.run(
                [xattr, "-s", "-px", WHERE_FROMS_XATTR, str(file)],
                capture_output=True, text=True, check=False, timeout=3,
            )
            if result.returncode != 0:
                return []
            raw = bytes.fromhex(result.stdout)
        payload = plistlib.loads(raw)
    except (OSError, ValueError, plistlib.InvalidFileException, TypeError, subprocess.TimeoutExpired):
        return []
    if isinstance(payload, str):
        payload = [payload]
    if not isinstance(payload, list) or any(not isinstance(value, str) for value in payload):
        return []
    return list(dict.fromkeys(payload))


def download_origin_basename(file: Path) -> str | None:
    """Return one unambiguous URL path basename matching this file's type."""
    file = Path(file)
    if not is_rename_allowed(file.suffix):
        return None
    candidates = [
        name for value in _where_from_values(file)
        if (name := _safe_basename(value, file.suffix)) is not None
    ]
    if len(candidates) != 1:
        return None
    return candidates[0]
