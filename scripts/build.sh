#!/bin/bash
# Builds build.noindex/Perglasses.app, signed with the hardened runtime (as releases are, so dev builds behave the same).
#   scripts/build.sh                       signed with the identity named in .sign-id (one line, gitignored), so macOS keeps
#                                          folder permissions across rebuilds; ad-hoc without it (macOS then asks again
#                                          after each build)
#   SIGN_ID="<identity>" scripts/build.sh  this identity instead
#   RELEASE=1 SIGN_ID="Developer ID Application: …" scripts/build.sh   includes a secure signing timestamp
# There's no install step: run it from build.noindex (see scripts/dev-run.sh).
# For testing in-app updates with a copy of its own (never the installed Perglasses's settings or updates), these replace
# Info.plist values: BUNDLE_ID, VERSION, BUILD_NUMBER, SPARKLE_FEED (the appcast URL), SPARKLE_KEY (the EdDSA public key).
set -euo pipefail
cd "$(dirname "$0")/.."

APP_NAME="Perglasses"
# ".noindex" keeps Spotlight (and the Apps list) from showing this staging copy.
APP="build.noindex/$APP_NAME.app"

if [[ -n "${SPARKLE_FEED:-}" && -z "${SPARKLE_KEY:-}" || -z "${SPARKLE_FEED:-}" && -n "${SPARKLE_KEY:-}" ]]; then
  echo "Configure a Perglasses update feed and signing key together." >&2
  exit 1
fi

# Use full Xcode's toolchain when it's installed, even if xcode-select points at the Command Line Tools.
if [[ -z "${DEVELOPER_DIR:-}" && -d /Applications/Xcode.app ]]; then
  export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi

# llama.cpp, the embedding runtime, linked into the helper (only rebuilt when its tag or patch changes).
scripts/build-llama.sh

# Both executables: the app, and the `perglasses` CLI, which the app runs as its indexing helper and query encoder.
# Link with the active macOS SDK version (instead of SwiftPM's deployment-target fallback) so macOS 26/27
# enables native Liquid Glass window corners, floating toolbar capsules, and `.searchable` pill styling.
SDK_FLAGS=()
SDK_VER=""
if SDK_VER=$(xcrun --show-sdk-version 2>/dev/null) && [[ -n "$SDK_VER" ]]; then
  SDK_FLAGS=(-Xlinker -platform_version -Xlinker macos -Xlinker 14.0 -Xlinker "$SDK_VER")
fi
swift build -c release --product PerglassesApp ${SDK_FLAGS[@]+"${SDK_FLAGS[@]}"}
swift build -c release --product perglasses ${SDK_FLAGS[@]+"${SDK_FLAGS[@]}"}
swift build -c release --product perglasses-control ${SDK_FLAGS[@]+"${SDK_FLAGS[@]}"}
BIN_DIR="$(swift build -c release --show-bin-path)"

# The Perglasses icon (see Resources/AppIcon/README.md): macOS 26 draws the layered AppIcon.icon (compiled into
# Assets.car), older macOS the .icns. Without the former, macOS 26 shows the icon shrunk inside a gray square.
ICON="Resources/AppIcon/AppIcon.icns"
PACKAGING_TMP="$(mktemp -d)"
trap 'rm -rf "$PACKAGING_TMP"' EXIT

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Helpers" "$APP/Contents/Resources" "$APP/Contents/Library/LaunchAgents"
# The binary is PerglassesApp in SwiftPM (it can't share a name with the `perglasses` CLI on a case-insensitive disk).
cp "$BIN_DIR/PerglassesApp" "$APP/Contents/MacOS/$APP_NAME"
# The indexing helper lives in Helpers/: next to Perglasses in MacOS/ it would collide on a case-insensitive disk.
cp "$BIN_DIR/perglasses" "$APP/Contents/Helpers/perglasses"
cp "$BIN_DIR/perglasses-control" "$APP/Contents/Helpers/perglasses-control"
cp Resources/LaunchAgents/com.perglasses.app.control.plist "$APP/Contents/Library/LaunchAgents/com.perglasses.app.control.plist"
cp Resources/Info.plist "$APP/Contents/Info.plist"
xcrun actool --compile "$PWD/$APP/Contents/Resources" --platform macosx --target-device mac --minimum-deployment-target 14.0 \
  --app-icon AppIcon --output-partial-info-plist "$PACKAGING_TMP/AppIcon.plist" --enable-on-demand-resources NO \
  --development-region en "$PWD/Resources/AppIcon/AppIcon.icon" > /dev/null
cp "$ICON" "$APP/Contents/Resources/AppIcon.icns"   # over actool's plainer fallback: ours has simplified 16 and 32 px
cp LICENSE "$APP/Contents/Resources/LICENSE"
cp Resources/Acknowledgements.txt "$APP/Contents/Resources/Acknowledgements.txt"
cp Resources/AppIcon/perglasses-tray.png Resources/AppIcon/perglasses-tray-dim.png Resources/AppIcon/perglasses-tray-paused.png "$APP/Contents/Resources/"   # the menubar's logo

# Bundle SwiftPM resource bundle + compiled .lproj Localizable.strings tables directly in Contents/Resources
# so BOTH Bundle.module AND macOS AppKit/SwiftUI (-AppleLanguages, RTL layoutDirection) resolve all 9 locales.
if [[ -d "$BIN_DIR/Perglasses_PerglassesApp.bundle" ]]; then
  ditto "$BIN_DIR/Perglasses_PerglassesApp.bundle" "$APP/Contents/Resources/Perglasses_PerglassesApp.bundle"
fi
XCSTRINGS="Sources/PerglassesApp/Resources/Localizable.xcstrings"
if [[ -f "$XCSTRINGS" ]]; then
  xcrun xcstringstool compile "$PWD/$XCSTRINGS" --output-directory "$PWD/$APP/Contents/Resources" \
    --language en --language zh-Hans --language zh-Hant --language ja --language ko \
    --language de --language fr --language es --language ar
  for loc in en zh-Hans zh-Hant ja ko de fr es ar; do
    if [[ ! -f "$APP/Contents/Resources/$loc.lproj/Localizable.strings" ]]; then
      echo "FAIL: missing compiled localization table $APP/Contents/Resources/$loc.lproj/Localizable.strings" >&2
      exit 1
    fi
  done
  echo "Bundled compiled Localizable.strings for 9 locales (en, zh-Hans, zh-Hant, ja, ko, de, fr, es, ar)"
fi

# Bundle XAG multi-hop Deep Search Python runtime into Contents/Resources/xag/ when available
# (via PERGLASSES_XAG_DIR env override or sibling xag/main checkout from repo or .wt/ worktree).
XAG_SRC="${PERGLASSES_XAG_DIR:-}"
if [[ -n "$XAG_SRC" && ! -f "$XAG_SRC/ask_round4.py" ]]; then
  echo "FAIL: PERGLASSES_XAG_DIR='$XAG_SRC' does not contain ask_round4.py" >&2
  exit 1
fi
if [[ -z "$XAG_SRC" ]]; then
  for cand in "$PWD/../../xag/main" "$PWD/../../../../xag/main"; do
    if [[ -f "$cand/ask_round4.py" ]]; then
      XAG_SRC="$cand"
      break
    fi
  done
fi
if [[ -n "$XAG_SRC" && -f "$XAG_SRC/ask_round4.py" ]]; then
  if [[ ! -f "$XAG_SRC/perglasses_backend.py" || ! -d "$XAG_SRC/prompts" ]]; then
    echo "FAIL: incomplete XAG runtime at '$XAG_SRC' (requires ask_round4.py, perglasses_backend.py, and prompts/)" >&2
    exit 1
  fi
  mkdir -p "$APP/Contents/Resources/xag"
  for py in "$XAG_SRC"/*.py; do
    base="$(basename "$py")"
    [[ "$base" == *test* ]] && continue
    cp "$py" "$APP/Contents/Resources/xag/$base"
  done
  for extra in policy.json prompts; do
    if [[ -e "$XAG_SRC/$extra" ]]; then
      ditto "$XAG_SRC/$extra" "$APP/Contents/Resources/xag/$extra"
    fi
  done
  echo "Bundled XAG runtime into $APP/Contents/Resources/xag"
elif [[ "${RELEASE:-}" == 1 ]]; then
  echo "FAIL: RELEASE=1 requires bundling XAG runtime (set PERGLASSES_XAG_DIR to xag/main)" >&2
  exit 1
fi

# Sparkle (in-app updates): the framework in Frameworks/, where the app's runpath looks. Its XPC services are for
# sandboxed apps and its headers for building against it: left out.
FW="$APP/Contents/Frameworks/Sparkle.framework"
mkdir -p "$APP/Contents/Frameworks"
ditto .build/artifacts/sparkle/Sparkle/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework "$FW"
for part in XPCServices Headers PrivateHeaders Modules; do rm -rf "${FW:?}/$part" "${FW:?}/Versions/B/$part"; done

PLIST="$APP/Contents/Info.plist"
if [[ -n "$SDK_VER" ]]; then
  /usr/libexec/PlistBuddy -c "Delete :DTPlatformName" "$PLIST" 2>/dev/null || true
  /usr/libexec/PlistBuddy -c "Add :DTPlatformName string macosx" "$PLIST"
  /usr/libexec/PlistBuddy -c "Delete :DTPlatformVersion" "$PLIST" 2>/dev/null || true
  /usr/libexec/PlistBuddy -c "Add :DTPlatformVersion string $SDK_VER" "$PLIST"
  /usr/libexec/PlistBuddy -c "Delete :DTSDKName" "$PLIST" 2>/dev/null || true
  /usr/libexec/PlistBuddy -c "Add :DTSDKName string macosx$SDK_VER" "$PLIST"
fi
[[ -n "${BUNDLE_ID:-}" ]] && /usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $BUNDLE_ID" "$PLIST"
[[ -n "${VERSION:-}" ]] && /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" "$PLIST"
[[ -n "${BUILD_NUMBER:-}" ]] && /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD_NUMBER" "$PLIST"
if [[ -n "${SPARKLE_FEED:-}" ]]; then
  /usr/libexec/PlistBuddy -c "Delete :SUFeedURL" "$PLIST" 2>/dev/null || true
  /usr/libexec/PlistBuddy -c "Add :SUFeedURL string $SPARKLE_FEED" "$PLIST"
  /usr/libexec/PlistBuddy -c "Delete :SUPublicEDKey" "$PLIST" 2>/dev/null || true
  /usr/libexec/PlistBuddy -c "Add :SUPublicEDKey string $SPARKLE_KEY" "$PLIST"
fi

# Nested code first, then the bundle. The helper needs no entitlements: llama.cpp compiles its Metal shaders at run
# time through Metal's own compiler service, which the hardened runtime allows (checked 2026-10-08). The app's one
# entitlement lets it ask QuickTime Player to open a recording at a moment.
IDENTITY="${SIGN_ID:-${CODESIGN_IDENTITY:-$( [[ -f .sign-id ]] && head -1 .sign-id || echo - )}}"
TIMESTAMP=$([[ "${RELEASE:-}" == 1 ]] && echo --timestamp || echo --timestamp=none)
codesign --force --sign "$IDENTITY" --options runtime $TIMESTAMP "$APP/Contents/Helpers/perglasses"
codesign --force --sign "$IDENTITY" --options runtime $TIMESTAMP "$APP/Contents/Helpers/perglasses-control"
# Sparkle comes ad-hoc signed: its helpers, then the framework, with this identity (the app may only load code signed
# by its own team).
for code in "$FW/Versions/B/Autoupdate" "$FW/Versions/B/Updater.app" "$FW"; do
  codesign --force --sign "$IDENTITY" --options runtime $TIMESTAMP "$code"
done
# An ad-hoc build has no team, so the hardened runtime's library validation would refuse its (ad-hoc) Sparkle: such
# builds (from source, without a signing identity) may load it anyway. Signed builds and releases keep validation.
ENTITLEMENTS=Resources/Perglasses.entitlements
if [[ "$IDENTITY" == - ]]; then
  ENTITLEMENTS="$PACKAGING_TMP/Perglasses.entitlements"
  cp Resources/Perglasses.entitlements "$ENTITLEMENTS"
  /usr/libexec/PlistBuddy -c "Add :com.apple.security.cs.disable-library-validation bool true" "$ENTITLEMENTS"
fi
codesign --force --sign "$IDENTITY" --options runtime $TIMESTAMP --entitlements "$ENTITLEMENTS" "$APP"
echo "Signed $([[ "$IDENTITY" == - ]] && echo ad-hoc || echo "with \"$IDENTITY\"") (hardened runtime)"
echo "Built $APP"
