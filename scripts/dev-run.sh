#!/bin/bash
# Fork helper: launch a Boring Notch build with its stdout/stderr captured to a log file,
# so logs can be read afterwards instead of copied from the Xcode console.
#
#   scripts/dev-run.sh              # latest Xcode Debug build of this repo
#   scripts/dev-run.sh <path.app>   # any other build (e.g. an upstream baseline)
#   scripts/dev-run.sh --stop       # quit every running Boring Notch instance
#
# Logs: ~/Library/Logs/BoringNotchAI/run-<time>.log  (latest.log points to the newest)
# The app is started through LaunchServices (`open`), so macOS permissions are attributed
# to the app itself, not to the terminal.
set -euo pipefail

LOG_DIR="$HOME/Library/Logs/BoringNotchAI"

stop_all() {
    osascript -e 'tell application id "com.seminiee.boringnotch.ai" to quit' >/dev/null 2>&1 || true
    osascript -e 'tell application id "theboringteam.boringnotch" to quit' >/dev/null 2>&1 || true
    sleep 1
    pkill -x "Boring Notch" 2>/dev/null || true
}

if [[ "${1:-}" == "--stop" ]]; then
    stop_all
    echo "Stopped."
    exit 0
fi

APP="${1:-}"
USING_DEFAULT_BUILD=0
if [[ -z "$APP" ]]; then
    USING_DEFAULT_BUILD=1
    APP=$(ls -td "$HOME"/Library/Developer/Xcode/DerivedData/boringNotch-*/Build/Products/Debug/"Boring Notch.app" 2>/dev/null | head -1 || true)
fi
if [[ -z "$APP" || ! -d "$APP" ]]; then
    echo "No app found. Build in Xcode first (Product > Build, ⌘B) or pass a path." >&2
    exit 1
fi

mkdir -p "$LOG_DIR"
LOG="$LOG_DIR/run-$(date +%Y%m%d-%H%M%S).log"
BUNDLE_ID=$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$APP/Contents/Info.plist")
# Only the default build comes from this checkout. Even then the build may predate HEAD, so the
# value is labelled as the checkout state, not as the build's commit.
if [[ "$USING_DEFAULT_BUILD" == 1 ]]; then
    GIT_INFO="checkout HEAD $(git -C "$(dirname "$0")/.." rev-parse --short HEAD 2>/dev/null || echo n/a) (build time not verified)"
else
    GIT_INFO="n/a (external app)"
fi
{
    echo "# app: ${APP/#$HOME/~}"
    echo "# bundle id: $BUNDLE_ID"
    echo "# git: $GIT_INFO"
    echo "# started: $(date '+%Y-%m-%d %H:%M:%S')"
} > "$LOG"
ln -sf "$LOG" "$LOG_DIR/latest.log"

stop_all
open -n --stdout "$LOG" --stderr "$LOG" "$APP"
echo "Running $BUNDLE_ID"
echo "Log: $LOG"
