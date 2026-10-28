#!/usr/bin/env python3
"""Create deterministic, entirely synthetic .app bundles for Apps test mode."""

from __future__ import annotations

import plistlib
import struct
import zlib
from pathlib import Path


PROJECT_ROOT = Path(__file__).resolve().parents[1]
SANDBOX = PROJECT_ROOT / "Tests" / "DownloadsSandbox" / "AppsInventoryReview"
FIXTURES = SANDBOX / "Fixtures"
EXTERNAL_TARGETS = SANDBOX / "ExternalTargets"


def png(color: tuple[int, int, int], size: int = 16) -> bytes:
    """Return a tiny deterministic RGB PNG; no external artwork or libraries."""
    width = height = size
    row = b"\x00" + bytes(color) * width
    raw = row * height

    def chunk(kind: bytes, data: bytes) -> bytes:
        body = kind + data
        return struct.pack(">I", len(data)) + body + struct.pack(">I", zlib.crc32(body) & 0xFFFFFFFF)

    return (
        b"\x89PNG\r\n\x1a\n"
        + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0))
        + chunk(b"IDAT", zlib.compress(raw, 9))
        + chunk(b"IEND", b"")
    )


def icns(color: tuple[int, int, int]) -> bytes:
    """Wrap a generated 128px PNG in the standard 128px ICNS image chunk."""
    payload = png(color, size=128)
    image_chunk = b"ic07" + struct.pack(">I", len(payload) + 8) + payload
    return b"icns" + struct.pack(">I", len(image_chunk) + 8) + image_chunk


def make_app(
    parent: Path,
    folder_name: str,
    bundle_id: str,
    name: str,
    *,
    short_version: str | None = "1.0",
    build_version: str | None = "1",
    localized: dict[str, str] | None = None,
    color: tuple[int, int, int] = (70, 130, 180),
) -> Path:
    app = parent / folder_name
    if app.is_symlink():
        raise SystemExit(f"Refusing symlinked app bundle: {app}")
    resolved_app = app.resolve(strict=False)
    if SANDBOX.resolve() not in resolved_app.parents:
        raise SystemExit(f"Refusing app bundle outside sandbox: {app}")
    macos = app / "Contents" / "MacOS"
    if macos.is_symlink():
        raise SystemExit(f"Refusing symlinked executable folder: {macos}")
    macos.mkdir(parents=True, exist_ok=True)
    executable = macos / "FixtureStub"
    if executable.is_symlink():
        raise SystemExit(f"Refusing symlinked fixture executable: {executable}")
    executable.write_text("#!/bin/sh\nexit 0\n", encoding="utf-8")
    executable.chmod(0o755)
    resources = app / "Contents" / "Resources"
    resources.mkdir(parents=True, exist_ok=True)
    info: dict[str, str] = {
        "CFBundleIdentifier": bundle_id,
        "CFBundleName": name,
        "CFBundleDisplayName": name,
        "CFBundlePackageType": "APPL",
        "CFBundleExecutable": "FixtureStub",
        "CFBundleIconFile": "AppIcon.icns",
    }
    if short_version is not None:
        info["CFBundleShortVersionString"] = short_version
    if build_version is not None:
        info["CFBundleVersion"] = build_version
    with (app / "Contents" / "Info.plist").open("wb") as stream:
        plistlib.dump(info, stream, sort_keys=True)
    (resources / "AppIcon.png").write_bytes(png(color))
    (resources / "AppIcon.icns").write_bytes(icns(color))
    for language, display_name in (localized or {}).items():
        locale_dir = resources / f"{language}.lproj"
        if locale_dir.is_symlink():
            raise SystemExit(f"Refusing symlinked localization folder: {locale_dir}")
        locale_dir.mkdir(exist_ok=True)
        # Property list format is accepted by NSDictionary(contentsOf:) for .strings.
        with (locale_dir / "InfoPlist.strings").open("wb") as stream:
            plistlib.dump({"CFBundleDisplayName": display_name}, stream, fmt=plistlib.FMT_XML, sort_keys=True)
    return app


def main() -> None:
    resolved_sandbox = SANDBOX.resolve()
    if resolved_sandbox != SANDBOX.absolute():
        raise SystemExit(f"Refusing symlinked fixture sandbox: {SANDBOX}")
    for path in (FIXTURES, EXTERNAL_TARGETS):
        if path.is_symlink():
            raise SystemExit(f"Refusing symlinked generated path: {path}")
        path.mkdir(parents=True, exist_ok=True)

    make_app(FIXTURES, "01 Notes.app", "test.silowell.notes", "Atlas Notes", color=(47, 117, 181))
    make_app(
        FIXTURES, "02 Calendar.app", "test.silowell.calendar", "Calendar Beacon",
        localized={"ru": "Планировщик «Маяк»"}, color=(237, 125, 49),
    )
    make_app(FIXTURES, "03 Café.app", "test.silowell.cafe", "Café Atelier", color=(112, 173, 71))
    make_app(FIXTURES, "04 Sound.app", "test.silowell.sound", "🎧 Sound Garden", color=(165, 85, 190))
    long_name = "Studio " + "Northwind " * 14 + "Archive Manager"
    make_app(FIXTURES, f"05 {long_name}.app", "test.silowell.long-name", long_name,
             short_version="2026.10-beta+build.004", color=(91, 155, 213))
    make_app(FIXTURES, "06 Build Fallback.app", "test.silowell.fallback", "Build Number Fallback",
             short_version=None, build_version="build-042", color=(255, 192, 0))
    make_app(FIXTURES, "07 No Version.app", "test.silowell.no-version", "Versionless Sample",
             short_version=None, build_version=None, color=(128, 128, 128))
    make_app(FIXTURES, "08 Editor Alpha.app", "test.silowell.editor", "Twin Editor",
             short_version="1.9", color=(0, 176, 160))
    make_app(FIXTURES, "09 Editor Beta.app", "test.silowell.editor", "Twin Editor",
             short_version="2.0.1", color=(0, 112, 192))

    nested = FIXTURES / "Utilities"
    nested.mkdir(exist_ok=True)
    make_app(nested, "10 Utility Inspector.app", "test.silowell.utility", "Utility Inspector",
             short_version="3", build_version="300", color=(68, 114, 196))
    (FIXTURES / "Empty Folder").mkdir(exist_ok=True)

    # Invalid metadata bundles exercise diagnostics and are intentionally omitted from results.
    missing = FIXTURES / "98 Missing Info.app" / "Contents"
    missing.mkdir(parents=True, exist_ok=True)
    malformed = FIXTURES / "99 Malformed Info.app" / "Contents"
    malformed.mkdir(parents=True, exist_ok=True)
    (malformed / "Info.plist").write_text("this is not a property list", encoding="utf-8")

    # The target is outside Fixtures but still inside this ignored sandbox; never points at user data.
    target = make_app(EXTERNAL_TARGETS, "Synthetic Link Target.app", "test.silowell.link-target",
                      "Sandbox Link Target", color=(200, 80, 80))
    external_link = FIXTURES / "Linked External.app"
    if external_link.is_symlink():
        if external_link.resolve(strict=False) != target.resolve():
            raise SystemExit(f"Refusing unexpected symlink target: {external_link}")
    elif external_link.exists():
        raise SystemExit(f"Refusing existing non-symlink fixture path: {external_link}")
    else:
        external_link.symlink_to(target, target_is_directory=True)
    utility_loop = nested / "Loop"
    if utility_loop.is_symlink():
        if utility_loop.resolve(strict=False) != nested.resolve():
            raise SystemExit(f"Refusing unexpected symlink target: {utility_loop}")
    elif utility_loop.exists():
        raise SystemExit(f"Refusing existing non-symlink fixture path: {utility_loop}")
    else:
        utility_loop.symlink_to(nested, target_is_directory=True)

    links = [path for path in FIXTURES.rglob("*") if path.is_symlink()]
    for link in links:
        resolved = link.resolve(strict=False)
        if resolved != resolved_sandbox and resolved_sandbox not in resolved.parents:
            raise SystemExit(f"Fixture symlink escaped sandbox: {link} -> {resolved}")

    print(f"Generated 10 valid synthetic apps and 2 invalid metadata bundles in {FIXTURES}")
    print("Valid apps: 9 at fixture root (including 2 duplicate bundle IDs), 1 in Utilities; invalid bundles are skipped.")
    print(f"Synthetic symlinks: {len(links)}; every target resolves within {SANDBOX}")


if __name__ == "__main__":
    main()
