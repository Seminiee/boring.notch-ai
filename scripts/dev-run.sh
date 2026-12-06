#!/bin/bash
# Fork helper: launch a Boring Notch build with its stdout/stderr captured to a log file,
# so logs can be read afterwards instead of copied from the Xcode console.
#
#   scripts/dev-run.sh              # Debug build of THIS checkout (from Xcode's DerivedData)
#   scripts/dev-run.sh <path.app>   # any other build (e.g. an upstream baseline)
#   scripts/dev-run.sh --show       # print the latest log with home paths and e-mails redacted
#   scripts/dev-run.sh --stop       # quit every running Boring Notch instance
#
# Logs: ~/Library/Logs/BoringNotchAI/run-<time>.log (mode 600; latest.log points to the newest).
# The raw log stays on this Mac and may contain local file paths printed by the app (e.g. Shelf).
# Share or paste it only through --show.
# The app is started through LaunchServices (`open`), so macOS permissions are attributed
# to the app itself, not to the terminal.
set -euo pipefail

REPO="$(cd "$(dirname "$0")/.." && pwd)"
LOG_DIR="$HOME/Library/Logs/BoringNotchAI"

stop_all() {
    osascript -e 'tell application id "com.seminiee.boringnotch.ai" to quit' >/dev/null 2>&1 || true
    osascript -e 'tell application id "theboringteam.boringnotch" to quit' >/dev/null 2>&1 || true
    sleep 1
    pkill -x "Boring Notch" 2>/dev/null || true
}

redact() {
    sed -E \
        -e "s#$HOME#~#g" \
        -e 's#/(Users|home)/[^/[:space:]"]+#~#g' \
        -e 's#[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}#<email>#g'
}

case "${1:-}" in
    --stop)
        stop_all
        echo "Stopped."
        exit 0
        ;;
    --show)
        if [[ ! -e "$LOG_DIR/latest.log" ]]; then
            echo "No log yet." >&2
            exit 1
        fi
        grep -v -E "XProtect|XPScripts|Error reading rules" "$LOG_DIR/latest.log" | redact
        exit 0
        ;;
esac

APP="${1:-}"
USING_DEFAULT_BUILD=0
if [[ -z "$APP" ]]; then
    USING_DEFAULT_BUILD=1
    # Pick the DerivedData folder Xcode created for THIS checkout's project, not just the newest one.
    for dir in "$HOME"/Library/Developer/Xcode/DerivedData/boringNotch-*; do
        [[ -d "$dir" ]] || continue
        workspace=$(/usr/libexec/PlistBuddy -c "Print :WorkspacePath" "$dir/info.plist" 2>/dev/null || true)
        if [[ "$workspace" == "$REPO/boringNotch.xcodeproj" ]]; then
            APP="$dir/Build/Products/Debug/Boring Notch.app"
            break
        fi
    done
fi
if [[ -z "$APP" || ! -d "$APP" ]]; then
    echo "No app found for this checkout. Build in Xcode first (Product > Build, ⌘B) or pass a path." >&2
    exit 1
fi

# Only the default build comes from this checkout. Even then the build may predate HEAD, so the
# value is labelled as the checkout state, not as the build's commit.
if [[ "$USING_DEFAULT_BUILD" == 1 ]]; then
    GIT_INFO="checkout HEAD $(git -C "$REPO" rev-parse --short HEAD 2>/dev/null || echo n/a) (build time not verified)"
else
    GIT_INFO="n/a (external app)"
fi

mkdir -p "$LOG_DIR"
chmod 700 "$LOG_DIR"
LOG="$LOG_DIR/run-$(date +%Y%m%d-%H%M%S).log"
BUNDLE_ID=$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$APP/Contents/Info.plist")
(umask 077; {
    echo "# app: ${APP/#$HOME/~}"
    echo "# bundle id: $BUNDLE_ID"
    echo "# git: $GIT_INFO"
    echo "# started: $(date '+%Y-%m-%d %H:%M:%S')"
} > "$LOG")
ln -sf "$LOG" "$LOG_DIR/latest.log"

stop_all
open -n --stdout "$LOG" --stderr "$LOG" "$APP"
echo "Running $BUNDLE_ID"
echo "Log: ${LOG/#$HOME/~}  (view safely with: scripts/dev-run.sh --show)"
