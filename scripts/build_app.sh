#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
CONFIG="${1:-release}"
APP_NAME="WeSnap"
OUT_APP="$REPO_ROOT/dist/$APP_NAME.app"

echo "[1/3] Building $APP_NAME ($CONFIG)..."
swift build --package-path "$REPO_ROOT" -c "$CONFIG"
BIN_DIR="$(swift build --package-path "$REPO_ROOT" -c "$CONFIG" --show-bin-path)"
BIN_PATH="$BIN_DIR/$APP_NAME"

echo "[2/3] Assembling $OUT_APP..."
rm -rf "$OUT_APP"
mkdir -p "$OUT_APP/Contents/MacOS" "$OUT_APP/Contents/Resources/Models"
cp "$BIN_PATH" "$OUT_APP/Contents/MacOS/$APP_NAME"

if [[ -d "$REPO_ROOT/Resources/Models" ]]; then
  cp -R "$REPO_ROOT/Resources/Models/"* "$OUT_APP/Contents/Resources/Models/" 2>/dev/null || true
fi

cat > "$OUT_APP/Contents/Info.plist" << 'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleExecutable</key>
    <string>WeSnap</string>
    <key>CFBundleIdentifier</key>
    <string>com.moooyo.wesnap</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>WeSnap</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>0.1.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>15.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSScreenCaptureUsageDescription</key>
    <string>WeSnap needs Screen Recording permission to capture screenshots, detect windows, and perform offline OCR and privacy redaction.</string>
</dict>
</plist>
PLIST

echo "[3/3] Ad-hoc codesigning $OUT_APP..."
codesign --force --deep --sign - "$OUT_APP"
echo "Built $OUT_APP ($(du -sh "$OUT_APP" | awk '{print $1}'))"
