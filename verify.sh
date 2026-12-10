#!/usr/bin/env bash
#==========================================================
#  Void Linux - Berserk Monochrome i3 Setup
#  Post-install verification
#==========================================================
set -uo pipefail


PACKAGES=(
    i3 polybar rofi alacritty feh picom nerd-fonts font-awesome fontconfig
    jsoncpp jsoncpp-devel libpulse-devel alsa-lib-devel libiw-devel libmpdclient-devel
    alsa-lib libpulseaudio libmpdclient libnl3 xorg-xsetroot jq curl
    xf86-input-libinput xf86-video-intel xss-lock i3lock dex bat zsh
    zathura zathura-pdf-mupdf neovim xorg-xset
)

FAILURES=0

pass() { printf '[+] %s\n' "$*"; }
fail() { printf '[!] %s\n' "$*"; FAILURES=$((FAILURES+1)); }

echo "=================================================="
echo "  Berserk Monochrome — Verification"
echo "=================================================="

# ---- 1. Package check ----
echo
echo "--- Package check ---"
for pkg in "${PACKAGES[@]}"; do
    if xbps-query -p pkgver "$pkg" >/dev/null 2>&1; then
        pass "$pkg installed ($(xbps-query -p pkgver "$pkg" 2>/dev/null))"
    else
        fail "package NOT installed: $pkg"
    fi
done

# ---- 2. Config placement check ----
echo
echo "--- Config placement check ---"
for f in "$HOME/.config/i3/config" "$HOME/.config/polybar/config.ini" "$HOME/wallpapers/berserk.png"; do
    if [[ -e "$f" ]]; then
        pass "$f exists"
    else
        fail "missing file: $f"
    fi
done

# ---- 3. Syntax check ----
echo
echo "--- Syntax check ---"
if i3 -C -c "$HOME/.config/i3/config" >/dev/null 2>&1; then
    pass "i3 config valid"
else
    fail "i3 config failed to parse"
    i3 -C -c "$HOME/.config/i3/config" 2>&1 | head -20 || true
fi
if [ ! -f "$HOME/.config/polybar/config.ini" ]; then
    echo "[!] Polybar config is missing."
    FAILURES=$((FAILURES+1))
else
    # Check if we are in a graphical environment (X server running)
    if [ -n "${DISPLAY:-}" ]; then
        # We are in X11 (e.g., running from an existing i3 session)
        timeout 2s polybar -c "$HOME/.config/polybar/config.ini" main >/dev/null 2>&1
        if [ $? -eq 124 ]; then
            echo "[+] Polybar verified (running successfully)."
        else
            echo "[!] Polybar failed to start. Check your config for syntax errors."
            FAILURES=$((FAILURES+1))
        fi
    else
        # We are in a TTY. We cannot run Polybar here.
        echo "[+] Polybar config exists. (Skipping runtime check: no X server detected)."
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

# ---- Result ----
echo
echo "=================================================="
if [[ "$FAILURES" -eq 0 ]]; then
    echo "[+] All checks passed. Your system is ready."
    exit 0
fi
echo "[!] VERIFICATION FAILED ($FAILURES problem(s))"
exit 1
