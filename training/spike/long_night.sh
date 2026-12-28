#!/bin/bash
# Runs long_spike.py unattended: does training on the dictations over 30 s help? Starts when
# there is memory free, and when the run stops for lack of it, waits and goes on from there.
# Close the big apps first. Runs only plugged in with the lid open, as night.sh, and keeps the
# Mac awake meanwhile. Gives up after ten hours; started again, it goes on where it was.
#
# Usage: training/spike/long_night.sh       (it detaches: the Terminal window can be closed)
# Log:   ~/Library/Caches/Musita/training-spike/long.log
set -uo pipefail
cd "$(dirname "$0")"

S="$HOME/Library/Caches/Musita/training-spike"
PY="${PY:-$S/venv/bin/python}"
LOG="${LOG:-$S/long.log}"
PAUSE="${PAUSE:-300}"  # seconds between tries
FREE="${FREE:-30}"     # % of memory that has to be free to start

if [[ "${1:-}" != "--here" ]]; then
    if pgrep -i -f 'python.* long_spike\.py|long_night\.sh --here' >/dev/null; then
        echo "It is already running. Log: $LOG"; exit 1
    fi
    nohup "./$(basename "$0")" --here >>"$LOG" 2>&1 </dev/null &
    echo "Started; this window can be closed. Log: $LOG"
    exit 0
fi

echo "=== $(date) long dictations"
caffeinate -i -s -w $$ &
END=$(( $(date +%s) + 10 * 3600 ))

why_not() {  # why it can't run now, if it can't
    pmset -g batt | grep -q "AC Power" || { echo "on battery"; return; }
    ! ioreg -r -k AppleClamshellState -d 4 | grep -q '"AppleClamshellState" = Yes' || { echo "lid closed"; return; }
    local free; free=$(memory_pressure | awk -F': ' '/free percentage/ { sub("%", "", $2); print $2 }')
    (( free >= FREE )) || echo "$free % of memory free"
}

while (( $(date +%s) < END )); do
    reason=$(why_not)
    if [[ -n "$reason" ]]; then
        echo "$(date +%T) waiting: $reason"
        sleep "$PAUSE"
        continue
    fi
    nice -n 5 "$PY" -W ignore long_spike.py 2>&1 | grep --line-buffered -v -E "Loading weights|Warning|warn|\[transformers\]|MallocStackLogging"
    code=${PIPESTATUS[0]}
    case $code in
        0) echo "=== $(date) done"; exit 0 ;;
        3) sleep "$PAUSE" ;;  # out of memory: what was measured is saved
        *) echo "!!! $(date) failed with code $code"; exit "$code" ;;
    esac
done
echo "=== $(date) gave up after ten hours; run it again to go on"
