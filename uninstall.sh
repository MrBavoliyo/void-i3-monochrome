#!/usr/bin/env bash
#==========================================================
#  Void Linux - Berserk Monochrome i3 Setup
#  Uninstaller (state-manifest aware)
#==========================================================
set -euo pipefail

REPO_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
source "$REPO_DIR/lib/common.sh"
# shellcheck source=lib/state.sh
source "$REPO_DIR/lib/state.sh"
# shellcheck source=lib/manifest.sh
source "$REPO_DIR/lib/manifest.sh"

VERSION="v2.2.0"
YES=false
REMOVE_PACKAGES=false
DRY_RUN=false

print_help() {
    cat <<'HELP'
Usage: $0 [OPTIONS]

Removes the Berserk Monochrome setup (dotfiles, optionally packages).
Built on the installation state manifest (~/.local/state/void-i3-monochrome/manifest.tsv)
if present; otherwise falls back to known paths.

Options:
  --yes, -y           Non-interactive: confirm removal
  --remove-packages   Also remove packages installed by the setup (prompts unless --yes)
  --dry-run, -n       Print what would happen; change nothing
  --help, -h          Show this help and exit
  --version, -v       Print version and exit
HELP
}

for arg in "$@"; do
    case "$arg" in
        --dry-run|-n) DRY_RUN=true ;;
        --yes|-y)     YES=true ;;
        --remove-packages) REMOVE_PACKAGES=true ;;
        -h|--help)    print_help; exit 0 ;;
        -v|--version) echo "$VERSION"; exit 0 ;;
        *) die "Unknown argument: $arg (try --help)" ;;
    esac
done

if [[ "$(id -u)" -eq 0 ]] && [[ "$DRY_RUN" != true ]]; then
    die "Do not run this script as root."
fi

fallback_targets() {
    printf '%s\n' \
        "$HOME/.config/i3" \
        "$HOME/.config/polybar" \
        "$HOME/.config/alacritty" \
        "$HOME/.config/rofi" \
        "$HOME/wallpapers" \
        "$HOME/.xinitrc" \
        "$HOME/.zshrc"
}

restore_backups() {
    local backup_dir
    backup_dir="$(state_get backup_dir 2>/dev/null || true)"
    if [[ -z "$backup_dir" || ! -d "$backup_dir" ]]; then
        warn "No backup directory recorded in state — skipping restore."
        return 0
    fi
    info "Restoring from backup: $backup_dir"
    local f
    while IFS= read -r -d '' f; do
        local rel="${f#"$backup_dir"/}"
        local dst="$HOME/$rel"
        if $DRY_RUN; then
            echo "[DRY-RUN] restore $rel -> $dst"
        else
            rm -rf "$dst"
            mkdir -p "$(dirname "$dst")"
            cp -a "$f" "$dst"
            success "restored $rel"
        fi
    done < <(find "$backup_dir" -type f -print0 | sort -z)
}

remove_state_managed() {
    if [[ -f "$STATE_FILE" ]] && state_complete; then
        while IFS=$'\t' read -r path hash; do
            [[ -z "$path" ]] && continue
            if [[ -e "$path" || -L "$path" ]]; then
                if $DRY_RUN; then
                    echo "[DRY-RUN] remove $path"
                else
                    rm -rf "$path"
                    success "removed $path"
                fi
            fi
            state_remove_deployed "$path"
        done < <(state_deployed_list)
        return 0
    fi
    # fallback: known paths
    local t
    while IFS= read -r t; do
        [[ -z "$t" ]] && continue
        if [[ -e "$t" || -L "$t" ]]; then
            if $DRY_RUN; then
                echo "[DRY-RUN] remove $t"
            else
                rm -rf "$t"
                success "removed $t"
            fi
        fi
    done < <(fallback_targets)
}

remove_packages() {
    [[ "$REMOVE_PACKAGES" == true ]] || return 0
    local -a pkgs=()
    while IFS= read -r pkg; do [[ -n "$pkg" ]] && pkgs+=("$pkg"); done <<< "$(packages_for required)"
    warn "This will remove packages installed by the setup: ${pkgs[*]}"
    if [[ "$YES" != true ]]; then
        local ans
        read -r -p "Continue? [y/N] " ans || ans=""
        [[ "$ans" =~ ^[yY]([eE][sS])?$ ]] || { info "Aborted package removal."; return 0; }
    fi
    if $DRY_RUN; then
        echo "[DRY-RUN] sudo xbps-remove ${pkgs[*]}"
        return 0
    fi
    # never remove unrelated packages: only the exact names from the manifest
    sudo xbps-remove "${pkgs[@]}" || warn "Some packages failed to remove — fix manually."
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

    remove_state_managed
    restore_backups
    rm -f "$STATE_FILE"
    remove_packages

    echo
    success "Uninstall complete. Log out and back in (or 'exec i3') to return to default."
}

main "$@"
