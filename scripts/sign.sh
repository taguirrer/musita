#!/bin/bash
# Signs an app bundle with a stable identity so macOS keeps its permissions (Microphone,
# Accessibility) across rebuilds. Falls back to ad-hoc signing if the identity isn't in the keychain.
# Usage: scripts/sign.sh [--hardened] <bundle.app>      Identity: $SIGN_IDENTITY (default "Musita Dev")
#   --hardened  as Apple asks of an app that others download: with the hardened runtime and only
#               the entitlements in Resources/Musita.entitlements. Fails without the identity.
set -euo pipefail

HARDENED=""
if [[ "$1" == "--hardened" ]]; then HARDENED=1; shift; fi
APP="$1"
IDENTITY="${SIGN_IDENTITY:-Musita Dev}"
# The certificate made when the app was called Susurro is as good, and changing it would lose the permissions.
if [[ "$IDENTITY" == "Musita Dev" ]] && ! security find-certificate -c "$IDENTITY" >/dev/null 2>&1 &&
    security find-certificate -c "Susurro Dev" >/dev/null 2>&1; then IDENTITY="Susurro Dev"; fi

# What is inside the bundle has to be signed before it.
SPARKLE="$APP/Contents/Frameworks/Sparkle.framework/Versions/B"
HELPERS=("$SPARKLE/Autoupdate" "$SPARKLE/Updater.app" "$APP"/Contents/Frameworks/*.framework)
[[ -f "$APP/Contents/MacOS/musita-mcp" ]] && HELPERS+=("$APP/Contents/MacOS/musita-mcp")

if ! security find-certificate -c "$IDENTITY" >/dev/null 2>&1; then
    [[ -z "$HARDENED" ]] || { echo "no '$IDENTITY' certificate in the keychain" >&2; exit 1; }
    codesign --force --sign - --timestamp=none ${HELPERS[@]+"${HELPERS[@]}"} "$APP"
    echo "signed ad-hoc (no '$IDENTITY' certificate: permissions will be asked again after each rebuild)"
elif [[ -z "$HARDENED" ]]; then
    codesign --force --sign "$IDENTITY" --timestamp=none ${HELPERS[@]+"${HELPERS[@]}"} "$APP"
    echo "signed with '$IDENTITY'"
else
    ENTITLEMENTS="$(mktemp -d)"
    trap 'rm -rf "$ENTITLEMENTS"' EXIT
    cp "$(dirname "$0")/../Resources/Musita.entitlements" "$ENTITLEMENTS/app.plist"
    plutil -create xml1 "$ENTITLEMENTS/helper.plist"
    TIMESTAMP=--timestamp
    if [[ "$IDENTITY" != "Developer ID Application"* ]]; then
        # Only to try a release on this Mac: without an Apple team, the hardened runtime refuses
        # to load the engines.
        TIMESTAMP=--timestamp=none
        for file in app helper; do
            plutil -insert 'com\.apple\.security\.cs\.disable-library-validation' -bool YES "$ENTITLEMENTS/$file.plist"
        done
    fi
    options=(--force --sign "$IDENTITY" --options runtime "$TIMESTAMP")
    codesign "${options[@]}" "$SPARKLE/Autoupdate" "$SPARKLE/Updater.app" "$APP"/Contents/Frameworks/*.framework
    codesign "${options[@]}" --entitlements "$ENTITLEMENTS/helper.plist" "$APP/Contents/MacOS/musita-mcp"
    codesign "${options[@]}" --entitlements "$ENTITLEMENTS/app.plist" "$APP"
    echo "signed with '$IDENTITY', hardened"
fi
