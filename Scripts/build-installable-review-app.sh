#!/bin/zsh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
SANDBOX="$ROOT/Tests/DownloadsSandbox"
REVIEW="${SILOWELL_REVIEW_DIRECTORY:-$SANDBOX/SiloWellReleaseReview}"
case "$REVIEW" in
  "$SANDBOX"/*) ;;
  *) print -u2 "Refusing to build outside DownloadsSandbox: $REVIEW"; exit 2 ;;
esac
APP="$REVIEW/SiloWell.app"
BUILD="$REVIEW/Build"
SCRATCH="$BUILD/SwiftPM"
CACHE="$BUILD/Cache"
CONFIG="$BUILD/Config"
SECURITY="$BUILD/Security"
: "${SILOWELL_VERSION:?Set SILOWELL_VERSION explicitly (for example 1.0.10)}"
: "${SILOWELL_BUILD_NUMBER:?Set SILOWELL_BUILD_NUMBER explicitly (a positive integer)}"
VERSION="$SILOWELL_VERSION"
BUILD_NUMBER="$SILOWELL_BUILD_NUMBER"
CONFIGURATION="${SILOWELL_CONFIGURATION:-release}"
DISPLAY_NAME="${SILOWELL_DISPLAY_NAME:-SiloWell}"
SYNTHETIC_APPS_REVIEW="${SILOWELL_APPS_SYNTHETIC_REVIEW:-0}"
SKIP_LAUNCH_DIAGNOSTICS="${SILOWELL_SKIP_LAUNCH_DIAGNOSTICS:-0}"
if [[ "$CONFIGURATION" != "release" && "$CONFIGURATION" != "debug" ]]; then
  print -u2 "Invalid SILOWELL_CONFIGURATION '$CONFIGURATION'; expected debug or release"
  exit 2
fi
if [[ "$SKIP_LAUNCH_DIAGNOSTICS" != "0" && "$SKIP_LAUNCH_DIAGNOSTICS" != "1" ]]; then
  print -u2 "Invalid SILOWELL_SKIP_LAUNCH_DIAGNOSTICS '$SKIP_LAUNCH_DIAGNOSTICS'; expected 0 or 1"
  exit 2
fi
if [[ ! "$VERSION" =~ '^[0-9]+\.[0-9]+\.[0-9]+$' ]]; then
  print -u2 "Invalid SILOWELL_VERSION '$VERSION'; expected numeric MAJOR.MINOR.PATCH"
  exit 2
fi
if [[ ! "$BUILD_NUMBER" =~ '^[1-9][0-9]*$' ]]; then
  print -u2 "Invalid SILOWELL_BUILD_NUMBER '$BUILD_NUMBER'; expected a positive integer"
  exit 2
fi
STABLE_ICON_ICNS="$ROOT/App/Sources/SiloWellApp/Resources/AppIcon.icns"
ICON_ICNS="${SILOWELL_ICON_ICNS:-$STABLE_ICON_ICNS}"

if [[ -e "$APP" ]]; then
  print -u2 "Refusing to replace existing staging app: $APP"
  exit 2
fi

mkdir -p "$BUILD" "$BUILD/Temp" "$CACHE" "$CONFIG" "$SECURITY"
export TMPDIR="$BUILD/Temp"
export SWIFTPM_MODULECACHE_OVERRIDE="$BUILD/ModuleCache"
export CLANG_MODULE_CACHE_PATH="$BUILD/ClangModuleCache"

swift build \
  --package-path "$ROOT/App" \
  --scratch-path "$SCRATCH" \
  --cache-path "$CACHE" \
  --config-path "$CONFIG" \
  --security-path "$SECURITY" \
  --triple arm64-apple-macosx13.0 \
  --configuration "$CONFIGURATION" \
  --product SiloWell

BIN_DIR="$(swift build --package-path "$ROOT/App" --scratch-path "$SCRATCH" --cache-path "$CACHE" --config-path "$CONFIG" --security-path "$SECURITY" --triple arm64-apple-macosx13.0 --configuration "$CONFIGURATION" --show-bin-path)"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/Engine"
cp "$BIN_DIR/SiloWell" "$APP/Contents/MacOS/SiloWell"
ditto "$BIN_DIR/SiloWell_SiloWellApp.bundle" "$APP/Contents/Resources/SiloWell_SiloWellApp.bundle"
cp "$ROOT"/Engine/*.py "$APP/Contents/Resources/Engine/"
cp -R "$ROOT/App/Sources/SiloWellApp/Resources/en.lproj" "$APP/Contents/Resources/en.lproj"
cp -R "$ROOT/App/Sources/SiloWellApp/Resources/ru.lproj" "$APP/Contents/Resources/ru.lproj"
if [[ "$ICON_ICNS" == "$STABLE_ICON_ICNS" ]]; then
  if [[ ! -f "$STABLE_ICON_ICNS" ]]; then
    print -u2 "Missing approved stable app icon: $STABLE_ICON_ICNS"
    exit 2
  fi
elif [[ ! -f "$ICON_ICNS" || "$ICON_ICNS" != "$SANDBOX"/* ]]; then
  print -u2 "Refusing custom icon outside DownloadsSandbox or missing icon: $ICON_ICNS"
  exit 2
fi
cp "$ICON_ICNS" "$APP/Contents/Resources/AppIcon.icns"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key><string>ru</string>
  <key>CFBundleLocalizations</key><array><string>en</string><string>ru</string></array>
  <key>CFBundleExecutable</key><string>SiloWell</string>
  <key>CFBundleIdentifier</key><string>com.silowell.app</string>
  <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
  <key>CFBundleName</key><string>$DISPLAY_NAME</string>
  <key>CFBundleDisplayName</key><string>$DISPLAY_NAME</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$BUILD_NUMBER</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>LSUIElement</key><true/>
  <key>SiloWellReviewBuild</key><true/>
  <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST

chmod 755 "$APP/Contents/MacOS/SiloWell"
if [[ "$SYNTHETIC_APPS_REVIEW" == "1" ]]; then
  /usr/libexec/PlistBuddy -c 'Add :SiloWellAppsSyntheticReview bool true' "$APP/Contents/Info.plist"
fi
plutil -lint "$APP/Contents/Info.plist"
codesign --force --deep --sign - --timestamp=none "$APP"
codesign --verify --deep --strict "$APP"
PYTHONDONTWRITEBYTECODE=1 python3 -B "$ROOT/Scripts/verify-review-bundle.py" "$APP" --version "$VERSION" --build "$BUILD_NUMBER" > "$BUILD/bundle-verification.json"
DIAGNOSTIC_ARGS=(--diagnose-launch --downloads-test-mode)
if [[ "$SYNTHETIC_APPS_REVIEW" == "1" ]]; then
  DIAGNOSTIC_ARGS+=(--apps-synthetic-review)
fi
if [[ "$SKIP_LAUNCH_DIAGNOSTICS" == "1" ]]; then
  print "Skipped executable launch diagnostics by request."
else
  "$APP/Contents/MacOS/SiloWell" "${DIAGNOSTIC_ARGS[@]}" > "$BUILD/launch-diagnostics.json"
fi
print "Built and verified: $APP"
