#!/usr/bin/env bash
# Automated XPC broker lifecycle & code-signing integrity E2E check for Perglasses.
# Usage:
#   scripts/test-xpc-e2e.sh [--app <path/to/Perglasses.app>] [--require-team-pin] [--live-xpc]
set -euo pipefail
cd "$(dirname "$0")/.."

APP_PATH=""
EXPLICIT_APP=0
REQUIRE_TEAM_PIN=0
LIVE_XPC=0
EXPECTED_MACH_SERVICE="com.perglasses.app.control"
EXPECTED_TEAM_ID="G5AR6VCNMA"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --app)
      APP_PATH="${2:-}"
      EXPLICIT_APP=1
      shift 2
      ;;
    --require-team-pin)
      REQUIRE_TEAM_PIN=1
      shift
      ;;
    --live-xpc)
      LIVE_XPC=1
      shift
      ;;
    -h|--help)
      sed -n '2,5p' "$0"
      exit 0
      ;;
    *)
      echo "Unknown option: $1" >&2
      exit 2
      ;;
  esac
done

if [[ "$EXPLICIT_APP" == "1" && ! -d "$APP_PATH" ]]; then
  echo "FAIL: explicitly requested --app path does not exist: $APP_PATH" >&2
  exit 1
fi

echo "[1/5] Validating LaunchAgent plist schema..."
PLIST="Resources/LaunchAgents/${EXPECTED_MACH_SERVICE}.plist"
plutil -lint "$PLIST" >/dev/null
LABEL="$(/usr/libexec/PlistBuddy -c "Print :Label" "$PLIST")"
PROG="$(/usr/libexec/PlistBuddy -c "Print :BundleProgram" "$PLIST")"
MACH="$(/usr/libexec/PlistBuddy -c "Print :MachServices:${EXPECTED_MACH_SERVICE}" "$PLIST")"
SESS="$(/usr/libexec/PlistBuddy -c "Print :LimitLoadToSessionType" "$PLIST")"
[[ "$LABEL" == "$EXPECTED_MACH_SERVICE" ]] || { echo "FAIL: Label=$LABEL" >&2; exit 1; }
[[ "$PROG" == "Contents/Helpers/perglasses-control" ]] || { echo "FAIL: BundleProgram=$PROG" >&2; exit 1; }
[[ "$MACH" == "true" ]] || { echo "FAIL: MachServices[$EXPECTED_MACH_SERVICE]=$MACH" >&2; exit 1; }
[[ "$SESS" == "Aqua" ]] || { echo "FAIL: LimitLoadToSessionType=$SESS" >&2; exit 1; }
echo "  OK plist: Label=$LABEL BundleProgram=$PROG MachService=true Session=$SESS"

echo "[2/5] Verifying bidirectional Team ID pin ($EXPECTED_TEAM_ID) in XPC protocol & broker..."
grep -q "teamID = \"${EXPECTED_TEAM_ID}\"" Sources/PerglassesControl/ControlProtocol.swift
grep -q "subject.OU.*${EXPECTED_TEAM_ID}" Sources/PerglassesControl/ControlProtocol.swift
grep -q "setCodeSigningRequirement" Sources/PerglassesControlBroker/main.swift
echo "  OK bidirectional Team ID pin present in ControlProtocol & ControlBroker"

echo "[3/5] Running PerglassesControlTests..."
swift test --filter PerglassesControlTests

echo "[4/5] Checking bundled XPC helper integrity..."
if [[ -z "$APP_PATH" && -d "build.noindex/Perglasses.app" ]]; then
  APP_PATH="build.noindex/Perglasses.app"
fi

if [[ -n "$APP_PATH" && -d "$APP_PATH" ]]; then
  HELPER="$APP_PATH/Contents/Helpers/perglasses-control"
  BUNDLED_PLIST="$APP_PATH/Contents/Library/LaunchAgents/${EXPECTED_MACH_SERVICE}.plist"
  [[ -x "$HELPER" ]] || { echo "FAIL: helper not executable at $HELPER" >&2; exit 1; }
  [[ -f "$BUNDLED_PLIST" ]] || { echo "FAIL: missing bundled plist at $BUNDLED_PLIST" >&2; exit 1; }
  plutil -lint "$BUNDLED_PLIST" >/dev/null
  codesign --verify --strict --verbose=2 "$HELPER"
  SIGN_INFO="$(codesign -dvv "$HELPER" 2>&1 || true)"
  if [[ "$REQUIRE_TEAM_PIN" == "1" ]]; then
    echo "$SIGN_INFO" | grep -q "TeamIdentifier=${EXPECTED_TEAM_ID}" || {
      echo "FAIL: helper missing required TeamIdentifier=${EXPECTED_TEAM_ID}" >&2
      exit 1
    }
  fi
  echo "  OK bundled helper verified at $HELPER"
else
  echo "  SKIP bundle check (no Perglasses.app found; pass --app <path> after scripts/build.sh)"
fi

echo "[5/5] Checking live Mach service & MCP->XPC round-trip..."
if [[ "$LIVE_XPC" == "1" ]]; then
  LIVE_CLI="${APP_PATH:-/Applications/Perglasses.app}/Contents/Helpers/perglasses"
  [[ -x "$LIVE_CLI" ]] || { echo "FAIL: --live-xpc requires executable CLI at $LIVE_CLI" >&2; exit 1; }
  launchctl print "gui/$(id -u)/${EXPECTED_MACH_SERVICE}" >/dev/null
  RESP="$(printf '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}\n{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"os_overview","arguments":{}}}\n' | "$LIVE_CLI" mcp | tail -n 1)"
  python3 -c '
import json, sys
msg = json.loads(sys.argv[1])
assert msg.get("id") == 2, f"unexpected id: {msg}"
assert "error" not in msg, f"JSON-RPC error: {msg}"
res = msg.get("result") or {}
assert res.get("isError") is False, f"XPC broker returned tool error: {res}"
' "$RESP"
  echo "  OK live Mach service ${EXPECTED_MACH_SERVICE} responded cleanly to os_overview"
else
  echo "  SKIP live Mach service probe (pass --live-xpc against an installed /Applications/Perglasses.app)"
fi

echo "PASS: Perglasses XPC E2E checks green"
