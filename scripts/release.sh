#!/usr/bin/env bash
# Build, sign, notarize and publish a Rex Agents HUD release from this Mac.
#
#   scripts/release.sh 1.2.3            # full release: tag + GitHub Release
#   scripts/release.sh 1.2.3 --dry-run  # build, sign, notarize, verify; publish nothing
#
# Needs the Developer ID Application certificate in the login keychain and an App Store
# Connect API key for notarytool, supplied as ASC_KEY_ID, ASC_ISSUER_ID and ASC_KEY_PATH in
# the environment or in a gitignored .env at the repository root (see .env.example).
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

APP="hud/RexAgentsHUD.app"
SIGN_IDENTITY="${SIGN_IDENTITY:-Developer ID Application: Zhe Yan (V88UWDRASU)}"

die() { echo "error: $*" >&2; exit 1; }

VERSION=""
DRY_RUN=false
for arg in "$@"; do
  case "$arg" in
    --dry-run) DRY_RUN=true ;;
    -*) die "unknown option $arg" ;;
    *) VERSION="$arg" ;;
  esac
done
[[ "$VERSION" =~ ^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ ]] \
  || die "usage: scripts/release.sh <MAJOR.MINOR.PATCH> [--dry-run]"
TAG="v$VERSION"

if [ -f .env ]; then
  set -a
  # shellcheck disable=SC1091
  source .env
  set +a
fi
for key in ASC_KEY_ID ASC_ISSUER_ID ASC_KEY_PATH; do
  [ -n "${!key:-}" ] || die "$key is not set (environment or .env)"
done
ASC_KEY_PATH="${ASC_KEY_PATH/#\~/$HOME}"
[ -f "$ASC_KEY_PATH" ] || die "ASC_KEY_PATH does not exist: $ASC_KEY_PATH"
security find-identity -v -p codesigning | grep -qF "\"$SIGN_IDENTITY\"" \
  || die "signing identity not found in keychain: $SIGN_IDENTITY"

if [ "$DRY_RUN" = false ]; then
  command -v gh >/dev/null || die "gh CLI is required to publish"
  [ -z "$(git status --porcelain)" ] || die "working tree is not clean"
  [ "$(git rev-parse --abbrev-ref HEAD)" = "main" ] || die "release from main"
  git fetch --quiet --tags origin
  [ "$(git rev-parse HEAD)" = "$(git rev-parse origin/main)" ] \
    || die "HEAD must equal origin/main; push or pull first"
  ! git rev-parse -q --verify "refs/tags/$TAG" >/dev/null || die "tag $TAG already exists"
fi

echo "==> Tests"
luajit tests/agent_list.lua
luajit tests/init.lua

echo "==> Build and sign $TAG"
./hud/build.sh --universal --version "$VERSION" --sign "$SIGN_IDENTITY"
./tests/bundle.sh

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

echo "==> Notarize (usually a few minutes)"
ditto -c -k --keepParent "$APP" "$WORK/submit.zip"
# notarytool exits 0 after any verdict, so the status must be checked explicitly.
xcrun notarytool submit "$WORK/submit.zip" \
  --key "$ASC_KEY_PATH" --key-id "$ASC_KEY_ID" --issuer "$ASC_ISSUER_ID" \
  --wait --output-format json >"$WORK/notary.json"
STATUS="$(plutil -extract status raw -o - "$WORK/notary.json")"
if [ "$STATUS" != "Accepted" ]; then
  ID="$(plutil -extract id raw -o - "$WORK/notary.json" 2>/dev/null || echo '<id>')"
  die "notarization returned '$STATUS'. Details: xcrun notarytool log $ID --key \"$ASC_KEY_PATH\" --key-id $ASC_KEY_ID --issuer $ASC_ISSUER_ID"
fi
xcrun stapler staple "$APP"

echo "==> Verify Gatekeeper acceptance"
xcrun stapler validate "$APP"
spctl --assess --type execute --verbose=2 "$APP"
./tests/bundle.sh

echo "==> Package"
mkdir -p dist
ARCHIVE="dist/RexAgentsHUD-$TAG-macos.zip"
rm -f "$ARCHIVE" "$ARCHIVE.sha256"
ditto -c -k --sequesterRsrc --keepParent "$APP" "$ARCHIVE"
(cd dist && shasum -a 256 "$(basename "$ARCHIVE")" >"$(basename "$ARCHIVE").sha256")

if [ "$DRY_RUN" = true ]; then
  echo "Dry run complete: $ARCHIVE (nothing published)"
  exit 0
fi

echo "==> Publish $TAG"
git tag -a "$TAG" -m "Rex Agents HUD $TAG"
git push origin "$TAG"
gh release create "$TAG" --verify-tag "$ARCHIVE" "$ARCHIVE.sha256" \
  --title "Rex Agents HUD $TAG" --generate-notes
echo "Released $TAG"
