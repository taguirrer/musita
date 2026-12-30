#!/bin/bash
# Builds the program that reads aloud in the user's own voice (Voice/) and puts it where the app looks
# for it. It is the first of the three things that needs: the others are the model, in `model/`, and the
# voice, in `voice.sealed`, in the same folder. For now they are made by hand, and no release has them.
#
# It downloads the libraries it is made of, about 300 MB, and the part of MLX for the graphics card
# already compiled: compiling it takes Apple's Metal Toolchain, which Xcode doesn't bring.
# Usage: scripts/build-voice.sh      $VOICE_CACHE  where the downloads are kept (default .build/voice)
set -euo pipefail
cd "$(dirname "$0")/.."

DEST="$HOME/Library/Application Support/Musita/ReadingVoice"
WORK="$PWD/.build/voice"
CACHE="${VOICE_CACHE:-$WORK/cache}"
WHERE=(--package-path Voice --scratch-path "$WORK/build" --cache-path "$CACHE")
WHEEL=mlx_metal-0.32.5-py3-none-macosx_27_0_arm64.whl
WHEEL_SHA=4dc95a2960b5431ceb8f6a1bd7621449c09b71c43a4b864c92dbbf7ec8e01570

swift package "${WHERE[@]}" resolve
# Takes a quarter less memory: see the patch.
library="$WORK/build/checkouts/mlx-audio-swift" patch="$PWD/Voice/less-memory.patch"
if ! git -C "$library" apply --reverse --check "$patch" 2>/dev/null; then
    chmod -R u+w "$library/Sources/MLXAudioTTS/Models/Qwen3TTS"
    git -C "$library" apply "$patch"
fi
# The new build system insists on compiling the part for the graphics card.
swift build -c release --build-system native "${WHERE[@]}"

mkdir -p "$CACHE"
sum() { shasum -a 256 "$1" | cut -d' ' -f1; }
if [[ ! -f "$CACHE/$WHEEL" ]]; then
    curl -fL --retry 3 -o "$CACHE/$WHEEL.part" "https://files.pythonhosted.org/packages/dc/a6/e139699af937908de4d570f2ab26c04be6aa16091da814c346186514c694/$WHEEL"
    mv "$CACHE/$WHEEL.part" "$CACHE/$WHEEL"
fi
[[ "$(sum "$CACHE/$WHEEL")" == "$WHEEL_SHA" ]] || { echo "$CACHE/$WHEEL isn't the file expected: delete it" >&2; exit 1; }

mkdir -p "$DEST"
chmod 700 "$DEST"
tmutil addexclusion "$DEST" 2>/dev/null || true
# Written apart and moved in, in case the one there is in use.
unzip -p "$CACHE/$WHEEL" mlx/lib/mlx.metallib > "$DEST/mlx.metallib.new"
cp "$WORK/build/release/musita-voice" "$DEST/musita-voice.new"
strip -S -x "$DEST/musita-voice.new" 2>/dev/null
# The folder of this Mac's Swift toolchain that the build leaves in it.
otool -l "$DEST/musita-voice.new" | awk '$1 == "path" && $2 ~ /^\// && $2 !~ /^\/usr\/lib/ { print $2 }' | sort -u |
    while read -r path; do install_name_tool -delete_rpath "$path" "$DEST/musita-voice.new" 2>/dev/null; done
codesign --force --sign - "$DEST/musita-voice.new"
mv "$DEST/mlx.metallib.new" "$DEST/mlx.metallib"
mv "$DEST/musita-voice.new" "$DEST/musita-voice"
echo "built $DEST/musita-voice"
