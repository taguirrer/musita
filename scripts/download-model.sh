#!/bin/bash
# Downloads a Whisper model for whisper.cpp, and the Silero voice-activity model, into
# ~/Library/Application Support/Musita/Models. The app downloads them by itself: this is for
# using musita-cli without it.
# Usage: scripts/download-model.sh [model]     model: large-v3-turbo (default, 1.6 GB),
#        large-v3 (3.1 GB), medium (1.5 GB), small (488 MB), base (148 MB)
set -euo pipefail

MODEL="${1:-large-v3-turbo}"
DEST="$HOME/Library/Application Support/Musita/Models"
VAD=ggml-silero-v6.2.0.bin
mkdir -p "$DEST"

fetch() {  # fetch <url> <file>
    if [[ -f "$DEST/$2" ]]; then
        echo "already there: $2"
    else
        curl --fail --location --progress-bar --output "$DEST/$2.part" "$1"
        mv "$DEST/$2.part" "$DEST/$2"
        echo "downloaded $2"
    fi
}

fetch "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-$MODEL.bin" "ggml-$MODEL.bin"
fetch "https://huggingface.co/ggml-org/whisper-vad/resolve/main/$VAD" "$VAD"
