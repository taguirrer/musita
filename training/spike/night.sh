#!/bin/bash
# The spike's heavy runs, for a night when the Mac is free: a gentler Whisper adapter, then
# Cohere Transcribe 2.0 trained, measured, written into a copy of the installed GGUF and run
# through musita-cli like the app would. Keeps the Mac awake while it runs (caffeinate, on
# power only) and waits for free memory before each training run. Runs only plugged in with the
# lid open: closed on battery the Mac sleeps whatever caffeinate says, and training in its
# short dark wakes takes all night and measures nothing.
#
# Usage: training/spike/night.sh            (from the repository root)
# Log:   ~/Library/Caches/Musita/training-spike/night.log
set -uo pipefail
cd "$(dirname "$0")"

S="$HOME/Library/Caches/Musita/training-spike"
PY="$S/venv/bin/python"
CLI="$(cd ../.. && pwd)/.build/release/musita-cli"
LOG="$S/night.log"
exec >>"$LOG" 2>&1
echo "=== $(date) night run"

free_percent() { memory_pressure | awk -F': ' '/free percentage/ { sub("%", "", $2); print $2 }'; }

awake_enough() {  # on power with the lid open, or say why not and stop
    if ! pmset -g batt | grep -q "AC Power"; then echo "$(date +%T) stopping: on battery"; exit 1; fi
    if ioreg -r -k AppleClamshellState -d 4 | grep -q '"AppleClamshellState" = Yes'; then
        echo "$(date +%T) stopping: lid closed"; exit 1
    fi
}

# Idle apps keep about 60 % of a 16 GB Mac at night; their memory compresses and stays put.
wait_for_memory() {  # up to two hours for 30 % of memory to be free
    awake_enough
    for _ in $(seq 1 24); do
        (( $(free_percent) >= 30 )) && return 0
        echo "$(date +%T) waiting: $(free_percent)% free"
        sleep 300
    done
    echo "$(date +%T) memory never freed up; going on anyway"
}

step() {  # step <name> <command...>
    echo "--- $(date +%T) $1"
    shift
    "$@" 2>&1 | grep -v -E "Loading weights|Warning|deprecated" || echo "!!! failed: $*"
}

caffeinate -i -s -w $$ &

wait_for_memory
step "whisper: train r16, lr 5e-5" "$PY" whisper_spike.py train --name r16-gentle --rank 16 --lr 5e-5 \
    --train 160 --epochs 2 --bf16 --checkpointing --micro 2
step "whisper: eval r16" "$PY" whisper_spike.py eval --name r16-gentle --adapter "$S/adapters/r16-gentle"

wait_for_memory
step "cohere: train r16" "$PY" cohere_spike.py train --name r16 --train 160 --epochs 2 --checkpointing --micro 2
step "cohere: eval r16" "$PY" cohere_spike.py eval --name r16 --adapter "$S/adapters/cohere-r16"
mkdir -p "$S/export"
step "cohere: write GGUF" "$PY" cohere_gguf.py patch --adapter "$S/adapters/cohere-r16" \
    --out "$S/export/cohere-r16-Q8_0.gguf"

# The tuned GGUF through the app's own engine code: a transcribe.cpp home that is the real one
# but for the model.
ASR="$HOME/.local/share/asr"
TEST="$S/asr-test"
rm -rf "$TEST" && mkdir -p "$TEST/models"
ln -s "$ASR/venv" "$TEST/venv"
# Copied, not linked: the engine locator skips a link to a folder. About 10 MB.
for build in "$ASR"/transcribe-*; do cp -R "$build" "$TEST/"; done
ln -s "$S/export/cohere-r16-Q8_0.gguf" "$TEST/models/cohere-transcribe-2.0-Q8_0.gguf"
for which in base tuned; do
    home="$ASR"; [[ $which == tuned ]] && home="$TEST"
    echo "--- $(date +%T) musita-cli cohere $which"
    MUSITA_ASR_HOME="$home" "$CLI" --engine cohere --language es --raw "$S"/wav/es*.wav \
        >"$S/wav/hyp-cohere-$which.txt" 2>>"$LOG" || echo "!!! musita-cli $which failed"
done
"$PY" - <<EOF
import json, common
refs = json.load(open("$S/wav/refs.json"))
for which in ("base", "tuned"):
    hyp = open(f"$S/wav/hyp-cohere-{which}.txt").read().splitlines()
    print(f"musita-cli cohere {which}: {len(hyp)} lines, WER {common.wer(refs[:len(hyp)], hyp):.4f}")
EOF
echo "=== $(date) done"
