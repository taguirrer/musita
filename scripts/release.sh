#!/bin/bash
# Makes the Musita that others download: builds it, signs it with the Developer ID certificate,
# has Apple check it (notarization) and leaves in .build/dist the installer, its SHA-256 and the
# appcast.xml that tells the copies already out there about it.
# It publishes nothing. On GitHub, .github/workflows/release.yml runs it for each version.
# Usage: scripts/release.sh <version> [--beta | --test]      e.g. scripts/release.sh 1.0.0
#   --beta  without an Apple account: signed with "Musita Dev" and not notarized, so macOS blocks
#           it until it is allowed by hand. It updates itself with the betas after it: docs/beta.md.
#   --test  try it all on this Mac: as a beta, but it doesn't mind uncommitted changes nor
#           writes appcast.xml.
#
# Needs, once, on the Mac that makes the release:
#   - a "Developer ID Application" certificate in the keychain (Xcode › Settings › Accounts ›
#     Manage Certificates › +)
#   - the credentials for notarizing, kept in the keychain as "musita-notary":
#       xcrun notarytool store-credentials musita-notary
#     or, where there is no such keychain, an App Store Connect API key in NOTARY_KEY (the path of
#     its .p8 file), NOTARY_KEY_ID and NOTARY_ISSUER.
#   - the key updates are signed with, in the keychain or in UPDATE_KEY_FILE, and its public half
#     in Resources/update-key.pub: see docs/releasing.md.
set -euo pipefail
cd "$(dirname "$0")/.."

stop() { printf 'release: %s\n' "$1" >&2; exit 1; }

VERSION="${1:-}"
KIND="${2:-}"
[[ "$KIND" =~ ^(--beta|--test)?$ ]] || stop "it is --beta or --test, not $KIND"
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || stop "say which version, as in scripts/release.sh 0.9.0"

DIST=.build/dist
APP="$DIST/Musita.app"
DMG="$DIST/Musita-$VERSION.dmg"

[[ "$KIND" == --test || -z "$(git status --porcelain)" ]] || stop "there are uncommitted changes"
[[ "$KIND" == --test || -f Resources/update-key.pub ]] || stop "no Resources/update-key.pub: this version could never be updated (see docs/releasing.md)"
if [[ -n "$KIND" ]]; then
    export SIGN_IDENTITY="Musita Dev"
else
    SIGN_IDENTITY="${SIGN_IDENTITY:-$(security find-identity -v -p codesigning | sed -n 's/.*"\(Developer ID Application: .*\)"$/\1/p' | head -1)}"
    [[ "$SIGN_IDENTITY" == "Developer ID Application"* ]] || stop "no Developer ID Application certificate in the keychain (see the top of this script)"
    export SIGN_IDENTITY
    if [[ -n "${NOTARY_KEY:-}" ]]; then
        CREDENTIALS=(--key "$NOTARY_KEY" --key-id "${NOTARY_KEY_ID:?}" --issuer "${NOTARY_ISSUER:?}")
    else
        CREDENTIALS=(--keychain-profile musita-notary)
    fi
    # Asked now rather than after building.
    xcrun notarytool history "${CREDENTIALS[@]}" >/dev/null || stop "Apple doesn't take the notarization credentials (see the top of this script)"
fi

# Sends a file to Apple and waits; says why if it is turned down.
notarize() {
    local answer id
    answer="$(xcrun notarytool submit "$1" "${CREDENTIALS[@]}" --wait --output-format json)" || true
    id="$(plutil -extract id raw - <<<"$answer" 2>/dev/null)" || stop "couldn't send $1 to Apple: $answer"
    if [[ "$(plutil -extract status raw - <<<"$answer")" != "Accepted" ]]; then
        xcrun notarytool log "$id" "${CREDENTIALS[@]}" >&2 || true
        stop "Apple turned down $1"
    fi
}

echo "1/4 Tests"
mkdir -p .build
swift test > .build/release-tests.log 2>&1 || { grep -E "✘|error:" .build/release-tests.log >&2 || true; stop "the tests don't pass (.build/release-tests.log)"; }
tail -1 .build/release-tests.log

echo "2/4 The app"
rm -rf "$DIST"
mkdir -p "$DIST"
scripts/build-app.sh --release "$VERSION" ${KIND:+--beta} | tail -2
codesign --verify --strict --deep "$APP"
# The frameworks come built, with the folders of whoever built them: on GitHub, the same as here.
if grep -rqaF --exclude-dir=Frameworks "$HOME" "$APP"; then stop "something in the app names a folder of this Mac"; fi
if [[ -z "$KIND" ]]; then
    # On its own too, so that it opens without a connection once it is out of the installer.
    ditto -c -k --keepParent "$APP" "$DIST/app.zip"
    notarize "$DIST/app.zip"
    rm "$DIST/app.zip"
    xcrun stapler staple -q "$APP"
fi

echo "3/4 The installer"
scripts/make-dmg.sh "$APP" "$DMG"
if [[ -z "$KIND" ]]; then
    codesign --sign "$SIGN_IDENTITY" --timestamp "$DMG"
    notarize "$DMG"
    xcrun stapler staple -q "$DMG"
fi
# After stapling, which changes the image and so its signature.
[[ "$KIND" == --test ]] || scripts/make-appcast.sh "$APP" "$DMG"

echo "4/4 As another Mac will see it"
hdiutil verify -quiet "$DMG"
if [[ -z "$KIND" ]]; then
    spctl --assess --type execute --verbose "$APP"
    spctl --assess --type open --context context:primary-signature --verbose "$DMG"
else
    echo "    not notarized: other Macs block it until it is allowed by hand (docs/beta.md)"
fi
(cd "$DIST" && shasum -a 256 "$(basename "$DMG")" | tee "$(basename "$DMG").sha256")
echo "made $DMG ($(( $(stat -f %z "$DMG") / 1000000 )) MB)"
