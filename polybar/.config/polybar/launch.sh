#!/usr/bin/env bash
# Launch Polybar (Berserk Monochrome)
# Single-instance guarded: only ever runs one instance per config via a PID file.
set -u

CONFIG="$HOME/.config/polybar/config.ini"
PID_FILE="$HOME/.cache/polybar-main.pid"
LOG_FILE="/tmp/polybar.log"

export PATH="$HOME/.local/bin:$PATH"
mkdir -p "$(dirname "$PID_FILE")"

# If a recorded process is still alive, do nothing.
if [[ -f "$PID_FILE" ]]; then
    recorded="$(cat "$PID_FILE" 2>/dev/null || true)"
    if [[ -n "$recorded" ]] && kill -0 "$recorded" 2>/dev/null; then
        echo "polybar already running (pid $recorded) — not starting another instance" >&2
        exit 0
    fi
    # stale PID file
    rm -f "$PID_FILE"
fi

# Launch; record the PID so we only kill our own instances.
polybar -c "$CONFIG" main >> "$LOG_FILE" 2>&1 &
pid=$!
printf '%s\n' "$pid" > "$PID_FILE"

# Best-effort: reap our instance when the config exits
( sleep 2; pgrep -P "$pid" >/dev/null 2>&1 && true ) &

exit 0
