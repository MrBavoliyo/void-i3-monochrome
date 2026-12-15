#!/usr/bin/env bash
# Live-host matrix: run install/verify/uninstall against scratch HOMEs
# with the real host binaries (polybar, i3, rofi) instead of mocks.
# Complements tests/run-tests.sh (mocked, portable) with a real-host
# smoke matrix: fresh copy + symlink installs, verify (incl. the real
# polybar runtime check), upgrade backup-dir stability, idempotent
# repeat installs, --recover semantics, uninstall, and the
# copy <-> symlink mode-switch round-trip.
set -u
REPO="$(cd "$(dirname "$0")/.." && pwd)"
ROOT="$(mktemp -d "${TMPDIR:-/tmp}/p4-live.XXXX")"
BIN="$ROOT/bin"; mkdir -p "$BIN"
printf '#!/bin/sh\nexit 0\n' > "$BIN/xbps-install"
printf '#!/bin/sh\nexit 0\n' > "$BIN/xbps-query"
printf '#!/bin/sh\nexec "$@"\n' > "$BIN/sudo"

# Hermeticity: verify.sh hard-fails when these session executables are
# absent, and CI runners lack the full desktop stack. Stub only what the
# host is missing, so real desktops still exercise real binaries.
for stub_cmd in i3 i3lock startx dbus-run-session xauth; do
    command -v "$stub_cmd" >/dev/null 2>&1 \
        || printf '#!/bin/sh\nexit 0\n' > "$BIN/$stub_cmd"
done
# Font check: fc-match must resolve a nerd font; stub when absent or
# when the host has no nerd fonts installed.
if ! font_out="$(fc-match "JetBrainsMono Nerd Font" 2>/dev/null)" \
    || ! grep -qi nerd <<<"$font_out"; then
    printf '#!/bin/sh\necho "JetBrainsMonoNerdFont-Regular: JetBrains Mono Nerd Font"\n' > "$BIN/fc-match"
fi

chmod +x "$BIN"/*
export PATH="$BIN:$PATH"

PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "  [PASS] $1"; }
bad() { FAIL=$((FAIL+1)); echo "  [FAIL] $1"; }

inst() { HOME="$1" PATH="$PATH" DISPLAY="${DISPLAY:-}" "$REPO/install.sh" --yes --allow-non-void "${@:2}" >/dev/null 2>&1; }
vrf()  { HOME="$1" PATH="$PATH" DISPLAY="${DISPLAY:-}" "$REPO/verify.sh" >/dev/null 2>&1; }

# --- M1: fresh copy install on a live host -------------------------
echo "M1 fresh copy install (live host)"
H="$ROOT/h1"; mkdir -p "$H"
inst "$H"; rc=$?
[[ "$rc" == 0 ]] && ok "copy install rc=0" || bad "copy install rc=$rc"
[[ -f "$H/.config/i3/config" && ! -L "$H/.config/i3/config" ]] && ok "i3 config is a real file" || bad "i3 config type"
[[ -f "$H/.config/polybar/config.ini" ]] && ok "polybar config deployed" || bad "polybar config"
vrf "$H"; rc=$?
[[ "$rc" == 0 ]] && ok "verify rc=0 (incl. real polybar runtime check)" || bad "verify rc=$rc"

# --- M2: fresh symlink install -------------------------------------
echo "M2 fresh symlink install"
H="$ROOT/h2"; mkdir -p "$H"
inst "$H" --symlink; rc=$?
[[ "$rc" == 0 ]] && ok "symlink install rc=0" || bad "symlink install rc=$rc"
[[ -L "$H/.config/i3/config" ]] && ok "i3 config is a symlink" || bad "i3 config not symlink"
[[ "$(readlink -- "$H/.config/i3/config")" == "$REPO/i3/.config/i3/config" ]] && ok "symlink targets repo payload" || bad "symlink target"
vrf "$H"; rc=$?
[[ "$rc" == 0 ]] && ok "verify rc=0 on symlink install" || bad "verify rc=$rc"

# --- M3: upgrade over user-modified files ---------------------------
echo "M3 upgrade preserves original backup dir"
H="$ROOT/h3"; mkdir -p "$H"
inst "$H"
echo "user edits" >> "$H/.config/i3/config"
inst "$H"; rc=$?
[[ "$rc" == 0 ]] && ok "upgrade rc=0" || bad "upgrade rc=$rc"
S="$H/.local/state/void-i3-monochrome/manifest.tsv"
BW="$(grep -E $'^backup_dir\t' "$S" | cut -f2)"
[[ -n "$BW" && -d "$BW" ]] && ok "backup_dir recorded" || bad "backup_dir"
inst "$H"; rc=$?
BW2="$(grep -E $'^backup_dir\t' "$S" | cut -f2)"
[[ "$rc" == 0 && "$BW2" == "$BW" ]] && ok "backup_dir stable across re-upgrade" || bad "backup_dir stability"

# --- M4: repeat install idempotency --------------------------------
echo "M4 repeat install (idempotent)"
H="$ROOT/h4"; mkdir -p "$H"
inst "$H"; inst "$H"; inst "$H"; rc=$?
[[ "$rc" == 0 ]] && ok "third consecutive install rc=0" || bad "repeat rc=$rc"
vrf "$H"; rc=$?
[[ "$rc" == 0 ]] && ok "verify after 3 installs rc=0" || bad "verify after repeat rc=$rc"

# --- M5: interrupted install recovery ------------------------------
echo "M5 interrupted install -> --recover"
# Leg A: installer-created file (journal existed=no) is rolled back.
H="$ROOT/h5"; mkdir -p "$H"
inst "$H"
S="$H/.local/state/void-i3-monochrome/manifest.tsv"
sed -i $'s/^transaction_state\t.*/transaction_state\tin-progress/' "$S"
rm -f "$H/.config/i3/config"
printf 'user i3 config\n' > "$H/.config/i3/config"
inst "$H" --recover; rc=$?
[[ "$rc" == 0 ]] && ok "--recover rc=0" || bad "--recover rc=$rc"
[[ ! -e "$H/.config/i3/config" && ! -L "$H/.config/i3/config" ]] && ok "installer-created config rolled back by recovery" || bad "rollback of installer-created config"
# Leg B: file that existed BEFORE the transaction is restored from backup.
H="$ROOT/h5b"; mkdir -p "$H/.config/i3"
printf 'pre-existing user config\n' > "$H/.config/i3/config"
inst "$H"
S="$H/.local/state/void-i3-monochrome/manifest.tsv"
sed -i $'s/^transaction_state\t.*/transaction_state\tin-progress/' "$S"
rm -f "$H/.config/i3/config"
inst "$H" --recover; rc=$?
[[ "$rc" == 0 ]] && ok "--recover rc=0 (pre-existing leg)" || bad "--recover rc=$rc (pre-existing leg)"
grep -q 'pre-existing user config' "$H/.config/i3/config" && ok "original user config restored by recovery" || bad "recovery restore of original"

# --- M6: full uninstall --------------------------------------------
echo "M6 uninstall"
H="$ROOT/h6"; mkdir -p "$H"
inst "$H"
HOME="$H" PATH="$PATH" "$REPO/uninstall.sh" --yes >/dev/null 2>&1; rc=$?
[[ "$rc" == 0 ]] && ok "uninstall rc=0" || bad "uninstall rc=$rc"
[[ ! -e "$H/.config/i3/config" && ! -L "$H/.config/i3/config" ]] && ok "config removed" || bad "config left behind"
[[ ! -f "$H/.local/state/void-i3-monochrome/manifest.tsv" ]] && ok "manifest removed" || bad "manifest left"

# --- M7: mode switch round-trip (regression pin) --------------------
echo "M7 mode switch round-trip"
H="$ROOT/h7"; mkdir -p "$H"
inst "$H" --copy && inst "$H" --symlink && inst "$H" --copy; rc=$?
[[ "$rc" == 0 ]] && ok "copy->symlink->copy all rc=0" || bad "round-trip rc=$rc"
[[ -f "$H/.config/i3/config" && ! -L "$H/.config/i3/config" ]] && ok "ends as real file" || bad "final type"
inst "$H" --symlink; rc=$?
[[ "$rc" == 0 && -L "$H/.zshrc" ]] && ok "round-trip back to symlink" || bad "final symlink leg"

echo
echo "LIVE MATRIX: $PASS passed, $FAIL failed"
rm -rf "$ROOT"
[[ "$FAIL" == 0 ]]