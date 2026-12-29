#!/bin/bash
# Builds the menu bar app. Models stay outside the bundle (see README, "Engines").
# Usage: scripts/build-app.sh [--install | --install-only | --release <version> [--beta]]
#   --install       build, then copy it to ~/Applications and relaunch it
#   --install-only  don't build: copy the last build (.build/Musita.app) and relaunch it.
#                   The app's own updater uses this once it has built a new version.
#   --release <version>  build the app others download, into .build/dist: scripts/release.sh
#                   calls it. It has its version and no source checkout, so it doesn't try to
#                   update itself from one, and nothing in it names this Mac's folders.
#                   With --beta it says so and looks for its updates among the betas.
#
# Any other bundle records which checkout and commit it was built from (MusitaSourceCheckout and
# MusitaSourceCommit in Info.plist), so the app can update itself from that checkout.
set -euo pipefail
cd "$(dirname "$0")/.."

# In .build because Spotlight skips hidden folders: anywhere else, the build shows up in it as a
# second Musita next to the installed one.
APP=.build/Musita.app
RELEASE=""
if [[ "${1:-}" == "--release" ]]; then
    RELEASE="${2:?which version?}"
    FEED=latest/download BETA=""
    if [[ "${3:-}" == "--beta" ]]; then FEED=download/beta BETA=1; fi
    APP=.build/dist/Musita.app
fi

if [[ "${1:-}" != "--install-only" ]]; then
    # The app last: each build leaves in .build/release only the frameworks its product uses.
    swift build -c release --product musita-mcp
    swift build -c release --product Musita
    rm -rf "$APP"
    [[ -n "$RELEASE" ]] || rm -rf build/Susurro.app .build/Susurro.app   # its former place and name
    mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Frameworks"
    cp .build/release/Musita "$APP/Contents/MacOS/Musita"
    cp .build/release/musita-mcp "$APP/Contents/MacOS/musita-mcp"   # started by AI assistants
    cp Resources/Musita-Info.plist "$APP/Contents/Info.plist"
    cp -R Resources/es.lproj Resources/en.lproj "$APP/Contents/Resources/"
    # The programs that train on the user's voice: see Sources/Musita/TrainingPieces.swift.
    mkdir "$APP/Contents/Resources/Training"
    cp training/night/{prepare,train,cohere,whisper}.py training/night/requirements.txt "$APP/Contents/Resources/Training/"
    if [[ -n "$RELEASE" ]]; then
        plutil -replace CFBundleShortVersionString -string "$RELEASE" "$APP/Contents/Info.plist"
        # Has to grow with each version: updates are told apart by it.
        plutil -replace CFBundleVersion -string "$(git rev-list --count HEAD)" "$APP/Contents/Info.plist"
        plutil -insert MusitaSourceCommit -string "$(git rev-parse HEAD)" "$APP/Contents/Info.plist"
        [[ -z "$BETA" ]] || plutil -insert MusitaBeta -bool YES "$APP/Contents/Info.plist"
        # Where its updates are (see ReleaseUpdater). They are only taken if signed with the key
        # this is the public half of; without it the app has none. docs/releasing.md says how to make it.
        if [[ -f Resources/update-key.pub ]]; then
            plutil -insert SUFeedURL -string "https://github.com/taguirrer/musita/releases/$FEED/appcast.xml" "$APP/Contents/Info.plist"
            plutil -insert SUPublicEDKey -string "$(tr -d '[:space:]' < Resources/update-key.pub)" "$APP/Contents/Info.plist"
            plutil -insert SURequireSignedFeed -bool YES "$APP/Contents/Info.plist"
            plutil -insert SUVerifyUpdateBeforeExtraction -bool YES "$APP/Contents/Info.plist"
            plutil -insert SUEnableAutomaticChecks -bool YES "$APP/Contents/Info.plist"   # it isn't asked: Settings has the switch
            plutil -insert SUAutomaticallyUpdate -bool YES "$APP/Contents/Info.plist"
            plutil -insert SUScheduledCheckInterval -integer 21600 "$APP/Contents/Info.plist"
        fi
    elif git rev-parse --git-dir >/dev/null 2>&1; then
        plutil -insert MusitaSourceCheckout -string "$(pwd -P)" "$APP/Contents/Info.plist"
        plutil -insert MusitaSourceCommit -string "$(git rev-parse HEAD)" "$APP/Contents/Info.plist"
    fi
    # The engines, as their projects publish them (see Package.swift), without the Intel half
    # and the headers.
    for name in whisper CTranscribe; do
        framework="$APP/Contents/Frameworks/$name.framework"
        cp -R ".build/release/$name.framework" "$framework"
        lipo -thin arm64 "$framework/Versions/A/$name" -output "$framework/Versions/A/$name.arm64"
        mv "$framework/Versions/A/$name.arm64" "$framework/Versions/A/$name"
        rm -rf "$framework"/{Headers,Modules} "$framework"/Versions/A/{Headers,Modules}
    done
    # Sparkle updates a downloaded app. Its XPC services are only for sandboxed apps.
    framework="$APP/Contents/Frameworks/Sparkle.framework"
    cp -R .build/release/Sparkle.framework "$framework"
    rm -rf "$framework"/{Headers,PrivateHeaders,Modules,XPCServices} "$framework"/Versions/B/{Headers,PrivateHeaders,Modules,XPCServices}
    for binary in Sparkle Autoupdate Updater.app/Contents/MacOS/Updater; do
        lipo -thin arm64 "$framework/Versions/B/$binary" -output "$framework/Versions/B/$binary.arm64"
        mv "$framework/Versions/B/$binary.arm64" "$framework/Versions/B/$binary"
    done
    # Folders of this Mac (the Swift toolchain) that the build leaves in the programs.
    for program in Musita musita-mcp; do
        otool -l "$APP/Contents/MacOS/$program" | awk '$1 == "path" && $2 ~ /^\// && $2 !~ /^\/usr\/lib/ { print $2 }' | sort -u |
            while read -r path; do install_name_tool -delete_rpath "$path" "$APP/Contents/MacOS/$program"; done
    done
    if [[ -n "$RELEASE" ]]; then
        # The symbols have the path of every source file. They are kept apart, to read crash reports.
        for program in Musita musita-mcp; do
            dsymutil "$APP/Contents/MacOS/$program" -o ".build/dist/$program.dSYM" 2>/dev/null
            strip -S -x "$APP/Contents/MacOS/$program" 2>/dev/null
        done
    fi
    cp Resources/ThirdPartyLicenses.txt "$APP/Contents/Resources/"
    cp Resources/AppIcon.icns "$APP/Contents/Resources/"   # drawn by scripts/make-icon.swift
    scripts/sign.sh ${RELEASE:+--hardened} "$APP"
    echo "built $APP"
fi

if [[ "${1:-}" == "--install" || "${1:-}" == "--install-only" ]]; then
    [[ -d "$APP" ]] || { echo "no $APP to install: run scripts/build-app.sh first" >&2; exit 1; }
    DEST="$HOME/Applications/Musita.app"
    # Copied next to it first, so a failed copy leaves the running app alone.
    mkdir -p "$HOME/Applications"
    rm -rf "$DEST.new"
    cp -R "$APP" "$DEST.new"
    # Asked to quit (SIGTERM), the app closes as if quit from its menu: what it was watching
    # is learned and saved first. It gets a while for that, then it is made to go. While it
    # finishes a dictation it keeps touching .finishing, and is waited for however long it takes.
    # -a: when the app's own updater runs this, the app is an ancestor of pkill, which would
    # otherwise skip it: the app would stay open, on the old version, saying it is updating.
    # It may still be running under its former name, Susurro, which is a link to this folder once moved.
    FINISHING="$HOME/Library/Application Support/Musita/.finishing"
    [[ -d "$(dirname "$FINISHING")" ]] || FINISHING="$HOME/Library/Application Support/Susurro/.finishing"
    RUNNING='^(Musita|Susurro)$'
    if pkill -a "$RUNNING" 2>/dev/null; then
        waited=0 told=""
        while pgrep -a "$RUNNING" >/dev/null && (( waited < 75 )); do
            sleep 0.2
            if [[ -n "$(find "$FINISHING" -mtime -10s 2>/dev/null)" ]]; then
                [[ -n "$told" ]] || echo "waiting for the dictation under way to end"
                told=1
                waited=0
            fi
            waited=$(( waited + 1 ))
        done
        pkill -9 -a "$RUNNING" 2>/dev/null && sleep 0.5 || true
    fi
    rm -rf "$DEST"
    mv "$DEST.new" "$DEST"
    # The app as it was called before: this one takes over its history and settings when it opens.
    rm -rf "$HOME/Applications/Susurro.app"
    open "$DEST"
    echo "installed and launched $DEST"
fi
