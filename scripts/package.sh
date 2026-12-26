#!/bin/bash
# Builds Moss.app and Moss.zip in dist/. Run on a Mac from the repository root:
#   scripts/package.sh
# The app is ad-hoc signed, not notarized: on another Mac the first launch
# needs System Settings > Privacy & Security > Open Anyway.
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="${MOSS_VERSION:-1.0}"
BUILD="$(git rev-list --count HEAD 2>/dev/null || echo 1)"

# Universal (Apple silicon + Intel) needs full Xcode; with only the Command
# Line Tools, fall back to this Mac's own architecture.
ARCHS=(--arch arm64 --arch x86_64)
if ! swift build -c release "${ARCHS[@]}"; then
    echo "Universal build failed; building for this Mac's architecture only." >&2
    ARCHS=()
    swift build -c release
fi
BIN="$(swift build -c release ${ARCHS[@]+"${ARCHS[@]}"} --show-bin-path)/Moss"

APP="dist/Moss.app"
rm -rf dist
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Moss"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>Moss</string>
    <key>CFBundleDisplayName</key><string>Moss</string>
    <key>CFBundleExecutable</key><string>Moss</string>
    <key>CFBundleIdentifier</key><string>com.gommit.moss</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>${VERSION}</string>
    <key>CFBundleVersion</key><string>${BUILD}</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>LSApplicationCategoryType</key><string>public.app-category.music</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSPrincipalClass</key><string>NSApplication</string>
</dict>
</plist>
PLIST

codesign --force --sign - "$APP"
codesign --verify --strict "$APP"
ditto -c -k --keepParent "$APP" dist/Moss.zip

echo "Built $APP ($(lipo -archs "$APP/Contents/MacOS/Moss"))"
echo "Send dist/Moss.zip"
