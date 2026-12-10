#!/usr/bin/env bash
#==========================================================
#  Void Linux - Berserk Monochrome i3 Setup
#  Uninstaller
#==========================================================
set -euo pipefail

YES=false
REMOVE_PACKAGES=false
DRY_RUN=false

info()    { printf '[INFO]    %s\n' "$*"; }
success() { printf '[SUCCESS] %s\n' "$*"; }
warn()    { printf '[WARNING] %s\n' "$*" >&2; }
error()   { printf '[ERROR]   %s\n' "$*" >&2; }
die()     { error "$*"; exit 1; }

print_help() {
    cat <<'HELP'
Usage: $0 [OPTIONS]

Removes the Berserk Monochrome setup (dotfiles, backups, optionally packages).

Options:
  --yes, -y           Non-interactive: confirm removal
  --remove-packages   Also remove installed packages (prompted for confirmation unless --yes)
  --dry-run, -n       Print what would happen; change nothing
  --help, -h          Show this help and exit
  --version, -v       Print version and exit

Backups made by install.sh are restored from ~/.dotfiles_backup/<latest>/
HELP
}

for arg in "$@"; do
    case "$arg" in
        --dry-run|-n) DRY_RUN=true ;;
        --yes|-y)     YES=true ;;
        --remove-packages) REMOVE_PACKAGES=true ;;
        -h|--help)    print_help; exit 0 ;;
        -v|--version) echo "v2.0.0"; exit 0 ;;
        *) die "Unknown argument: $arg (try --help)" ;;
    esac
done

[[ "$(id -u)" -eq 0 ]] && die "Do not run this script as root."

restore_backups() {
    local latest backup_dir
    latest="$(find "$HOME/.dotfiles_backup" -maxdepth 1 -mindepth 1 -type d 2>/dev/null | sort | tail -1)"
    if [[ -z "$latest" ]]; then
        warn "No backups found in ~/.dotfiles_backup/"
        return
    fi
    backup_dir="$latest"
    info "Restoring from backup: $backup_dir"
    while IFS= read -r f; do
        local rel="${f#"$backup_dir"}"
        local dst="$HOME/$rel"
        if $DRY_RUN; then
            echo "[DRY-RUN] restore $rel -> $dst"
        else
            mkdir -p "$(dirname "$dst")"
            [[ -e "$dst" || -L "$dst" ]] && rm -rf "$dst"
            cp -r "$f" "$dst"
            success "restored $rel"
        fi
    done < <(find "$backup_dir" -type f | sort)
}

remove_configs() {
    local targets=(
        "$HOME/.config/i3"
        "$HOME/.config/polybar"
        "$HOME/.config/alacritty"
        "$HOME/.config/rofi"
        "$HOME/.config/wallpapers"
        "$HOME/.xinitrc"
        "$HOME/.zshrc"
    )
    for t in "${targets[@]}"; do
        if [[ -e "$t" || -L "$t" ]]; then
            if $DRY_RUN; then
                echo "[DRY-RUN] remove $t"
            else
                rm -rf "$t"
                success "removed $t"
            fi
        fi
    done
}

remove_packages() {
    [[ "$REMOVE_PACKAGES" == true ]] || return
    warn "This will remove packages installed by the setup (i3, polybar, rofi, alacritty, feh, ...)."
    if [[ "$YES" != true ]]; then
        local ans
        read -r -p "Continue? [y/N] " ans || ans=""
        [[ "$ans" =~ ^[yY]([eE][sS])?$ ]] || { info "Aborted package removal."; return; }
    fi
    if $DRY_RUN; then
        echo "[DRY-RUN] sudo xbps-remove ..."
        return
    fi
    sudo xbps-remove i3 picom polybar rofi feh alacritty zathura zathura-pdf-mupdf xss-lock i3lock || warn "Some packages failed to remove — fix manually."
}

main() {
    echo "=================================================="
    echo "  Void Linux - Berserk Monochrome i3 Setup"
    echo "  Uninstaller"
    echo "=================================================="

    if [[ "$YES" != true ]]; then
        local ans
        echo "This will remove the Berserk Monochrome configs and restore backups."
        read -r -p "Continue? [y/N] " ans || ans=""
        [[ "$ans" =~ ^[yY]([eE][sS])?$ ]] || { info "Aborted."; exit 0; }
    fi

    remove_configs
    restore_backups
    remove_packages

    echo
    success "Uninstall complete. Log out and back in (or 'exec i3') to return to default."
}

main "$@"
