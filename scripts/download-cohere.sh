#!/bin/bash
# Downloads the Cohere Transcribe 2.0 model (Q8_0, 2.4 GB) for transcribe.cpp into the models/
# folder the app reads it from, and checks it against its published checksum. The app
# downloads it by itself: this is for using musita-cli without it.
# Usage: scripts/download-cohere.sh
#   Folder: $MUSITA_ASR_HOME/models, else the app's asrHome setting, else ~/.local/share/asr/models
set -euo pipefail

FILE=cohere-transcribe-2.0-Q8_0.gguf
SHA256=5541edf296d1c2eac72aa299d653ad750dc1161c8986e1a3df560c3f1507d9ca
URL="https://huggingface.co/handy-computer/cohere-transcribe-2.0-gguf/resolve/main/$FILE"

ASR="${MUSITA_ASR_HOME:-$(defaults read io.github.taguirrer.musita asrHome 2>/dev/null || echo "$HOME/.local/share/asr")}"
DEST="${ASR/#\~/$HOME}/models"
mkdir -p "$DEST"

if [[ -f "$DEST/$FILE" ]]; then
    echo "already there: $FILE"
    exit 0
fi

echo "downloading Cohere Transcribe 2.0, Q8_0 (2.4 GB)"
curl --fail --location --progress-bar --output "$DEST/$FILE.part" "$URL"
echo "checking it"
if ! echo "$SHA256  $DEST/$FILE.part" | shasum -a 256 --check --status; then
    rm -f "$DEST/$FILE.part"
    printf '\nThe download of %s does not match its checksum, so it was deleted.\nRun this again.\n' "$FILE" >&2
    exit 1
fi
mv "$DEST/$FILE.part" "$DEST/$FILE"
echo "downloaded $FILE"
