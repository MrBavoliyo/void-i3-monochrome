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
