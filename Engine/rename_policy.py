"""Extension allowlist for new automatic and manual filename changes."""

from pathlib import Path

DOCUMENTS = frozenset({
    ".pdf", ".doc", ".docx", ".txt", ".rtf", ".pages", ".numbers", ".key",
    ".xls", ".xlsx", ".ppt", ".pptx", ".csv", ".tsv", ".epub", ".md",
    ".odt", ".ods", ".odp", ".webarchive",
})
IMAGES = frozenset({
    ".png", ".jpg", ".jpeg", ".jfif", ".heic", ".heif", ".webp", ".gif",
    ".apng", ".svg", ".svgz", ".tiff", ".tif", ".bmp", ".avif", ".jxl",
    ".dng", ".cr2", ".cr3", ".nef", ".arw", ".raf", ".psd", ".psb", ".ico", ".icns",
})
VIDEOS = frozenset({
    ".mp4", ".mov", ".mkv", ".avi", ".webm", ".m4v", ".mpg", ".mpeg",
    ".mpe", ".wmv", ".flv", ".f4v", ".mts", ".m2ts", ".3gp",
    ".ogv", ".vob", ".mxf", ".asf",
})
AUDIO = frozenset({
    ".mp3", ".wav", ".flac", ".aac", ".m4a", ".ogg", ".opus", ".aiff",
    ".aif", ".wma", ".alac", ".mid", ".midi", ".amr", ".ape",
})

ALLOWED_EXTENSIONS = DOCUMENTS | IMAGES | VIDEOS | AUDIO
EXPLICITLY_DENIED_EXTENSIONS = frozenset({".sh", ".py", ".js", ".swift", ".ts"})


def is_rename_allowed(filename_or_extension: str) -> bool:
    """Gate new name changes by the source file's extension, never its folder."""
    value = filename_or_extension.lower()
    extension = value if value.startswith(".") else Path(value).suffix
    return extension in ALLOWED_EXTENSIONS and extension not in EXPLICITLY_DENIED_EXTENSIONS
