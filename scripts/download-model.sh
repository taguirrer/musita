#!/bin/bash
# Downloads a Whisper model for whisper.cpp, and the Silero voice-activity model, into
# ~/Library/Application Support/Musita/Models, each from a fixed revision and checked against its
# checksum, as the app does (Sources/Engines/ModelCatalog.swift has the same ones). The app
# downloads them by itself: this is for using musita-cli without it.
# Usage: scripts/download-model.sh [model]     model: large-v3-turbo (default, 1.6 GB),
#        large-v3 (3.1 GB), medium (1.5 GB), small (488 MB), base (148 MB)
set -euo pipefail

MODEL="${1:-large-v3-turbo}"
DEST="$HOME/Library/Application Support/Musita/Models"
VAD=ggml-silero-v6.2.0.bin

case "$MODEL" in
    large-v3-turbo) SHA256=1fc70f774d38eb169993ac391eea357ef47c88757ef72ee5943879b7e8e2bc69 ;;
    large-v3) SHA256=64d182b440b98d5203c4f9bd541544d84c605196c4f7b845dfa11fb23594d1e2 ;;
    medium) SHA256=6c14d5adee5f86394037b4e4e8b59f1673b6cee10e3cf0b11bbdbee79c156208 ;;
    small) SHA256=1be3a9b2063867b937e64e2ec7483364a79917e157fa98c5d94b5c1fffea987b ;;
    base) SHA256=60ed5bc3dd14eea856493d334349b405782ddcaf0028d4b5df4088345fba2efe ;;
    *) echo "unknown model '$MODEL': it is large-v3-turbo, large-v3, medium, small or base" >&2; exit 2 ;;
esac
mkdir -p "$DEST"

fetch() {  # fetch <url> <file> <sha256>
    if [[ -f "$DEST/$2" ]]; then
        echo "already there: $2"
    else
        curl --fail --location --progress-bar --output "$DEST/$2.part" "$1"
        if ! echo "$3  $DEST/$2.part" | shasum -a 256 --check --status; then
            rm -f "$DEST/$2.part"
            printf '\nThe download of %s does not match its checksum, so it was deleted.\nRun this again.\n' "$2" >&2
            exit 1
        fi
        mv "$DEST/$2.part" "$DEST/$2"
        echo "downloaded $2"
    fi
}

fetch "https://huggingface.co/ggerganov/whisper.cpp/resolve/5359861c739e955e79d9a303bcbc70fb988958b1/ggml-$MODEL.bin" "ggml-$MODEL.bin" "$SHA256"
fetch "https://huggingface.co/ggml-org/whisper-vad/resolve/9ffd54a1e1ee413ddf265af9913beaf518d1639b/$VAD" "$VAD" \
    2aa269b785eeb53a82983a20501ddf7c1d9c48e33ab63a41391ac6c9f7fb6987
