#!/usr/bin/env bash
#==========================================================
#  Void Linux - Berserk Monochrome i3 Setup
#  Installer
#==========================================================
set -euo pipefail

LOG_DIR="$HOME/.local/state"
LOG_FILE="$LOG_DIR/void-i3-install.log"
mkdir -p "$LOG_DIR"
exec > >(tee -a "$LOG_FILE") 2>&1

LOCK_FILE="$LOG_DIR/void-i3-install.lock"
exec 9>"$LOCK_FILE"
if ! flock -n 9; then
    echo "Another installer instance is already running (lock: $LOCK_FILE)." >&2
    exit 1
fi

REPO_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
VERSION="v2.1.3"
DRY_RUN=false
MODE=""
YES=false

# ---------------- Colors / logging ----------------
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
dry()     { $DRY_RUN && echo "${C_DIM}[DRY-RUN]${C_RESET} $*" >&2 || true; }

print_help() {
    cat <<EOF
Usage: $0 [OPTIONS]

Void Linux - Berserk Monochrome i3 Setup installer

Options:
  --copy          Place dotfiles as copies (default)
  --symlink       Place dotfiles as symlinks into the repo
  --yes, -y       Non-interactive: accept defaults (copy mode)
  --dry-run, -n   Print what would happen; change nothing
  --version, -v   Print the script version and exit
  --help, -h      Show this help and exit
  --mode=MODE     Alias for --copy/--symlink (copy|symlink)

Examples:
  $0 --help
  $0 --version
  $0 --symlink
  $0 --yes --dry-run

Uninstaller: ./uninstall.sh
EOF
}

# ---------------- Args ----------------
for arg in "$@"; do
    case "$arg" in
        --dry-run|-n) DRY_RUN=true ;;
        --copy)       MODE="copy"; YES=true ;;
        --symlink)    MODE="symlink"; YES=true ;;
        --yes|-y)     YES=true ;;
        --mode=*)     MODE="${arg#*=}" ;;
        -v|--version) echo "$VERSION"; exit 0 ;;
        -h|--help)    print_help; exit 0 ;;
        *) die "Unknown argument: $arg (try --help)" ;;
    esac
done

if [[ -n "$MODE" && "$MODE" != "copy" && "$MODE" != "symlink" ]]; then
    die "Invalid mode: $MODE (expected copy or symlink)"
fi

# ---------------- OS check ----------------
check_os() {
    local id
    [[ -r /etc/os-release ]] || die "/etc/os-release not found"
    # shellcheck source=/dev/null
    id="$(. /etc/os-release && echo "${ID:-}")"
    if [[ "$id" != "void" ]]; then
        if [[ "$DRY_RUN" == true ]]; then
            warn "Not a Void system (detected: '$id') — dry-run continues"
            return
        fi
        die "This installer targets Void Linux (detected: '$id'). Aborting."
    fi
    success "Detected Void Linux ($id)"
}

# ---------------- Root check ----------------
check_user() {
    if [[ "$(id -u)" -eq 0 ]]; then
        if [[ "$DRY_RUN" == true ]]; then
            warn "Running as root — dry-run continues"
        else
            die "Do not run this script as root."
        fi
    fi
    success "Running as non-root user: $(whoami)"
}

# ---------------- Mode selection ----------------
select_mode() {
    if [[ -n "$MODE" ]]; then return; fi
    if [[ -t 0 ]]; then
        local choice
        echo "Choose placement mode: [1] copy (default)  [2] symlink"
        read -r -p "Choice: " choice || choice=""
        case "$choice" in
            2|symlink|link) MODE="symlink" ;;
            *) MODE="copy" ;;
        esac
    else
        MODE="copy"
    fi
    info "Placement mode: $MODE"
}

# ---------------- Packages ----------------
PACKAGES=(
    i3 polybar rofi alacritty feh picom nerd-fonts font-awesome fontconfig
    jsoncpp jsoncpp-devel libpulse-devel alsa-lib-devel libiw-devel libmpdclient-devel
    alsa-lib libpulseaudio libmpdclient libnl3 xorg-xsetroot jq curl
    xf86-input-libinput xf86-video-intel xss-lock i3lock dex bat zsh
    zathura zathura-pdf-mupdf neovim xorg-xset
)

FAILED_PACKAGES=()

install_one() {
    local pkg="$1"
    if sudo xbps-install -S -y "$pkg"; then
        info "ok: $pkg"
        return 0
    fi
    error "Failed to install package '$pkg'."
    warn "  -> Check your internet connection, then run: sudo xbps-install -Syu"
    warn "  -> Then retry: sudo xbps-install -S -y $pkg"
    FAILED_PACKAGES+=("$pkg")
    return 1
}

install_packages() {
    info "Installing packages via xbps-install ..."
    if $DRY_RUN; then
        dry "xbps-install -S -y ${PACKAGES[*]}"
        return
    fi
    if sudo xbps-install -S -y "${PACKAGES[@]}"; then
        success "All packages installed"
    else
        warn "Bulk install failed — falling back to per-package install"
        for pkg in "${PACKAGES[@]}"; do
            install_one "$pkg" || true
        done
    fi
    # Force-reinstall polybar + jsoncpp to repair shared-library linking
    if ! $DRY_RUN; then
        info "Re-installing polybar + jsoncpp to fix shared-library linking ..."
        if sudo xbps-install -f jsoncpp jsoncpp-devel polybar; then
            success "polybar re-linked"
        else
            warn "Forced reinstall of polybar/jsoncpp failed — polybar may not launch."
            warn "  -> Run: sudo xbps-install -f jsoncpp jsoncpp-devel polybar"
            FAILED_PACKAGES+=("polybar (relink)")
        fi
        if command -v polybar >/dev/null 2>&1; then
            polybar --version || true
            if polybar --version 2>&1 | grep -q '+pulseaudio'; then info "polybar features: +pulseaudio"; else warn "polybar missing +pulseaudio feature — check libpulse-devel"; fi
            if polybar --version 2>&1 | grep -q '+alsa';    then info "polybar features: +alsa";    else warn "polybar missing +alsa feature — check alsa-lib-devel"; fi
            if polybar --version 2>&1 | grep -q '+network';  then info "polybar features: +network";  else warn "polybar missing +network feature — check libiw-devel"; fi
            if polybar --version 2>&1 | grep -q '+mpd';      then info "polybar features: +mpd";      else warn "polybar missing +mpd feature — check libmpdclient-devel"; fi
        else
            warn "polybar not found in PATH after install — check PACKAGES."
        fi
        # Refresh the font cache so JetBrains Mono / Nerd Fonts resolve
        fc-cache -fv >/dev/null 2>&1 || warn "fc-cache failed"
    fi
}

# ---------------- Backup ----------------
backup_existing() {
    local target label
    local backup_dir
    backup_dir="$HOME/.dotfiles_backup/$(date +%Y%m%d_%H%M%S)"
    for target in "$@"; do
        [[ -e "$target" ]] || continue
        label="${target#"$HOME"/}"
        if $DRY_RUN; then
            dry "backup $label -> $backup_dir/$label"
        else
            mkdir -p "$backup_dir/$(dirname "$label")"
            mv "$target" "$backup_dir/$label"
            success "Backed up $label -> $backup_dir/$label"
        fi
    done
}

# ---------------- Placement ----------------
# Repo layout: each top-level dir maps to $HOME/<that-dir>.
# Special cases: zsh/.zshrc -> ~/.zshrc, wallpapers -> ~/wallpapers
declare -A MAP=(
    [i3]=".config/i3"
    [polybar]=".config/polybar"
    [alacritty]=".config/alacritty"
    [rofi]=".config/rofi"
    [zsh]=".zshrc_dir"
    [wallpapers]="wallpapers"
)

repo_items() {
    # echoes repo top-level entries that are actual payloads
    printf '%s\n' i3 polybar alacritty rofi zsh wallpapers
}

place_files() {
    local item src dst
    for item in $(repo_items); do
        src="$REPO_DIR/$item"
        [[ -e "$src" ]] || { warn "skipping missing $item"; continue; }

        if [[ "$item" == "zsh" ]]; then
            # only .zshrc
            if [[ "$MODE" == "symlink" ]]; then
                dst="$HOME/.zshrc"
                if $DRY_RUN; then dry "symlink $src/.zshrc -> $dst";
                else backup_existing "$dst"; ln -sf "$src/.zshrc" "$dst"; success "linked ~/.zshrc"; fi
            else
                if $DRY_RUN; then dry "copy $src/.zshrc -> $HOME/.zshrc";
                else backup_existing "$HOME/.zshrc"; cp -f "$src/.zshrc" "$HOME/.zshrc"; success "copied ~/.zshrc"; fi
            fi
            continue
        fi

        local mapped
        mapped="${MAP[$item]}"
        dst="$HOME/${mapped}"

        if $DRY_RUN; then
            dry "place $src -> $dst (mode=$MODE)"
            continue
        fi

        # resolve the source directory holding the payload files
        local src_inner="$src/.config/$item"
        [[ -d "$src_inner" ]] || src_inner="$src"

        backup_existing "$dst"
        mkdir -p "$dst"
        local f
        if [[ "$MODE" == "symlink" ]]; then
            for f in "$src_inner"/*; do
                [[ -f "$f" ]] || continue
                ln -sfn "$f" "$dst/$(basename "$f")"
            done
            # ensure directories (e.g. polybar/scripts) are linked
            for d in "$src_inner"/*/; do
                [[ -d "$d" ]] || continue
                local b
                b="$(basename "$d")"
                mkdir -p "$dst/$b"
                for f in "$d"*; do
                    [[ -f "$f" ]] || continue
                    ln -sfn "$f" "$dst/$b/$(basename "$f")"
                done
            done
            success "linked $dst"
        else
            for f in "$src_inner"/*; do
                [[ -f "$f" ]] || continue
                cp -f "$f" "$dst/"
            done
            for d in "$src_inner"/*/; do
                [[ -d "$d" ]] || continue
                local b
                b="$(basename "$d")"
                mkdir -p "$dst/$b"
                for f in "$d"*; do
                    [[ -f "$f" ]] || continue
                    cp -f "$f" "$dst/$b/"
                done
            done
            success "copied $dst"
        fi
    done
}

# ---------------- xinitrc ----------------
write_xinitrc() {
    local target="$HOME/.xinitrc"
    # shellcheck disable=SC2016
    local content='#!/bin/sh
# Berserk Monochrome X session
export XDG_CURRENT_DESKTOP=i3
export XDG_SESSION_TYPE=x11

if [ -z "$DBUS_SESSION_BUS_ADDRESS" ]; then
    eval "$(dbus-launch --sh-syntax)"
fi

for d in ~/.config/autostart /etc/xdg/autostart; do
    [ -d "$d" ] && dex -a -s "$d" 2>/dev/null || true
done

exec i3'
    if $DRY_RUN; then
        dry "write $target"
        return
    fi
    backup_existing "$target"
    printf '%s\n' "$content" > "$target"
    chmod +x "$target"
    success "wrote ~/.xinitrc (exec i3)"
}

# ---------------- Services ----------------
enable_services() {
    local services=(dbus elogind NetworkManager alsa pulseaudio)
    for svc in "${services[@]}"; do
        local src="/etc/sv/$svc"
        local dst="/var/service/$svc"
        if $DRY_RUN; then
            dry "enable $svc (ln -s $src $dst)"
            continue
        fi
        if [[ ! -e "$src" ]]; then
            warn "service $svc not present at $src — skipped"
            continue
        fi
        if [[ -L "$dst" || -e "$dst" ]]; then
            info "$svc already enabled"
            continue
        fi
        sudo ln -s "$src" "$dst"
        info "enabled $svc"
    done
}

# ---------------- Preflight ----------------
preflight() {
    info "Pre-flight checks ..."
    # network
    if command -v ping >/dev/null 2>&1; then
        if ! ping -c 1 -W 2 1.1.1.1 >/dev/null 2>&1; then
            warn "No network reachability to 1.1.1.1 — package installs may fail"
        else
            success "Network reachable (1.1.1.1)"
        fi
    else
        warn "ping not available — skipping network check"
    fi
    # disk space: need >= 2GB free
    local free_kb
    free_kb="$(df -k "$HOME" | awk 'NR==2 {print $4}')"
    local free_gb=$(( free_kb / 1024 / 1024 ))
    if [[ "$free_gb" -lt 2 ]]; then
        die "Only ${free_gb}GB free on $HOME — need at least 2GB"
    fi
    success "Disk space OK (${free_gb}GB free)"
}

# ---------------- Main ----------------
main() {
    echo "=================================================="
    echo "  Void Linux - Berserk Monochrome i3 Setup"
    local mode_label="${MODE:-auto}"
    [[ "$DRY_RUN" == true ]] && mode_label="DRY-RUN $mode_label"
    echo "  Mode: $mode_label"
    echo "=================================================="

    check_os
    check_user
    preflight
    select_mode

    install_packages
    place_files
    if [[ "$DRY_RUN" == false ]]; then
        chmod +x "$HOME/.config/polybar/scripts/"* 2>/dev/null || true
    fi
    write_xinitrc
    enable_services

    echo
    success "Setup complete. ${DRY_RUN:+(dry-run — nothing was changed)}"
    if $DRY_RUN; then
        info "Re-run without --dry-run to apply changes."
        return
    fi
    if [[ ${#FAILED_PACKAGES[@]} -gt 0 ]]; then
        warn "Failed packages / steps (fix manually): ${FAILED_PACKAGES[*]}"
    fi
    print_first_steps
    cache_clean_prompt
    info "Log out and log back in (or run 'exec i3') to start the new session."
    run_verification
}

run_verification() {
    echo
    info "Running post-install verification ..."
    local rc=0
    "$REPO_DIR/verify.sh" || rc=$?
    if [[ "$rc" -eq 0 ]]; then
        success "All checks passed. Your system is ready."
        return
    fi
    warn "[!] Installation verification failed."
    local ans
    if [[ "$YES" == true ]]; then
        ans="n"
    elif [[ -t 0 ]]; then
        read -r -p "[!] Installation verification failed. Would you like to rollback to your previous configuration? (y/N) " ans || ans=""
    else
        ans=""
    fi
    if [[ "$ans" =~ ^[yY]([eE][sS])?$ ]]; then
        info "Rolling back ..."
        "$REPO_DIR/uninstall.sh" --yes || warn "Rollback uninstaller returned non-zero (non-fatal)"
        exit 1
    fi
    warn "Rollback declined — continuing with failed verification state."
    exit 1
}

cache_clean_prompt() {
    local choice
    if [[ "$YES" == true ]]; then
        info "Skipping cache clean (--yes mode)."
        return
    fi
    if [[ -t 0 ]]; then
        echo
        read -r -p "Run 'sudo xbps-remove -O' to clean orphaned packages? [y/N] " choice || choice=""
        case "$choice" in
            y|Y|yes) sudo xbps-remove -O || warn "xbps-remove -O failed (non-fatal)" ;;
            *) info "Skipped cache clean." ;;
        esac
    else
        info "Non-interactive — skipping cache clean. Run 'sudo xbps-remove -O' manually."
    fi
}

print_first_steps() {
    echo
    echo "=================================================="
    echo "  First steps"
    echo "=================================================="
    echo "  Start i3:              startx"
    echo "  Modifier key:          Super (Windows key)"
    echo ""
    echo "  Keybindings (as configured):"
    echo "    Super + Return       Open terminal"
    echo "    Super + Space        App launcher (Rofi)"
    echo "    Super + C            Close window"
    echo "    Super + Shift + R    Restart i3"
    echo "    Super + Shift + E    Exit i3"
    echo "    Super + Shift + C    Reload i3 config"
    echo "    Super + L            Lock screen (i3lock)"
    echo ""
    echo "  Verify polybar:        polybar --version"
    echo "  Polybar errors:        cat /tmp/polybar.log"
    echo "=================================================="
}

main "$@"
