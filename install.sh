#!/usr/bin/env bash
#==========================================================
#  Void Linux - Berserk Monochrome i3 Setup
#  Installer
#==========================================================
set -euo pipefail

REPO_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
DRY_RUN=false
MODE=""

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

# ---------------- Args ----------------
for arg in "$@"; do
    case "$arg" in
        --dry-run|-n) DRY_RUN=true ;;
        --mode=*)     MODE="${arg#*=}" ;;
        -h|--help)
            echo "Usage: $0 [--dry-run] [--mode=copy|symlink]"
            exit 0 ;;
        *) die "Unknown argument: $arg (try --help)" ;;
    esac
done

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
    # Window manager / compositor / launcher
    i3 picom polybar rofi feh
    # Terminal / editor / tools
    alacritty neovim git curl zsh
    # Documents
    zathura zathura-pdf-mupdf
    # Xorg + input + graphics
    xorg-minimal xorg-server xinit mesa-dri xf86-input-libinput dex
    # Audio
    alsa-utils pulseaudio pavucontrol alsa dbus
    # System
    elogind NetworkManager
    # Fonts / icons
    nerd-fonts font-awesome5 fontconfig jsoncpp
    # Utilities for scripts / transparency
    xorg-xsetroot jq curl
)

install_packages() {
    info "Installing packages via xbps-install ..."
    if $DRY_RUN; then
        dry "xbps-install -S -y ${PACKAGES[*]}"
        return
    fi
    if sudo xbps-install -S -y "${PACKAGES[@]}"; then
        success "All packages installed"
        return
    fi
    warn "Bulk install failed — falling back to per-package install"
    local failed=()
    for pkg in "${PACKAGES[@]}"; do
        if sudo xbps-install -S -y "$pkg"; then
            info "ok: $pkg"
        else
            error "failed: $pkg"
            failed+=("$pkg")
        fi
    done
    if [[ ${#failed[@]} -gt 0 ]]; then
        warn "Failed packages (manual install required): ${failed[*]}"
    fi
    # Refresh the font cache so JetBrains Mono / Nerd Fonts resolve
    if ! $DRY_RUN; then
        fc-cache -fv >/dev/null 2>&1 || true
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
# Special cases: zsh/.zshrc -> ~/.zshrc, wallpapers -> ~/.config/wallpapers
declare -A MAP=(
    [i3]=".config/i3"
    [polybar]=".config/polybar"
    [alacritty]=".config/alacritty"
    [rofi]=".config/rofi"
    [zsh]=".zshrc_dir"
    [wallpapers]=".config/wallpapers"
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
        if [[ "$item" == "wallpapers" ]]; then
            dst="$HOME/.config/wallpapers"
        else
            dst="$HOME/${mapped}"
        fi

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
        if [[ "$item" == "polybar" ]] && [[ -f "$dst/launch.sh" ]]; then
            chmod +x "$dst/launch.sh" "$dst/scripts/weather-openmap.sh" 2>/dev/null || true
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
    if [[ "$DRY_RUN" == false ]]; then
        info "Log out and log back in (or run 'exec i3') to start the new session."
    fi
}

main "$@"
