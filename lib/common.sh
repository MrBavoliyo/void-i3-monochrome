#!/usr/bin/env bash
#==========================================================
#  Shared helpers: colors, logging, dry-run, state dir
#==========================================================

# shellcheck disable=SC2034
STATE_DIR="$HOME/.local/state/void-i3-monochrome"
# shellcheck disable=SC2034
STATE_FILE="$STATE_DIR/manifest.tsv"
# shellcheck disable=SC2034
LOG_FILE="$STATE_DIR/install.log"
# shellcheck disable=SC2034
LOCK_FILE="$STATE_DIR/install.lock"
JOURNAL_FILE="$STATE_DIR/transaction.tsv"
# Runit roots, overridable for tests (same convention as HOST_SYSFS).
SV_ROOT="${SV_ROOT:-/etc/sv}"
SVC_ROOT="${SVC_ROOT:-/var/service}"

if [[ -t 1 ]]; then
    C_RESET='\033[0m'; C_INFO='\033[1;34m'; C_OK='\033[1;32m'
    C_WARN='\033[1;33m'; C_ERR='\033[1;31m'; C_DIM='\033[2m'
else
    C_RESET=''; C_INFO=''; C_OK=''; C_WARN=''; C_ERR=''; C_DIM=''
fi
info()    { printf '%b[INFO]%b    %s\n'   "$C_INFO" "$C_RESET" "$*"; }
success() { printf '%b[SUCCESS]%b %s\n'   "$C_OK"   "$C_RESET" "$*"; }
warn()    { printf '%b[WARNING]%b %s\n'   "$C_WARN" "$C_RESET" "$*" >&2; }
error()   { printf '%b[ERROR]%b   %s\n'   "$C_ERR"  "$C_RESET" "$*" >&2; }
die()     { error "$*"; exit 1; }

DRY_RUN="${DRY_RUN:-false}"
log_dry() { $DRY_RUN && echo "${C_DIM}[DRY-RUN]${C_RESET} $*" >&2 || true; }

ensure_state_dir() {
    mkdir -p "$STATE_DIR"
}

timestamp() {
    date +%Y%m%d_%H%M%S
}

# ---------- Audio backend detection (P3.3) ----------
# Best-effort probe for the audio server actually in use, shared by
# install.sh (report + service messaging) and verify.sh (report).
# Preference: PipeWire (wpctl), PulseAudio (pactl), plain ALSA
# (amixer+aplay), else none. The AUDIO_BACKEND env var overrides the
# probe (same convention as HOST_SYSFS / RIGHT_MODULES in launch.sh):
# pre-set value wins, so tests and users can pin a backend.
# shellcheck disable=SC2034
DETECTED_AUDIO_BACKEND=""     # pipewire|pulseaudio|alsa|none
detect_audio_backend() {
    if [[ -n "${AUDIO_BACKEND:-}" ]]; then
        DETECTED_AUDIO_BACKEND="$AUDIO_BACKEND"
        return 0
    fi
    if command -v wpctl >/dev/null 2>&1 && wpctl status >/dev/null 2>&1; then
        DETECTED_AUDIO_BACKEND="pipewire"
        return 0
    fi
    if command -v pactl >/dev/null 2>&1 && pactl info >/dev/null 2>&1; then
        DETECTED_AUDIO_BACKEND="pulseaudio"
        return 0
    fi
    if command -v amixer >/dev/null 2>&1 && command -v aplay >/dev/null 2>&1; then
        DETECTED_AUDIO_BACKEND="alsa"
        return 0
    fi
    DETECTED_AUDIO_BACKEND="none"
    return 0
}
