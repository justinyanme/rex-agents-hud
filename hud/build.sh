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
BASE_PNG="$TMP_DIR/icon_1024.png"

swift - "$BASE_PNG" <<'SWIFT'
import AppKit

let outPath = CommandLine.arguments[1]
let size = NSSize(width: 1024, height: 1024)
let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil,
    pixelsWide: 1024,
    pixelsHigh: 1024,
    bitsPerSample: 8,
    samplesPerPixel: 4,
    hasAlpha: true,
    isPlanar: false,
    colorSpaceName: .deviceRGB,
    bytesPerRow: 0,
    bitsPerPixel: 0
)!

NSGraphicsContext.saveGraphicsState()
let ctx = NSGraphicsContext(bitmapImageRep: rep)!
NSGraphicsContext.current = ctx
let cg = ctx.cgContext

// macOS squircle-like rounded background matching HUD dark teal palette
let inset: CGFloat = 100
let rect = CGRect(x: inset, y: inset, width: size.width - inset * 2, height: size.height - inset * 2)
let radius: CGFloat = 185
let bgPath = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)

let gradient = NSGradient(colors: [
    NSColor(calibratedRed: 0.08, green: 0.14, blue: 0.16, alpha: 1.0),
    NSColor(calibratedRed: 0.05, green: 0.08, blue: 0.10, alpha: 1.0),
])!
gradient.draw(in: bgPath, angle: -90)

// Subtle top highlight border
NSColor(calibratedRed: 0.35, green: 0.85, blue: 0.78, alpha: 0.30).setStroke()
bgPath.lineWidth = 10
bgPath.stroke()

// Centered π glyph
let glyph = "π" as NSString
let font = NSFont.systemFont(ofSize: 540, weight: .semibold)
let attrs: [NSAttributedString.Key: Any] = [
    .font: font,
    .foregroundColor: NSColor(calibratedRed: 0.92, green: 0.96, blue: 0.95, alpha: 1.0),
]
let glyphSize = glyph.size(withAttributes: attrs)
let glyphOrigin = NSPoint(
    x: (size.width - glyphSize.width) / 2.0,
    y: (size.height - glyphSize.height) / 2.0 + 24
)
glyph.draw(at: glyphOrigin, withAttributes: attrs)

// Small teal status dot in upper-right corner of glyph area
let dotRect = CGRect(x: 685, y: 690, width: 76, height: 76)
cg.setFillColor(NSColor(calibratedRed: 0.24, green: 0.88, blue: 0.72, alpha: 1.0).cgColor)
cg.fillEllipse(in: dotRect)

NSGraphicsContext.restoreGraphicsState()

guard let png = rep.representation(using: .png, properties: [:]) else {
    fputs("Failed to encode icon PNG\n", stderr)
    exit(1)
}
try png.write(to: URL(fileURLWithPath: outPath))
SWIFT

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
