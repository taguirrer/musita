#!/bin/bash
# Installs Musita from this checkout: checks what the Mac needs, makes the signing certificate,
# and builds the app into ~/Applications and opens it. The engines come with the build (see
# Package.swift); the app itself downloads the model the user picks.
#
# If something is missing it stops and says what; it never changes the source to work around
# it. Safe to run again: every step skips what is already done.
#
# Usage: scripts/install.sh [--no-cert]
#   --no-cert  don't create the "Musita Dev" certificate in the login keychain (macOS will
#              then ask for Microphone and Accessibility again after every rebuild)
set -euo pipefail
cd "$(dirname "$0")/.."

CERT=1
for arg in "$@"; do
    case "$arg" in
        --no-cert) CERT=0 ;;
        *) echo "unknown option: $arg (see the top of scripts/install.sh)" >&2; exit 2 ;;
    esac
done

stop() {  # stop <what is wrong> <what to do>
    printf '\nCannot install Musita: %s\n%s\n' "$1" "$2" >&2
    exit 1
}

# 1.2.3 -> 1002003, to compare versions as numbers
number() { echo "$1" | awk -F. '{ printf "%d%03d%03d\n", $1, $2, $3 }'; }

echo "1/3 Checking this Mac"
[[ "$(uname -m)" == "arm64" ]] || stop "this Mac has an Intel processor." \
    "Musita runs its models on Apple Silicon (M1 or later)."

MACOS="$(sw_vers -productVersion)"
(( $(number "$MACOS") >= $(number 14.2) )) || stop "this Mac runs macOS $MACOS." \
    "Musita needs macOS 14.2 or later."

xcrun --find swift >/dev/null 2>&1 || stop "there is no Swift compiler." \
    "Install Xcode 26 or later from the App Store, or its Command Line Tools with: xcode-select --install"

SDK="$(xcrun --sdk macosx --show-sdk-version 2>/dev/null || echo 0)"
(( ${SDK%%.*} >= 26 )) || stop "the macOS SDK here is version $SDK, and Musita needs 26 or later." \
    "Its window and pill are Liquid Glass, which older SDKs don't have. Update Xcode (or the Command Line Tools) to 26 or later and run this again. The code doesn't need changing."

echo "    Apple Silicon, macOS $MACOS, SDK $SDK"

echo "2/3 Signing certificate"
if (( CERT )); then
    scripts/make-cert.sh | sed 's/^/    /'
else
    echo "    skipped (--no-cert)"
fi

echo "3/3 Building and installing the app"
scripts/build-app.sh --install | sed 's/^/    /'

cat <<'DONE'

Musita is installed in ~/Applications and running: look for the pill icon in the menu bar.

Its window takes it from there: choose a model to download, allow the
microphone, hold Right Command and speak. The text is left on the clipboard, for ⌘V.

Musita can also paste it for you. That takes one more permission, which the window explains.
DONE
