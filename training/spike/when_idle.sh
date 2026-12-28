#!/bin/bash
# Runs a command once nobody is using the Mac, and stops it when someone comes back: a 16 GB Mac
# can't train and be worked on at once. Needs power, the lid open, ten minutes without keyboard
# or mouse, 30 % of memory free and no other training running. A stopped run is started again at
# the next chance (user_spike.py goes on where it was); gives up after a day. Keeps the Mac awake (on power only) while it waits and runs.
#
# START_AT="14:00" waits for that time today first; IDLE=60 asks for one minute unused, not ten.
#
# Usage: nohup training/spike/when_idle.sh <name> <command...> &      (kill its pid to cancel)
# Writes <name>.log, and <name>.done with the exit code, in ~/Library/Caches/Musita/training-spike
set -uo pipefail
S="$HOME/Library/Caches/Musita/training-spike"
name="$1"; shift
needed="${IDLE:-600}"
start=0
if [[ -n ${START_AT:-} ]]; then start=$(date -j -f "%Y-%m-%d %H:%M:%S" "$(date +%F) $START_AT:00" +%s) || exit 64; fi
rm -f "$S/$name.done"
exec >>"$S/$name.log" 2>&1

idle() { ioreg -c IOHIDSystem | awk '/"HIDIdleTime"/ { print int($NF / 1e9); exit }'; }
free_percent() { memory_pressure | awk -F': ' '/free percentage/ { sub("%", "", $2); print $2 }'; }
can_run() {
    pmset -g batt | grep -q "AC Power" && ! ioreg -r -k AppleClamshellState -d 4 | grep -q '"AppleClamshellState" = Yes'
}
other_training() { pgrep -if 'python.* (long|cohere|whisper|user)_spike\.py' | grep -qvx "${child:-none}"; }  # two don't fit in memory
finish() { echo "$1" >"$S/$name.done"; exit "$1"; }

child=""
trap '[[ -n $child ]] && kill "$child" 2>/dev/null; echo "$(date +%T) cancelled"; finish 130' TERM INT
caffeinate -s -w $$ &
echo "=== $(date) waiting for the Mac to be free${START_AT:+, from $START_AT}"
deadline=$((SECONDS + 86400))
while (( SECONDS < deadline )); do
    if (( $(date +%s) < start )); then sleep 10; continue; fi
    if ! can_run || (( $(idle) < needed || $(free_percent) < 30 )) || other_training; then sleep 10; continue; fi
    echo "--- $(date +%T) starting"
    "$@" &
    child=$!
    while kill -0 "$child" 2>/dev/null; do
        sleep 5
        if ! can_run || (( $(idle) < 30 )); then
            kill "$child" 2>/dev/null; wait "$child" 2>/dev/null; child=""
            echo "--- $(date +%T) stopped: the Mac is in use"
            continue 2
        fi
        if other_training; then
            kill "$child" 2>/dev/null; wait "$child" 2>/dev/null; child=""
            echo "--- $(date +%T) stopped: another training started"
            continue 2
        fi
    done
    wait "$child"; code=$?
    echo "=== $(date) done, exit $code"
    finish "$code"
done
echo "=== $(date) gave up: the Mac was never free"
finish 75
