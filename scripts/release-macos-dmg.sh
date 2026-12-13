#!/usr/bin/env bash
# Build, sign, package, and optionally notarize a macOS DMG for Perglasses.
#
# Usage:
#   scripts/release-macos-dmg.sh [--version <semver>] [--app <path>] [--out-dir <dir>] [--notarize] [--dry-run]
#
# Signing & notarization environment:
#   SIGN_ID         Developer ID Application identity (falls back to gitignored .sign-id)
#   NOTARY_PROFILE  Keychain profile name for `xcrun notarytool submit --keychain-profile`
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION=""
APP_PATH=""
OUT_DIR="dist"
NOTARIZE=0
DRY_RUN=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --version)
      [[ $# -ge 2 ]] || { echo "FAIL: --version requires an argument" >&2; exit 2; }
      VERSION="$2"
      shift 2
      ;;
    --app)
      [[ $# -ge 2 ]] || { echo "FAIL: --app requires an argument" >&2; exit 2; }
      APP_PATH="$2"
      shift 2
      ;;
    --out-dir)
      [[ $# -ge 2 ]] || { echo "FAIL: --out-dir requires an argument" >&2; exit 2; }
      OUT_DIR="$2"
      shift 2
      ;;
    --notarize)
      NOTARIZE=1
      shift
      ;;
    --dry-run)
      DRY_RUN=1
      shift
      ;;
    -h|--help)
      sed -n '2,10p' "$0"
      exit 0
      ;;
    *)
      echo "Unknown option: $1" >&2
      exit 2
      ;;
  esac
done

if [[ -z "$VERSION" ]]; then
  VERSION="$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" Resources/Info.plist 2>/dev/null || echo "0.2.2")"
fi
SEMVER_RE='^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)(-((0|[1-9][0-9]*|[0-9]*[A-Za-z-][0-9A-Za-z-]*)(\.(0|[1-9][0-9]*|[0-9]*[A-Za-z-][0-9A-Za-z-]*))*))?(\+[0-9A-Za-z-]+(\.[0-9A-Za-z-]+)*)?$'
if [[ ! "$VERSION" =~ $SEMVER_RE ]]; then
  echo "FAIL: invalid semver version: $VERSION" >&2
  exit 2
fi

IDENTITY="${SIGN_ID:-${CODESIGN_IDENTITY:-$( [[ -f .sign-id ]] && head -1 .sign-id || echo "" )}}"
ARCH="$(uname -m)"
DMG_NAME="Perglasses-${VERSION}-macos-${ARCH}.dmg"
DMG_PATH="${OUT_DIR}/${DMG_NAME}"
SHA_PATH="${DMG_PATH}.sha256"

if [[ "$DRY_RUN" == "1" ]]; then
  echo "DRY-RUN Perglasses macOS DMG release plan:"
  echo "  Version:        ${VERSION}"
  echo "  Arch:           ${ARCH}"
  echo "  Output DMG:     ${DMG_PATH}"
  echo "  Output SHA256:  ${SHA_PATH}"
  echo "  Sign identity:  $([[ -n "$IDENTITY" ]] && echo "configured" || echo "ad-hoc (set SIGN_ID or .sign-id)")"
  echo "  Notarize:       $([[ "$NOTARIZE" == "1" ]] && echo "yes (NOTARY_PROFILE=${NOTARY_PROFILE:-<unset>})" || echo "no (pass --notarize)")"
  exit 0
fi

# Validate notarization prerequisites BEFORE building or mutating any output artifacts.
if [[ "$NOTARIZE" == "1" ]]; then
  [[ -n "${NOTARY_PROFILE:-}" ]] || { echo "FAIL: set NOTARY_PROFILE for --notarize" >&2; exit 1; }
  [[ -n "$IDENTITY" && "$IDENTITY" != "-" ]] || { echo "FAIL: --notarize requires a Developer ID SIGN_ID (or .sign-id)" >&2; exit 1; }
fi

if [[ -z "$APP_PATH" ]]; then
  echo "[1/4] Building hardened-runtime Perglasses.app (version ${VERSION})..."
  RELEASE=1 VERSION="$VERSION" SIGN_ID="${IDENTITY:--}" scripts/build.sh
  APP_PATH="build.noindex/Perglasses.app"
fi

[[ -d "$APP_PATH" ]] || { echo "FAIL: app bundle not found at $APP_PATH" >&2; exit 1; }
BUNDLE_VER="$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$APP_PATH/Contents/Info.plist" 2>/dev/null || true)"
if [[ "$BUNDLE_VER" != "$VERSION" ]]; then
  echo "FAIL: app bundle version ($BUNDLE_VER) does not match requested DMG version ($VERSION)" >&2
  exit 1
fi
if [[ ! -f "$APP_PATH/Contents/Resources/xag/ask_round4.py" || ! -f "$APP_PATH/Contents/Resources/xag/perglasses_backend.py" ]]; then
  echo "FAIL: app bundle is missing bundled XAG runtime in Contents/Resources/xag/" >&2
  exit 1
fi
codesign --verify --deep --strict "$APP_PATH"

echo "[2/4] Staging DMG layout in temp directory..."
STAGING="$(mktemp -d)"
trap 'rm -rf "$STAGING"' EXIT
mkdir -p "$STAGING/root"
ditto "$APP_PATH" "$STAGING/root/Perglasses.app"
ln -s /Applications "$STAGING/root/Applications"
TMP_DMG="$STAGING/${DMG_NAME}"

echo "[3/4] Creating compressed UDZO DMG..."
hdiutil create -volname "Perglasses ${VERSION}" \
  -srcfolder "$STAGING/root" \
  -ov -format UDZO \
  "$TMP_DMG" >/dev/null

if [[ -n "$IDENTITY" && "$IDENTITY" != "-" ]]; then
  codesign --force --sign "$IDENTITY" --timestamp "$TMP_DMG"
fi

if [[ "$NOTARIZE" == "1" ]]; then
  echo "[4/4] Submitting DMG to Apple notarytool & stapling..."
  xcrun notarytool submit "$TMP_DMG" --keychain-profile "$NOTARY_PROFILE" --wait
  xcrun stapler staple "$TMP_DMG"
  xcrun stapler validate "$TMP_DMG"
else
  echo "[4/4] Skipping notarization (pass --notarize with NOTARY_PROFILE to notarize)"
fi

# Serialize & promote finished DMG + SHA256 under a directory lock so concurrent releases never interleave.
mkdir -p "$OUT_DIR"
LOCK_DIR="${OUT_DIR}/.release-${VERSION}.lock"
mkdir "$LOCK_DIR" 2>/dev/null || { echo "FAIL: another release for ${VERSION} is in progress ($LOCK_DIR)" >&2; exit 1; }
trap 'rm -rf "$STAGING" "$LOCK_DIR"' EXIT
TMP_SHA="$STAGING/${DMG_NAME}.sha256"
(cd "$STAGING" && shasum -a 256 "${DMG_NAME}") > "$TMP_SHA"
mv -f "$TMP_DMG" "$DMG_PATH"
mv -f "$TMP_SHA" "$SHA_PATH"
cat "$SHA_PATH"
echo "OK: packaged ${DMG_PATH}"
