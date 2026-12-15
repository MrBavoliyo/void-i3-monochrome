#!/usr/bin/env bash
#==========================================================
#  Berserk Monochrome - Post-install verification (v2.4.0)
#  Reuses the central XBPS manifest from lib/manifest.sh
#==========================================================
set -uo pipefail

REPO_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
source "$REPO_DIR/lib/common.sh"
# shellcheck source=lib/manifest.sh
source "$REPO_DIR/lib/manifest.sh"
# shellcheck source=lib/state.sh
source "$REPO_DIR/lib/state.sh"
# shellcheck source=lib/validate.sh
source "$REPO_DIR/lib/validate.sh"

VERSION="v2.4.0"

# -v/--version must behave like install.sh/uninstall.sh: print the
# version and exit, without running a verification.
for arg in "$@"; do
    case "$arg" in
        -v|--version) echo "$VERSION"; exit 0 ;;
    esac
done

FAILURES=0
pass() { printf '[+] %s\n' "$*"; }
fail() { printf '[!] %s\n' "$*"; FAILURES=$((FAILURES+1)); }
skip() { printf '[-] %s (skipped: %s)\n' "$1" "$2"; }

echo "=================================================="
echo "  Berserk Monochrome — Verification"
echo "=================================================="

# ---- 1. Required packages ----
echo
echo "--- Package check ---"
while IFS= read -r pkg; do
    [[ -z "$pkg" ]] && continue
    if xbps-query -p pkgver "$pkg" >/dev/null 2>&1; then
        pass "$pkg ($(xbps-query -p pkgver "$pkg" 2>/dev/null || echo ?))"
    else
        fail "package NOT installed: $pkg"
    fi
done <<< "$(packages_for required)"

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

# ---- 2. Executables ----
echo
echo "--- Executables ---"
for cmd in i3 i3lock startx dbus-run-session polybar rofi alacritty feh picom zsh bat neovim dunst pamixer xauth; do
    if command -v "$cmd" >/dev/null 2>&1; then
        pass "$cmd on PATH"
    else
        if [[ "$cmd" == "i3" || "$cmd" == "i3lock" || "$cmd" == "startx" || "$cmd" == "dbus-run-session" || "$cmd" == "xauth" ]]; then
            fail "missing executable: $cmd"
        else
            skip "$cmd" "not on PATH"
        fi
    fi
done

# ---- Audio backend (informational; P3.3) ----
# Reports which server actually serves the volume keys. The deployed i3
# config uses "pamixer ... || amixer ...", so every backend works; this
# section only tells the user what to expect.
echo
echo "--- Audio backend ---"
detect_audio_backend
if [[ -n "${AUDIO_BACKEND:-}" ]]; then
    info "backend pinned via AUDIO_BACKEND: $DETECTED_AUDIO_BACKEND"
else
    case "$DETECTED_AUDIO_BACKEND" in
        pipewire)    pass "pipewire running (wpctl) — pamixer keys work via pulse compatibility" ;;
        pulseaudio)  pass "pulseaudio running (pactl) — pamixer keys work" ;;
        alsa)        info "plain ALSA detected — i3 volume keys fall back to amixer" ;;
        none)        info "no audio server detected — i3 volume keys fall back to amixer" ;;
        *)           info "audio backend unknown — i3 volume keys fall back to amixer" ;;
    esac
fi

# ---- Startup dependencies (informational; P3.4) ----
# The i3 config guards every exec with "command -v", so missing tools
# degrade silently instead of erroring on every reload. These are not
# hard failures — they only tell the user what to expect.
echo
echo "--- Startup dependencies ---"
for cmd in i3-nagbar loginctl xset pgrep; do
    if command -v "$cmd" >/dev/null 2>&1; then
        pass "$cmd on PATH"
    else
        case "$cmd" in
            loginctl) info "loginctl absent — power keys (Super+Shift+S/X) stay inert (no elogind?)" ;;
            *)        info "$cmd absent — guarded exec in i3 config skips it" ;;
        esac
    fi
done

# ---- 3. Config placement ----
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

# launch.sh must be executable
if [[ -f "$HOME/.config/polybar/launch.sh" && ! -x "$HOME/.config/polybar/launch.sh" ]]; then
    fail "launch.sh is not executable"
elif [[ -f "$HOME/.config/polybar/launch.sh" ]]; then
    pass "launch.sh is executable"
fi

# ---- 4. Syntax checks ----
echo
echo "--- Syntax / runtime checks ---"
if [[ -f "$HOME/.config/i3/config" ]]; then
    if command -v i3 >/dev/null 2>&1; then
        if i3 -C -c "$HOME/.config/i3/config" >/dev/null 2>&1; then
            pass "i3 config parses"
        else
            fail "i3 config failed to parse"
            i3 -C -c "$HOME/.config/i3/config" 2>&1 | head -20 || true
        fi
    else
        skip "i3 config parse" "i3 not installed"
    fi
fi

# launch.sh syntax
if [[ -f "$HOME/.config/polybar/launch.sh" ]]; then
    if bash -n "$HOME/.config/polybar/launch.sh" >/dev/null 2>&1; then
        pass "launch.sh parses"
    else
        fail "launch.sh has syntax errors"
    fi
fi

# xinitrc must exec i3 (via dbus-run-session) and be executable
if [[ -f "$HOME/.xinitrc" ]]; then
    if grep -q 'dbus-run-session -- i3\|exec i3' "$HOME/.xinitrc"; then
        pass ".xinitrc execs i3 (via dbus-run-session)"
    else
        fail ".xinitrc does not exec i3"
    fi
    if [[ -x "$HOME/.xinitrc" ]]; then
        pass ".xinitrc is executable"
    else
        fail ".xinitrc is not executable"
    fi
fi

# ---- 4b. X server check ----
echo
echo "--- X server check ---"
if xbps-query -p pkgver xorg-minimal >/dev/null 2>&1 || command -v X >/dev/null 2>&1 || command -v Xorg >/dev/null 2>&1; then
    pass "Xorg server available (xorg-minimal installed or X on PATH)"
else
    fail "Xorg server not installed (required: xorg-minimal or xorg-server)"
fi

# ---- 5. Polybar runtime (only when X is present) ----
if [[ ! -f "$HOME/.config/polybar/config.ini" ]]; then
    fail "polybar config missing"
elif [[ -n "${DISPLAY:-}" ]]; then
    poly_out="$(timeout 2s polybar -c "$HOME/.config/polybar/config.ini" main 2>&1)"
    rc=$?
    if [[ "$rc" -eq 0 || "$rc" -eq 124 ]]; then
        # Known environmental "Disabling module" reasons, not config
        # defects: the i3 socket is absent when polybar runs standalone
        # outside an i3 session, and the battery module has nothing to
        # report on battery-less hosts (launch.sh omits it at runtime).
        if echo "$poly_out" \
            | grep -vi "could not find i3 socket" \
            | grep -vi "no suitable way to get current charge state" \
            | grep -qiE 'error|failed|bad config'; then
            fail "polybar config failed (exit $rc, output mentions error)"
        else
            pass "polybar config loads"
        fi
    else
        fail "polybar failed to start (exit $rc)"
    fi
else
    skip "polybar runtime check" "no DISPLAY (TTY)"
fi

# ---- 6. Font check ----
echo
echo "--- Font check ---"
if command -v fc-match >/dev/null 2>&1; then
    FONT_OUT="$(fc-match "JetBrainsMono Nerd Font" 2>&1)"
    echo "  fc-match: $FONT_OUT"
    if echo "$FONT_OUT" | grep -qi "nerd"; then
        pass "JetBrainsMono Nerd Font resolves"
    else
        fail "JetBrainsMono Nerd Font NOT resolved ($FONT_OUT)"
    fi
else
    skip "font check" "fc-match not found"
fi

# ---- 7. State manifest + integrity ----
echo
echo "--- State manifest ---"
STATE_FILE="$HOME/.local/state/void-i3-monochrome/manifest.tsv"
if [[ -f "$STATE_FILE" ]]; then
    if validate_manifest; then
        pass "manifest valid (strict schema)"
    else
        fail "manifest invalid"
        validate_manifest 2>&1 | sed 's/^/    /' || true
    fi
    ts="$(state_transaction_state 2>/dev/null || true)"
    if [[ "$ts" == "complete" ]]; then
        pass "installation marked complete"
    else
        fail "installation not marked complete (state: $ts)"
    fi
    # integrity: deployed files hash- and mode-match the manifest
    bad=0
    while IFS= read -r line; do
        [[ -z "$line" ]] && continue
        path="$(printf '%s' "$line" | cut -f1)"
        target="$(printf '%s' "$line" | cut -f2)"
        hash="$(printf '%s' "$line" | cut -f3)"
        mode="$(printf '%s' "$line" | cut -f4)"
        [[ -z "$path" ]] && continue
        if [[ -L "$path" ]]; then
            rt="$(readlink -- "$path")"
            if [[ -n "$target" && "$rt" != "$target" ]]; then
                fail "symlink retargeted: $path -> $rt (manifest: $target)"
                bad=$((bad+1))
            fi
            if [[ ! -e "$path" ]]; then
                fail "dangling symlink: $path -> $rt"
                bad=$((bad+1))
                continue
            fi
            # verify recorded hash matches linked content
            cur="$(hash_file "$path" 2>/dev/null || true)"
            if [[ -n "$cur" && "$cur" != "$hash" ]]; then
                fail "hash mismatch (symlink): $path"
                bad=$((bad+1))
            fi
        elif [[ -f "$path" ]]; then
            cur="$(hash_file "$path" 2>/dev/null || true)"
            if [[ -z "$cur" ]]; then
                fail "cannot hash: $path"
                bad=$((bad+1))
            elif [[ "$cur" != "$hash" ]]; then
                fail "hash mismatch: $path (user-modified?)"
                bad=$((bad+1))
            elif [[ -n "$mode" && "$(file_mode "$path")" != "$mode" ]]; then
                fail "mode mismatch: $path (user-chmod?)"
                bad=$((bad+1))
            fi
        else
            fail "deployed file missing: $path"
            bad=$((bad+1))
        fi
    done < <(state_deployed_list)
    [[ "$bad" -eq 0 ]] && pass "all deployed files match manifest"

    # backup dir validity
    bd="$(state_backup_dir 2>/dev/null || true)"
    if [[ -n "$bd" ]]; then
        if validate_backup_dir "$bd" >/dev/null 2>&1; then
            pass "backup dir present and valid"
        else
            skip "backup dir" "missing or invalid ($bd)"
        fi
    fi
else
    skip "state manifest" "not found (verifying without state)"
fi

# ---- 8. Services (Void only; informative) ----
echo
echo "--- Services ---"
if [[ -d /var/service ]]; then
    for svc in dbus elogind alsa; do
        if [[ -d "/etc/sv/$svc" ]]; then
            if [[ -L "/var/service/$svc" ]]; then
                pass "$svc enabled"
            else
                fail "$svc NOT enabled (link missing from /var/service)"
            fi
        else
            skip "$svc" "service definition absent (not required)"
        fi
    done
else
    skip "services" "/var/service not present (non-Void)"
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
