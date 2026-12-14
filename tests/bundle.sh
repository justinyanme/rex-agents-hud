#!/usr/bin/env bash
set -euo pipefail

app="${1:-hud/RexAgentsHUD.app}"
resources="$app/Contents/Resources"
codesign --verify --deep --strict "$app"
for arch in arm64 x86_64; do
  lipo "$app/Contents/MacOS/RexAgentsHUD" -verify_arch "$arch"
done
cmp LICENSE "$resources/LICENSE"
cmp hud/ThirdPartyNOTICES.txt "$resources/ThirdPartyNOTICES.txt"
cmp hud/index.html "$resources/index.html"
icon_name=$(plutil -extract CFBundleIconFile raw -o - "$app/Contents/Info.plist")
test -s "$resources/$icon_name.icns"
