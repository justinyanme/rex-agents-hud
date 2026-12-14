#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SRC="$SCRIPT_DIR/RexAgentsHUD.swift"
OUT="$SCRIPT_DIR/RexAgentsHUD"
HTML="$SCRIPT_DIR/index.html"
APP_NAME="RexAgentsHUD"
APP_BUNDLE="$SCRIPT_DIR/${APP_NAME}.app"
INSTALL_TO_APPLICATIONS=false
UNIVERSAL=false
APP_VERSION="0.1.0"
# "-" is an ad-hoc signature; releases pass a Developer ID identity via --sign.
SIGN_IDENTITY="-"

while [ $# -gt 0 ]; do
  case "$1" in
    --install)
      INSTALL_TO_APPLICATIONS=true
      shift
      ;;
    --universal)
      UNIVERSAL=true
      shift
      ;;
    --version)
      APP_VERSION="${2:?Missing value for --version}"
      shift 2
      ;;
    --sign)
      SIGN_IDENTITY="${2:?Missing value for --sign}"
      shift 2
      ;;
    *)
      echo "Usage: $0 [--install] [--universal] [--version <semver>] [--sign <identity>]" >&2
      exit 1
      ;;
  esac
done

echo "Building ${APP_NAME} (${APP_VERSION})..."
if [ "$UNIVERSAL" = true ]; then
  TMP_BIN_DIR="$(mktemp -d)"
  swiftc \
    -O \
    -swift-version 6 \
    -target arm64-apple-macos13.0 \
    -framework AppKit \
    -framework ApplicationServices \
    -framework Carbon \
    -framework WebKit \
    "$SRC" \
    -o "$TMP_BIN_DIR/${APP_NAME}_arm64"
  swiftc \
    -O \
    -swift-version 6 \
    -target x86_64-apple-macos13.0 \
    -framework AppKit \
    -framework ApplicationServices \
    -framework Carbon \
    -framework WebKit \
    "$SRC" \
    -o "$TMP_BIN_DIR/${APP_NAME}_x86_64"
  lipo -create \
    "$TMP_BIN_DIR/${APP_NAME}_arm64" \
    "$TMP_BIN_DIR/${APP_NAME}_x86_64" \
    -output "$OUT"
  rm -rf "$TMP_BIN_DIR"
else
  swiftc \
    -O \
    -swift-version 6 \
    -framework AppKit \
    -framework ApplicationServices \
    -framework Carbon \
    -framework WebKit \
    "$SRC" \
    -o "$OUT"
fi

echo "Built binary: $OUT"

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

ICONSET_DIR="$TMP_DIR/AppIcon.iconset"
mkdir -p "$ICONSET_DIR"
BASE_PNG="$SCRIPT_DIR/assets/AppIcon.png"

for px in 16 32 128 256 512; do
  sips -z "$px" "$px" "$BASE_PNG" --out "$ICONSET_DIR/icon_${px}x${px}.png" >/dev/null
  px2=$((px * 2))
  sips -z "$px2" "$px2" "$BASE_PNG" --out "$ICONSET_DIR/icon_${px}x${px}@2x.png" >/dev/null
done

rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources"

cp "$OUT" "$APP_BUNDLE/Contents/MacOS/${APP_NAME}"
cp "$HTML" "$APP_BUNDLE/Contents/Resources/index.html"
cp "$SCRIPT_DIR/../LICENSE" "$SCRIPT_DIR/ThirdPartyNOTICES.txt" "$APP_BUNDLE/Contents/Resources/"
iconutil -c icns "$ICONSET_DIR" -o "$APP_BUNDLE/Contents/Resources/AppIcon.icns"

cat > "$APP_BUNDLE/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>en</string>
  <key>CFBundleDisplayName</key>
  <string>Rex Agents HUD</string>
  <key>CFBundleExecutable</key>
  <string>${APP_NAME}</string>
  <key>CFBundleIconFile</key>
  <string>AppIcon</string>
  <key>CFBundleIdentifier</key>
  <string>me.justinyan.rex-agents-hud</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>Rex Agents HUD</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>${APP_VERSION}</string>
  <key>CFBundleVersion</key>
  <string>${APP_VERSION}</string>
  <key>LSMinimumSystemVersion</key>
  <string>13.0</string>
  <key>LSUIElement</key>
  <true/>
  <key>NSHighResolutionCapable</key>
  <true/>
</dict>
</plist>
PLIST

if [ "$SIGN_IDENTITY" = "-" ]; then
  codesign --force --sign - "$APP_BUNDLE" >/dev/null
else
  # Notarization requires the hardened runtime and a secure timestamp.
  codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY" "$APP_BUNDLE"
fi
echo "Built app bundle: $APP_BUNDLE"

if [ "$INSTALL_TO_APPLICATIONS" = true ]; then
  DEST="/Applications/${APP_NAME}.app"
  rm -rf "$DEST"
  cp -R "$APP_BUNDLE" "$DEST"
  echo "Installed: $DEST"
fi
