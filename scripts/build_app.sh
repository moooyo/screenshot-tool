#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
CONFIG="${1:-release}"
SIGN_IDENTITY="${SIGN_IDENTITY:-auto}"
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

# SwiftPM stamps LC_BUILD_VERSION.sdk equal to minos (15.0), which forces macOS 26/27
# into legacy macOS 15 compatibility mode and disables native Liquid Glass controls.
# Preserve minos=15.0 while stamping the real compiled SDK version so macOS 26+ enables Liquid Glass.
SDK_VERSION="$(xcrun --show-sdk-version 2>/dev/null || true)"
if [[ -n "$SDK_VERSION" ]] && command -v vtool >/dev/null 2>&1; then
  vtool -set-build-version macos 15.0 "$SDK_VERSION" -replace \
    -output "$OUT_APP/Contents/MacOS/$APP_NAME" \
    "$OUT_APP/Contents/MacOS/$APP_NAME"
fi

if [[ -d "$REPO_ROOT/Resources/Models" ]]; then
  cp -R "$REPO_ROOT/Resources/Models/"* "$OUT_APP/Contents/Resources/Models/" 2>/dev/null || true
fi

if [[ -f "$REPO_ROOT/Resources/AppIcon.icns" ]]; then
  cp "$REPO_ROOT/Resources/AppIcon.icns" "$OUT_APP/Contents/Resources/AppIcon.icns"
fi

# Copy SwiftPM resource bundles so `Bundle.module` also resolves cleanly inside the packaged .app.
for res_bundle in "$BIN_DIR"/*.bundle; do
  if [[ -d "$res_bundle" ]]; then
    cp -R "$res_bundle" "$OUT_APP/Contents/Resources/"
  fi
done

# Copy preview assets directly into Contents/Resources so Bundle.main lookups always succeed.
for asset in redaction-preview@2x.png redaction-preview.json; do
  if [[ -f "$REPO_ROOT/Sources/WeSnapCore/Resources/$asset" ]]; then
    cp "$REPO_ROOT/Sources/WeSnapCore/Resources/$asset" "$OUT_APP/Contents/Resources/$asset"
  fi
done

# Bundle English & Simplified Chinese localization files into standard macOS .lproj directories.
for lang in en zh-Hans; do
  mkdir -p "$OUT_APP/Contents/Resources/${lang}.lproj"
  if [[ -f "$REPO_ROOT/Sources/WeSnapCore/Resources/${lang}.lproj/Localizable.strings" ]]; then
    cp "$REPO_ROOT/Sources/WeSnapCore/Resources/${lang}.lproj/Localizable.strings" \
       "$OUT_APP/Contents/Resources/${lang}.lproj/Localizable.strings"
  fi
  if [[ -f "$REPO_ROOT/Resources/Localization/${lang}.lproj/InfoPlist.strings" ]]; then
    cp "$REPO_ROOT/Resources/Localization/${lang}.lproj/InfoPlist.strings" \
       "$OUT_APP/Contents/Resources/${lang}.lproj/InfoPlist.strings"
  fi
done

cat > "$OUT_APP/Contents/Info.plist" << 'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleLocalizations</key>
    <array>
        <string>en</string>
        <string>zh-Hans</string>
    </array>
    <key>CFBundleExecutable</key>
    <string>WeSnap</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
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

# Prefer a real local signing identity so macOS TCC Screen Recording permissions survive rebuilds.
if [[ "$SIGN_IDENTITY" == "auto" ]]; then
  RESOLVED_IDENTITY="$(
    security find-identity -v -p codesigning 2>/dev/null \
      | awk -F'"' '/Developer ID Application:|Apple Development:/ {print $2; exit}'
  )"
  if [[ -n "$RESOLVED_IDENTITY" ]]; then
    SIGN_IDENTITY="$RESOLVED_IDENTITY"
  else
    SIGN_IDENTITY="-"
  fi
fi

echo "[3/3] Codesigning $OUT_APP with identity: $SIGN_IDENTITY..."
codesign --force --deep --sign "$SIGN_IDENTITY" "$OUT_APP"
echo "Built $OUT_APP ($(du -sh "$OUT_APP" | awk '{print $1}'))"
