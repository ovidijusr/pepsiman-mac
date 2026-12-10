#!/usr/bin/env bash
# Package, Developer ID sign, notarize, staple, and zip Pepsiman.app
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VERSION="${1:-1.0.0}"
APP_NAME="Pepsiman"
BUNDLE_ID="lt.ovi.pepsiman"
IDENTITY="Developer ID Application: Ovidijus Reipsleger (4769F9TNB7)"
NOTARY_PROFILE="mx-gestures"

DIST="$ROOT/dist"
APP="$DIST/$APP_NAME.app"
BIN="$ROOT/.build/release/PepsiApp"

if [ ! -x "$BIN" ]; then
  echo "Building release binary..."
  "$ROOT/scripts/build-lock.sh" swift build -c release --package-path "$ROOT"
fi

rm -rf "$APP" "$DIST/$APP_NAME-v$VERSION-macos-arm64.app.zip"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/assets"

cp "$BIN" "$APP/Contents/MacOS/$APP_NAME"
cp -R "$ROOT/assets/"* "$APP/Contents/Resources/assets/"

# Build AppIcon.icns from bluepepsi.ico using macOS built-in sips
ICONSET="/tmp/PepsimanAppIcon.iconset"
BASE_PNG="/tmp/PepsimanBaseIcon.png"
rm -rf "$ICONSET" "$BASE_PNG"
mkdir -p "$ICONSET"
sips -s format png "$ROOT/assets/bluepepsi.ico" --out "$BASE_PNG" >/dev/null
for s in 16 32 64 128 256 512 1024; do
  sips -z "$s" "$s" "$BASE_PNG" --out "$ICONSET/icon_${s}x${s}.png" >/dev/null
done
for s in 16 32 128 256 512; do
  s2=$((s * 2))
  sips -z "$s2" "$s2" "$BASE_PNG" --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"
rm -rf "$ICONSET" "$BASE_PNG"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleExecutable</key>
    <string>$APP_NAME</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>$BUNDLE_ID</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>Pepsiman New Blue Model</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>$VERSION</string>
    <key>CFBundleVersion</key>
    <string>$VERSION</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
</dict>
</plist>
PLIST

echo "=== Signing $APP ==="
codesign --force --options runtime --timestamp --sign "$IDENTITY" "$APP"
codesign --verify --deep --strict "$APP"

echo "=== Notarizing (profile: $NOTARY_PROFILE) ==="
NOTARY_ZIP="/tmp/Pepsiman-notary.zip"
rm -f "$NOTARY_ZIP"
ditto -c -k --keepParent "$APP" "$NOTARY_ZIP"
xcrun notarytool submit "$NOTARY_ZIP" --keychain-profile "$NOTARY_PROFILE" --wait
rm -f "$NOTARY_ZIP"

echo "=== Stapling & Gatekeeper check ==="
xcrun stapler staple "$APP"
spctl -a -vv "$APP"

OUT_ZIP="$DIST/$APP_NAME-v$VERSION-macos-arm64.app.zip"
ditto -c -k --keepParent "$APP" "$OUT_ZIP"
shasum -a 256 "$OUT_ZIP"
echo "RELEASE_APP_READY: $OUT_ZIP"
