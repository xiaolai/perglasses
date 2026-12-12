#!/usr/bin/env bash
# One-command remote macOS 27 visual E2E runner for Perglasses.
# Never runs GUI tests on the active workstation; offloads via SSH BatchMode.
#
# Usage:
#   PERGLASSES_E2E_HOST=<ssh-host-alias> scripts/run-remote-e2e.sh [--dry-run] [--skip-build] [--out <dir>]
#
# Environment variables:
#   PERGLASSES_E2E_HOST  Required (unless --dry-run): SSH host alias for the remote macOS 27 test Mac.
#   PERGLASSES_E2E_DIR   Remote workspace root (default: ~/perglasses-e2e).
#   PERGLASSES_E2E_OUT   Local directory for fetched PNG screenshots (default: ./e2e-artifacts).
set -euo pipefail
cd "$(dirname "$0")/.."

HOST="${PERGLASSES_E2E_HOST:-}"
REMOTE_DIR="${PERGLASSES_E2E_DIR:-~/perglasses-e2e}"
OUT_DIR="${PERGLASSES_E2E_OUT:-./e2e-artifacts}"
DRY_RUN=0
SKIP_BUILD=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --host)
      [[ $# -ge 2 ]] || { echo "ERR: --host requires an argument" >&2; exit 2; }
      HOST="$2"
      shift 2
      ;;
    --out)
      [[ $# -ge 2 ]] || { echo "ERR: --out requires an argument" >&2; exit 2; }
      OUT_DIR="$2"
      shift 2
      ;;
    --dry-run)
      DRY_RUN=1
      shift
      ;;
    --skip-build)
      SKIP_BUILD=1
      shift
      ;;
    -h|--help)
      sed -n '2,12p' "$0"
      exit 0
      ;;
    *)
      echo "Unknown option: $1" >&2
      exit 2
      ;;
  esac
done

if [[ "$DRY_RUN" == "1" ]]; then
  echo "DRY-RUN remote macOS 27 visual E2E plan:"
  echo "  Host:       ${HOST:-<set PERGLASSES_E2E_HOST>}"
  echo "  Remote dir: $REMOTE_DIR (isolated per-run subdir, never uses rsync --delete on caller root)"
  echo "  Local out:  $OUT_DIR"
  if [[ "$SKIP_BUILD" == "1" ]]; then
    echo "  Steps:      rsync -> scripts/build-llama.sh -> swift test (--skip-build: skips scripts/build.sh, visual snapshots, and PNG fetch)"
  else
    echo "  Steps:      rsync -> scripts/build-llama.sh -> swift test -> scripts/build.sh -> isolated -debugOffscreen/-debugSnapshot/-debugQuit (panel, window-search, settings-general) -> fetch PNGs"
  fi
  exit 0
fi

if [[ -z "$HOST" ]]; then
  echo "ERR: set PERGLASSES_E2E_HOST=<ssh-host-alias> (or pass --host <alias>)." >&2
  exit 2
fi
if [[ "$HOST" == -* || ! "$HOST" =~ ^[A-Za-z0-9._@:-]+$ ]]; then
  echo "ERR: invalid SSH host alias: $HOST" >&2
  exit 2
fi
if [[ -z "$REMOTE_DIR" || "$REMOTE_DIR" == *$'\n'* || "$REMOTE_DIR" == *$'\r'* || "$REMOTE_DIR" == *..* ]]; then
  echo "ERR: invalid PERGLASSES_E2E_DIR: $REMOTE_DIR" >&2
  exit 2
fi

b64_encode() {
  printf '%s' "$1" | base64 | tr -d '\r\n'
}

SSH_OPTS=(-o BatchMode=yes -o ConnectTimeout=10)
RSYNC_SSH="ssh -o BatchMode=yes -o ConnectTimeout=10"
RUN_ID="$(date -u +%Y%m%dT%H%M%SZ)-$$"
RUN_OUT="${OUT_DIR}/run-${RUN_ID}"
mkdir -p "$RUN_OUT"

echo "[1/4] Creating isolated remote run directory on ${HOST}..."
REMOTE_ABS_RUN_DIR="$(ssh "${SSH_OPTS[@]}" "$HOST" "bash -s -- $(b64_encode "$REMOTE_DIR") $(b64_encode "$RUN_ID")" <<'REMOTE_SH'
set -euo pipefail
raw_dir="$(printf '%s' "$1" | base64 -d)"
run_id="$(printf '%s' "$2" | base64 -d)"
if [[ "$raw_dir" == "~" ]]; then
  base_dir="$HOME"
elif [[ "$raw_dir" == "~/"* ]]; then
  base_dir="$HOME/${raw_dir#"~/"}"
else
  base_dir="$raw_dir"
fi
if [[ -L "$base_dir" ]]; then
  echo "ERR: remote dir is a symlink: $base_dir" >&2
  exit 1
fi
run_dir="${base_dir}/runs/${run_id}"
mkdir -p "$run_dir"
cd "$run_dir"
pwd -P
REMOTE_SH
)"
if [[ -z "$REMOTE_ABS_RUN_DIR" || "$REMOTE_ABS_RUN_DIR" != /* || "$REMOTE_ABS_RUN_DIR" == *$'\n'* || "$REMOTE_ABS_RUN_DIR" == *$'\r'* ]]; then
  echo "FAIL: could not resolve safe remote run directory: ${REMOTE_ABS_RUN_DIR:-<empty>}" >&2
  exit 1
fi
RSYNC_REMOTE_DIR="$(printf '%q' "$REMOTE_ABS_RUN_DIR")"

rsync -az -e "$RSYNC_SSH" \
  --exclude '.git' \
  --exclude '.build' \
  --exclude 'build.noindex' \
  --exclude 'Vendor' \
  --exclude '.wt' \
  --exclude '.sign-id' \
  --exclude '.env*' \
  --exclude 'e2e-artifacts' \
  ./ "${HOST}:${RSYNC_REMOTE_DIR}/"

echo "[2/4] Building native dependencies, running tests, and packaging on ${HOST}..."
ssh "${SSH_OPTS[@]}" "$HOST" "bash -s -- $(b64_encode "$REMOTE_ABS_RUN_DIR") $(b64_encode "$SKIP_BUILD")" <<'REMOTE_SH'
set -euo pipefail
run_dir="$(printf '%s' "$1" | base64 -d)"
skip_build="$(printf '%s' "$2" | base64 -d)"
cd "$run_dir"
scripts/build-llama.sh
swift test
if [[ "$skip_build" == "0" ]]; then
  scripts/build.sh
fi
REMOTE_SH

if [[ "$SKIP_BUILD" == "1" ]]; then
  echo "[3/4] Skipping visual snapshot capture (--skip-build only runs native deps + swift test; never reuses unrelated /Applications build)"
  echo "[4/4] Skipping PNG fetch (--skip-build)"
  echo "PASS: remote tests green (--skip-build)"
  exit 0
fi

echo "[3/4] Capturing isolated macOS 27 visual snapshots via DebugHooks on ${HOST}..."
ssh "${SSH_OPTS[@]}" "$HOST" "bash -s -- $(b64_encode "$REMOTE_ABS_RUN_DIR")" <<'REMOTE_SH'
set -euo pipefail
run_dir="$(printf '%s' "$1" | base64 -d)"
cd "$run_dir"
mkdir -p e2e-shots e2e-home
APP_BIN="$PWD/build.noindex/Perglasses.app/Contents/MacOS/Perglasses"
[[ -x "$APP_BIN" ]] || { echo "FAIL: Perglasses binary not found at $APP_BIN" >&2; exit 1; }
HOME="$PWD/e2e-home" "$APP_BIN" -debugOffscreen YES -debugQuery '' -debugSnapshot "$PWD/e2e-shots/panel.png" -debugQuit YES
HOME="$PWD/e2e-home" "$APP_BIN" -debugOffscreen YES -debugWindow search -debugSnapshot "$PWD/e2e-shots/window-search.png" -debugQuit YES
HOME="$PWD/e2e-home" "$APP_BIN" -debugOffscreen YES -debugWindow settings:general -debugSnapshot "$PWD/e2e-shots/settings-general.png" -debugQuit YES
REMOTE_SH

echo "[4/4] Fetching fresh PNG artifacts to ${RUN_OUT}..."
rsync -az -e "$RSYNC_SSH" "${HOST}:${RSYNC_REMOTE_DIR}/e2e-shots/" "${RUN_OUT}/"
for shot in panel.png window-search.png settings-general.png; do
  f="${RUN_OUT}/${shot}"
  if [[ ! -s "$f" || "$(stat -f%z "$f")" -lt 1024 ]]; then
    echo "FAIL: missing or empty screenshot ${f}" >&2
    exit 1
  fi
done
echo "PASS: fetched 3 verified macOS 27 PNG snapshots into ${RUN_OUT}"
