#!/bin/bash
# Build this fork in Release and install it as /Applications/Boring Notch AI.app.
#
#   scripts/install.sh            # build, install, launch
#   scripts/install.sh --no-launch
#
# - Signs ad hoc ("Sign to Run Locally"); no Apple developer account needed.
#   After a reinstall macOS may ask again for Accessibility / Calendar access.
# - Hardened Runtime is turned off for this local build: with an ad hoc signature its library
#   validation rejects the embedded MediaRemoteAdapter.framework and the app quits at launch.
#   (Hardened Runtime is only needed for notarized distribution.)
# - Replaces an existing /Applications/Boring Notch AI.app only if its bundle id is this fork's.
# - The original boring.notch (theboringteam.boringnotch) is never touched.
set -euo pipefail

REPO="$(cd "$(dirname "$0")/.." && pwd)"
BUNDLE_ID="com.seminiee.boringnotch.ai"
DEST="/Applications/Boring Notch AI.app"
LAUNCH=1
[[ "${1:-}" == "--no-launch" ]] && LAUNCH=0

command -v xcodebuild >/dev/null || { echo "xcodebuild not found. Install Xcode first." >&2; exit 1; }

BUILD_DIR=$(mktemp -d "${TMPDIR:-/tmp}/boringnotch-ai-build-XXXXXX")
echo "==> Building Release (this takes about a minute)…"
if ! xcodebuild -project "$REPO/boringNotch.xcodeproj" -scheme boringNotch -configuration Release \
        -destination 'platform=macOS' -derivedDataPath "$BUILD_DIR" ENABLE_HARDENED_RUNTIME=NO \
        build > "$BUILD_DIR/build.log" 2>&1; then
    grep -E "error:" "$BUILD_DIR/build.log" | head -20 >&2
    echo "Build failed. Full log: $BUILD_DIR/build.log" >&2
    exit 1
fi
BUILT="$BUILD_DIR/Build/Products/Release/Boring Notch.app"
[[ -d "$BUILT" ]] || { echo "Built app not found at $BUILT" >&2; exit 1; }
built_id=$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$BUILT/Contents/Info.plist")
[[ "$built_id" == "$BUNDLE_ID" ]] || { echo "Unexpected bundle id $built_id" >&2; exit 1; }

if [[ -d "$DEST" ]]; then
    existing_id=$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$DEST/Contents/Info.plist" 2>/dev/null || echo "")
    if [[ "$existing_id" != "$BUNDLE_ID" ]]; then
        echo "$DEST exists but is not this fork ($existing_id). Not replacing it." >&2
        exit 1
    fi
fi

echo "==> Quitting running Boring Notch instances…"
osascript -e "tell application id \"$BUNDLE_ID\" to quit" >/dev/null 2>&1 || true
sleep 1
pkill -x "Boring Notch" 2>/dev/null || true
# The app's music helper (perl mediaremote-adapter) can outlive a killed app; stop leftovers.
pkill -f "Boring Notch[^/]*\.app/Contents/Resources/mediaremote-adapter.pl" 2>/dev/null || true

echo "==> Installing to $DEST"
STAGE="/Applications/.Boring Notch AI.installing.app"
ditto "$BUILT" "$STAGE"
if [[ -d "$DEST" ]]; then
    mv "$DEST" "/Applications/.Boring Notch AI.previous.app"
fi
mv "$STAGE" "$DEST"
if [[ -d "/Applications/.Boring Notch AI.previous.app" ]]; then
    rm -rf "/Applications/.Boring Notch AI.previous.app"
fi
codesign --verify --deep --strict "$DEST" && echo "    signature OK (ad hoc)"

echo "==> Installed $(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$DEST/Contents/Info.plist") from $(git -C "$REPO" rev-parse --short HEAD)"
if [[ "$LAUNCH" == 1 ]]; then
    open "$DEST"
    sleep 5
    if ! pgrep -f "Boring Notch AI.app/Contents/MacOS/Boring Notch" >/dev/null; then
        echo "The app quit right after launch. See ~/Library/Logs/DiagnosticReports/Boring Notch-*.ips" >&2
        exit 1
    fi
    echo "==> Launched. Turn on Settings → General → Launch at login to start it automatically."
fi
