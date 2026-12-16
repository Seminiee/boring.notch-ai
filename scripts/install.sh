#!/bin/bash
# Build this fork in Release and install it as /Applications/Boring Notch AI.app.
#
#   scripts/install.sh            # build, install, launch
#   scripts/install.sh --no-launch
#
# - Signs with the local certificate from scripts/setup-signing.sh when it exists, so macOS keeps
#   Calendar / Accessibility permissions across rebuilds. Without it, signs ad hoc ("Sign to Run
#   Locally"): works, but every reinstall asks for those permissions again.
#   No Apple developer account is needed either way.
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

SIGN_NAME="Boring Notch AI Local Signing"
SIGN_ARGS=()
if security find-identity -v -p codesigning | grep -q "\"$SIGN_NAME\""; then
    echo "==> Signing with \"$SIGN_NAME\" (permissions are kept across reinstalls)"
    # Command-line settings override the project's (including its macOS-only "-" identity).
    SIGN_ARGS=(CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM= "CODE_SIGN_IDENTITY=$SIGN_NAME")
else
    echo "==> No local signing certificate; signing ad hoc. Run scripts/setup-signing.sh once so"
    echo "    macOS stops asking for Calendar / Accessibility access after every reinstall."
fi

BUILD_DIR=$(mktemp -d "${TMPDIR:-/tmp}/boringnotch-ai-build-XXXXXX")
echo "==> Building Release (this takes about a minute)…"
if ! xcodebuild -project "$REPO/boringNotch.xcodeproj" -scheme boringNotch -configuration Release \
        -destination 'platform=macOS' -derivedDataPath "$BUILD_DIR" ENABLE_HARDENED_RUNTIME=NO \
        ${SIGN_ARGS[@]+"${SIGN_ARGS[@]}"} build > "$BUILD_DIR/build.log" 2>&1; then
    grep -E "error:" "$BUILD_DIR/build.log" | head -20 >&2
    echo "Build failed. Full log: $BUILD_DIR/build.log" >&2
    exit 1
fi
BUILT="$BUILD_DIR/Build/Products/Release/Boring Notch.app"
[[ -d "$BUILT" ]] || { echo "Built app not found at $BUILT" >&2; exit 1; }
built_id=$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$BUILT/Contents/Info.plist")
[[ "$built_id" == "$BUNDLE_ID" ]] || { echo "Unexpected bundle id $built_id" >&2; exit 1; }
if (( ${#SIGN_ARGS[@]} )) && ! codesign -dr - "$BUILT" 2>&1 | grep -q "certificate leaf"; then
    echo "The build is not signed with \"$SIGN_NAME\"; permissions would be asked again. Not installing." >&2
    exit 1
fi

if [[ -d "$DEST" ]]; then
    existing_id=$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$DEST/Contents/Info.plist" 2>/dev/null || echo "")
    if [[ "$existing_id" != "$BUNDLE_ID" ]]; then
        echo "$DEST exists but is not this fork ($existing_id). Not replacing it." >&2
        exit 1
    fi
fi

echo "==> Verifying the new build's signature…"
STAGE="/Applications/.Boring Notch AI.installing.app"
BACKUP="/Applications/.Boring Notch AI.previous.app"
[[ -e "$STAGE" ]] && { echo "Leftover $STAGE from an earlier run; remove it and retry." >&2; exit 1; }
[[ -e "$BACKUP" ]] && { echo "Leftover $BACKUP from an interrupted install; check it, remove it and retry." >&2; exit 1; }
ditto "$BUILT" "$STAGE"
if ! codesign --verify --deep --strict "$STAGE"; then
    echo "Signature check failed; the installed app was not changed. Staged copy: $STAGE" >&2
    exit 1
fi

echo "==> Quitting this fork (the original boring.notch is left running)…"
osascript -e "tell application id \"$BUNDLE_ID\" to quit" >/dev/null 2>&1 || true
sleep 1
pkill -f "/Boring Notch AI\.app/Contents/MacOS/Boring Notch" 2>/dev/null || true
# Its music helper (perl mediaremote-adapter) can outlive a killed app; only this fork's copy.
pkill -f "/Boring Notch AI\.app/Contents/Resources/mediaremote-adapter\.pl" 2>/dev/null || true

echo "==> Installing to $DEST"
if [[ -d "$DEST" ]]; then
    mv "$DEST" "$BACKUP"
fi
if ! mv "$STAGE" "$DEST"; then
    echo "Could not move the new build into place." >&2
    [[ -d "$BACKUP" && ! -e "$DEST" ]] && mv "$BACKUP" "$DEST" && echo "Previous version restored." >&2
    exit 1
fi

restore_previous() {
    echo "Restoring the previous version…" >&2
    pkill -f "/Boring Notch AI\.app/Contents/MacOS/Boring Notch" 2>/dev/null || true
    if [[ -d "$BACKUP" ]]; then
        mv "$DEST" "/Applications/.Boring Notch AI.failed.app"
        mv "$BACKUP" "$DEST"
        echo "Previous version restored. The failed build is at /Applications/.Boring Notch AI.failed.app" >&2
    fi
}

echo "==> Installed $(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$DEST/Contents/Info.plist") from $(git -C "$REPO" rev-parse --short HEAD)"
if [[ "$LAUNCH" == 1 ]]; then
    if ! open "$DEST"; then
        echo "Could not launch $DEST." >&2
        restore_previous
        exit 1
    fi
    sleep 5
    if ! pgrep -f "/Boring Notch AI\.app/Contents/MacOS/Boring Notch" >/dev/null; then
        echo "The app quit right after launch. See ~/Library/Logs/DiagnosticReports/Boring Notch-*.ips" >&2
        restore_previous
        exit 1
    fi
    echo "==> Launched. Open the notch's AI tab and click Allow once; turn on Settings → General → Launch at login."
fi
# Only now that the new version is in place (and running, if launched) is the old one removed.
if [[ -d "$BACKUP" ]]; then
    rm -rf "/Applications/.Boring Notch AI.previous.app"
fi
