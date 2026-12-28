#!/bin/bash
# Writes appcast.xml, where downloaded copies of Musita look for a new version, next to the disk
# image it announces, and signs both with the update key. It goes in the GitHub release with it.
# Usage: scripts/make-appcast.sh <Musita.app> <Musita-x.y.z.dmg>
#   The key is the one docs/releasing.md says how to make, in the keychain; or, where there is
#   none, the file in UPDATE_KEY_FILE. DOWNLOAD_URL is the folder the image will be in, if not
#   the release's.
set -euo pipefail

APP="$1" DMG="$2"
info() { plutil -extract "$1" raw "$APP/Contents/Info.plist"; }
VERSION="$(info CFBundleShortVersionString)"
PAGE="https://github.com/taguirrer/musita/releases"
APPCAST="$(dirname "$DMG")/appcast.xml"
# Each version has its release on GitHub; the betas share one.
TAG="v$VERSION" TITLE="Musita $VERSION"
if [[ "$(info MusitaBeta 2>/dev/null)" == true ]]; then TAG=beta TITLE="$TITLE beta"; fi

SIGN="$(find "$(dirname "$0")/../.build/artifacts" -path '*/Sparkle/bin/sign_update' | head -1)"
[[ -x "$SIGN" ]] || { echo "no sign_update: run swift build first" >&2; exit 1; }
if [[ -n "${UPDATE_KEY_FILE:-}" ]]; then KEY=(--ed-key-file "$UPDATE_KEY_FILE"); else KEY=(--account susurro); fi

SIGNATURE="$("$SIGN" "${KEY[@]}" "$DMG")"   # sparkle:edSignature="…" length="…"
# Signed with any other key, this version could never be updated.
swift "$(dirname "$0")/check-update-signature.swift" "$DMG" "$("$SIGN" "${KEY[@]}" -p "$DMG")" "$(info SUPublicEDKey)" ||
    { echo "the update key isn't the one Resources/update-key.pub is the public half of" >&2; exit 1; }
cat > "$APPCAST" <<XML
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
    <channel>
        <title>Musita</title>
        <item>
            <title>$TITLE</title>
            <pubDate>$(LC_ALL=C date -u '+%a, %d %b %Y %H:%M:%S +0000')</pubDate>
            <link>$PAGE/tag/$TAG</link>
            <sparkle:fullReleaseNotesLink>$PAGE</sparkle:fullReleaseNotesLink>
            <sparkle:version>$(info CFBundleVersion)</sparkle:version>
            <sparkle:shortVersionString>$VERSION</sparkle:shortVersionString>
            <sparkle:minimumSystemVersion>$(info LSMinimumSystemVersion)</sparkle:minimumSystemVersion>
            <enclosure url="${DOWNLOAD_URL:-$PAGE/download/$TAG}/$(basename "$DMG")" type="application/octet-stream" $SIGNATURE/>
        </item>
    </channel>
</rss>
XML
"$SIGN" "${KEY[@]}" "$APPCAST" >/dev/null
echo "wrote $APPCAST"
