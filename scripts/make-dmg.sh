#!/bin/bash
# Makes the disk image Musita is downloaded in: the app, a link to Applications, and the picture
# that says to drag one onto the other.
# Usage: scripts/make-dmg.sh <Musita.app> <out.dmg>
#        scripts/make-dmg.sh --layout <Musita.app>   draws the picture and lays out the window
#            again, into Resources/dmg. Only after changing either: needs uv, which fetches dmgbuild.
set -euo pipefail
cd "$(dirname "$0")/.."

LAYOUT=Resources/dmg
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

if [[ "$1" == "--layout" ]]; then
    mkdir -p "$LAYOUT"
    swift scripts/make-dmg-background.swift "$WORK"
    tiffutil -cathidpicheck "$WORK/background.png" "$WORK/background@2x.png" -out "$LAYOUT/background.tiff" 2>/dev/null
    cat > "$WORK/settings.py" <<PY
files = ["$2"]
symlinks = {"Applications": "/Applications"}
background = "$LAYOUT/background.tiff"
window_rect = ((200, 200), (660, 420))
default_view = "icon-view"
icon_size = 128
text_size = 13
icon_locations = {"Musita.app": (180, 200), "Applications": (480, 200)}
PY
    uv run --quiet --no-project --with dmgbuild==2.0.0 dmgbuild -s "$WORK/settings.py" Musita "$WORK/layout.dmg" >/dev/null
    hdiutil attach -quiet -nobrowse -readonly -mountpoint "$WORK/volume" "$WORK/layout.dmg"
    cp "$WORK/volume/.DS_Store" "$LAYOUT/DS_Store"
    hdiutil detach -quiet "$WORK/volume"
    echo "wrote $LAYOUT"
    exit 0
fi

APP="$1" DMG="$2"
mkdir "$WORK/Musita"
ditto "$APP" "$WORK/Musita/Musita.app"
ln -s /Applications "$WORK/Musita/Applications"
cp "$LAYOUT/background.tiff" "$WORK/Musita/.background.tiff"   # the names the layout looks for
cp "$LAYOUT/DS_Store" "$WORK/Musita/.DS_Store"
rm -f "$DMG"
hdiutil create -quiet -volname Musita -srcfolder "$WORK/Musita" -fs HFS+ -format ULMO "$DMG"
