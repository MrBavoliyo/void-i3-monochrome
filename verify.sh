#!/usr/bin/env bash
#==========================================================
#  Berserk Monochrome - Post-install verification
#  Reuses the central XBPS manifest from lib/manifest.sh
#==========================================================
set -uo pipefail

REPO_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/manifest.sh
source "$REPO_DIR/lib/manifest.sh"

FAILURES=0
pass() { printf '[+] %s\n' "$*"; }
fail() { printf '[!] %s\n' "$*"; FAILURES=$((FAILURES+1)); }
skip() { printf '[-] %s (skipped: %s)\n' "$1" "$2"; }

echo "=================================================="
echo "  Berserk Monochrome — Verification"
echo "=================================================="

# ---- 1. Packages (required only; optional/hardware reported separately) ----
echo
echo "--- Package check ---"
all_pkgs="$(packages_for required)"
while IFS= read -r pkg; do
    [[ -z "$pkg" ]] && continue
    if xbps-query -p pkgver "$pkg" >/dev/null 2>&1; then
        pass "$pkg ($(xbps-query -p pkgver "$pkg" 2>/dev/null))"
    else
        fail "package NOT installed: $pkg"
    fi
done <<< "$all_pkgs"

echo
echo "--- Optional / hardware (informational) ---"
for cat in optional hardware; do
    while IFS= read -r pkg; do
        [[ -z "$pkg" ]] && continue
        if xbps-query -p pkgver "$pkg" >/dev/null 2>&1; then
            pass "$pkg [$cat]"
        else
            skip "$pkg" "not installed (optional)"
        fi
    done <<< "$(packages_for "$cat")"
done

# ---- 2. Config placement ----
echo
echo "--- Config placement ---"
for f in \
    "$HOME/.config/i3/config" \
    "$HOME/.config/polybar/config.ini" \
    "$HOME/.config/polybar/launch.sh" \
    "$HOME/.config/alacritty/alacritty.toml" \
    "$HOME/.config/rofi/config.rasi" \
    "$HOME/wallpapers/berserk.png" \
    "$HOME/.xinitrc" \
    "$HOME/.zshrc"
do
    if [[ -e "$f" || -L "$f" ]]; then
        pass "$f exists"
    else
        fail "missing file: $f"
    fi
done

# ---- 3. Syntax checks ----
echo
echo "--- Syntax / runtime checks ---"
if i3 -C -c "$HOME/.config/i3/config" >/dev/null 2>&1; then
    pass "i3 config parses"
elif command -v i3 >/dev/null 2>&1; then
    fail "i3 config failed to parse"
    i3 -C -c "$HOME/.config/i3/config" 2>&1 | head -20 || true
else
    skip "i3 config parse" "i3 not installed"
fi

# Polybar: only runtime-check when an X server exists; otherwise verify the config file exists
if [[ ! -f "$HOME/.config/polybar/config.ini" ]]; then
    fail "polybar config missing"
elif [[ -n "${DISPLAY:-}" ]]; then
    timeout 2s polybar -c "$HOME/.config/polybar/config.ini" main >/dev/null 2>&1
    rc=$?
    if [[ "$rc" -eq 124 ]]; then
        pass "polybar config loads (exit 124 = stayed up)"
    elif [[ "$rc" -eq 0 ]]; then
        pass "polybar config loads"
    else
        fail "polybar failed to start (exit $rc)"
        polybar -c "$HOME/.config/polybar/config.ini" main 2>&1 | head -20 || true
    fi
else
    skip "polybar runtime check" "no DISPLAY (TTY)"
fi

# Xinitrc sanity: must exec i3 and be executable
if [[ -f "$HOME/.xinitrc" ]]; then
    if grep -q 'exec i3' "$HOME/.xinitrc"; then
        pass ".xinitrc execs i3"
    else
        fail ".xinitrc does not exec i3"
    fi
    if [[ -x "$HOME/.xinitrc" ]]; then
        pass ".xinitrc is executable"
    else
        fail ".xinitrc is not executable"
    fi
fi

# ---- 4. Font check ----
echo
echo "--- Font check ---"
FONT_OUT="$(fc-match "JetBrainsMono Nerd Font" 2>&1)"
echo "  fc-match: $FONT_OUT"
if echo "$FONT_OUT" | grep -qi "nerd"; then
    pass "JetBrainsMono Nerd Font resolves"
else
    fail "JetBrainsMono Nerd Font NOT resolved ($FONT_OUT)"
fi

# ---- 5. State manifest (if present) ----
echo
echo "--- State manifest ---"
STATE_FILE="$HOME/.local/state/void-i3-monochrome/manifest.tsv"
if [[ -f "$STATE_FILE" ]]; then
    if grep -q $'^complete\tyes$' "$STATE_FILE"; then
        pass "installation marked complete"
    else
        fail "state manifest present but not marked complete"
    fi
    deployed="$(grep -c $'^deployed\t' "$STATE_FILE" 2>/dev/null || echo 0)"
    pass "state manifest records $deployed deployed file(s)"
else
    skip "state manifest" "not found (verifying without state)"
fi

# ---- Result ----
echo
echo "=================================================="
if [[ "$FAILURES" -eq 0 ]]; then
    echo "[+] All checks passed. Your system is ready."
    exit 0
fi
echo "[!] VERIFICATION FAILED ($FAILURES problem(s))"
exit 1
