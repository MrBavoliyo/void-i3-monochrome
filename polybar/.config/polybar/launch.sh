#!/usr/bin/env bash
# Launch Polybar (Berserk Monochrome)
# Single-instance guarded: an exclusive flock is held for the lifetime
# of the Polybar process, and a PID file records the running instance.
set -u

CONFIG="$HOME/.config/polybar/config.ini"
LOCK_FILE="$HOME/.cache/polybar.lock"
PID_FILE="$HOME/.cache/polybar-main.pid"
LOG_FILE="$HOME/.cache/polybar.log"

export PATH="$HOME/.local/bin:$PATH"
mkdir -p "$(dirname "$LOCK_FILE")" "$(dirname "$PID_FILE")"

# Dependency guard: hosts without polybar simply get no bar. i3 runs this
# via exec_always on every reload, so a missing polybar must degrade
# silently instead of erroring each time.
if ! command -v polybar >/dev/null 2>&1; then
    echo "polybar not installed — skipping bar launch" >&2
    exit 0
fi

# pid_is_polybar <pid>: verify the process identity is polybar.
pid_is_polybar() {
    local pid="$1"
    if [[ -r "/proc/$pid/comm" ]]; then
        grep -q polybar "/proc/$pid/comm" 2>/dev/null && return 0
    fi
    local comm
    comm="$(ps -p "$pid" -o comm= 2>/dev/null || true)"
    [[ "$comm" == *polybar* ]]
}

# Check for an existing live instance via the PID file.
if [[ -f "$PID_FILE" ]]; then
    recorded="$(cat "$PID_FILE" 2>/dev/null || true)"
    if [[ -n "$recorded" ]] && kill -0 "$recorded" 2>/dev/null; then
        if pid_is_polybar "$recorded"; then
            echo "polybar already running (pid $recorded) — not starting another instance" >&2
            exit 0
        fi
    fi
    # stale PID file — remove it
    rm -f "$PID_FILE"
fi

# Acquire an exclusive lock (non-blocking: if another launcher holds
# it, another instance is starting or running).
exec 9>"$LOCK_FILE"
if ! flock -n 9; then
    echo "another polybar launcher holds the lock — not starting another instance" >&2
    exit 0
fi

# We hold the lock: re-check the PID (another launcher may have won the race).
if [[ -f "$PID_FILE" ]]; then
    recorded="$(cat "$PID_FILE" 2>/dev/null || true)"
    if [[ -n "$recorded" ]] && kill -0 "$recorded" 2>/dev/null && pid_is_polybar "$recorded"; then
        echo "polybar already running (pid $recorded) — not starting another instance" >&2
        exit 0
    fi
    rm -f "$PID_FILE"
fi

# ---------------------------------------------------------------------------
# Hardware detection
#
# config.ini interpolates BATTERY_NAME / ADAPTER_NAME / NET_IFACE /
# RIGHT_MODULES from the environment (each with a legacy default).
# Pre-set variables win, so users can override anything from their
# shell or i3 config. HOST_SYSFS overrides /sys (used by the test suite).
# ---------------------------------------------------------------------------
SYSFS="${HOST_SYSFS:-/sys}"

detect_polybar_hardware() {
    local ps="$SYSFS/class/power_supply" dev

    # Battery device (laptops): first BAT* under power_supply.
    if [[ -z "${BATTERY_NAME:-}" && -d "$ps" ]]; then
        for dev in "$ps"/BAT*; do
            [[ -d "$dev" ]] && { export BATTERY_NAME="${dev##*/}"; break; }
        done
    fi

    # Charging adapter: first AC* or ADP* entry.
    if [[ -z "${ADAPTER_NAME:-}" && -d "$ps" ]]; then
        for dev in "$ps"/AC* "$ps"/ADP*; do
            [[ -d "$dev" ]] && { export ADAPTER_NAME="${dev##*/}"; break; }
        done
    fi

    # Network interface: prefer the first wireless one, else the first
    # physical interface. Virtual interfaces (lo, veth*, docker*, virbr*,
    # br-*, tun*, tap*) are skipped. Legacy WLAN_IFACE is still honoured.
    if [[ -z "${NET_IFACE:-}" ]]; then
        local n iface wireless="" first=""
        for n in "$SYSFS"/class/net/*; do
            [[ -d "$n" ]] || continue
            iface="${n##*/}"
            case "$iface" in
                lo|veth*|docker*|virbr*|br-*|tun*|tap*) continue ;;
            esac
            if [[ -d "$n/wireless" ]]; then
                wireless="$iface"
                break
            fi
            [[ -n "$first" ]] || first="$iface"
        done
        local chosen="${WLAN_IFACE:-${wireless:-$first}}"
        [[ -n "$chosen" ]] && export NET_IFACE="$chosen"
    fi

    # Right-side module list: omit modules with nothing to show (a desktop
    # has no battery; a machine with no physical interface has no network).
    if [[ -z "${RIGHT_MODULES:-}" ]]; then
        local right="cpu memory"
        [[ -n "${BATTERY_NAME:-}" ]] && right+=" battery"
        [[ -n "${NET_IFACE:-}" ]] && right+=" network"
        export RIGHT_MODULES="$right"
    fi
}

detect_polybar_hardware

# Start Polybar in the background, record the PID, and keep the lock
# (fd 9) and this script alive until Polybar exits.
polybar -c "$CONFIG" main >> "$LOG_FILE" 2>&1 &
pid=$!
printf '%s\n' "$pid" > "$PID_FILE"

# Hold the lock for the lifetime of the Polybar process, then clean up.
wait "$pid"
rm -f "$PID_FILE"
exit 0
