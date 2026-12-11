#!/usr/bin/env bash
#==========================================================
#  Void Linux - Berserk Monochrome i3 Setup
#  Uninstaller (state-manifest aware) — v2.2.1
#==========================================================
set -euo pipefail

REPO_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
source "$REPO_DIR/lib/common.sh"
# shellcheck source=lib/state.sh
source "$REPO_DIR/lib/state.sh"
# shellcheck source=lib/manifest.sh
source "$REPO_DIR/lib/manifest.sh"
# shellcheck source=lib/validate.sh
source "$REPO_DIR/lib/validate.sh"

VERSION="v2.2.1"
YES=false
REMOVE_PACKAGES=false
DRY_RUN=false

print_help() {
    cat <<'HELP'
Usage: $0 [OPTIONS]

Removes the Berserk Monochrome setup (dotfiles, optionally packages).
Built strictly on the installation state manifest; no fallback deletion
without a valid manifest.

Options:
  --yes, -y           Non-interactive: confirm removal
  --remove-packages   Also remove packages installed by the setup (consent required)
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

log_dry_cmd() {
    $DRY_RUN && echo "[DRY-RUN] $*" >&2
    return 0
}

# ----- Manifest loading (strict, read-only) ---------------------
load_manifest() {
    if [[ ! -f "$STATE_FILE" ]]; then
        error "No state manifest found at $STATE_FILE"
        error "Nothing to uninstall without a manifest. (No fallback deletion.)"
        return 1
    fi
    if ! validate_manifest; then
        error "State manifest is invalid — refusing to delete anything."
        validate_manifest 2>&1 | sed 's/^/    /' >&2 || true
        error "Recover or remove the manifest manually once it is repaired."
        return 1
    fi
    return 0
}

# ----- Deployed-file processing ----------------------------------
# Sets KEPT_FILES (newline-separated) for user-modified files preserved.
KEPT_FILES=""
process_deployed() {
    KEPT_FILES=""
    local mode
    mode="$(state_get mode 2>/dev/null || echo copy)"
    while IFS= read -r line; do
        [[ -z "$line" ]] && continue
        local path target hash
        path="$(printf '%s' "$line" | cut -f1)"
        target="$(printf '%s' "$line" | cut -f2)"
        hash="$(printf '%s' "$line" | cut -f3)"
        [[ -z "$path" ]] && continue
        local reason=""
        local flag=""
        [[ "$mode" == "symlink" ]] && flag="allow-external-symlink"
        if ! validate_deploy_path "$path" "$flag" >/dev/null 2>&1; then
            reason="unsafe path (rejected by validator)"
        elif [[ ! -e "$path" && ! -L "$path" ]]; then
            # already gone — nothing to do
            info "already absent (skip): $path"
            continue
        elif [[ "$mode" == "symlink" ]]; then
            local rt
            rt="$(readlink -- "$path" 2>/dev/null || true)"
            if [[ -z "$rt" || "$rt" != "$target" ]]; then
                reason="symlink target changed ($rt)"
            elif [[ ! -e "$path" ]]; then
                reason="symlink is dangling"
            fi
        else
            local cur
            cur="$(hash_file "$path" 2>/dev/null || true)"
            if [[ -z "$cur" ]]; then
                reason="cannot hash file"
            elif [[ "$cur" != "$hash" ]]; then
                reason="user-modified since install"
            fi
        fi

        if [[ -n "$reason" ]]; then
            warn "preserving $path ($reason)"
            KEPT_FILES+="$path"$'\n'
            continue
        fi

        if $DRY_RUN; then
            log_dry_cmd "remove $path"
            continue
        fi
        rm -rf "$path"
        success "removed $path"
        state_remove_deployed "$path"
    done < <(state_deployed_list)

    # prune empty payload directories we installed
    for dir in "$HOME/.config/i3" "$HOME/.config/polybar" "$HOME/.config/alacritty" "$HOME/.config/rofi" "$HOME/wallpapers"; do
        if [[ -d "$dir" && ! -L "$dir" ]]; then
            if [[ -z "$(find "$dir" -mindepth 1 -print -quit 2>/dev/null)" ]]; then
                if $DRY_RUN; then
                    log_dry_cmd "rmdir $dir (empty)"
                else
                    rmdir "$dir"
                    success "removed empty dir $dir"
                fi
            fi
        fi
    done
}

# ----- Backup restore ------------------------------------------
restore_backups() {
    # restore from the canonical original backup dir only
    local backup_dir
    backup_dir="$(state_backup_dir 2>/dev/null || true)"
    if [[ -z "$backup_dir" || ! -d "$backup_dir" ]]; then
        info "No recorded backup dir — skipping restore."
        return 0
    fi
    if ! validate_backup_dir "$backup_dir" >/dev/null 2>&1; then
        warn "Recorded backup dir is invalid ($backup_dir) — skipping restore."
        return 0
    fi
    info "Restoring from backup: $backup_dir"
    local f restored=0 skipped=0
    while IFS= read -r -d '' f; do
        local rel="${f#"$backup_dir"/}"
        local dst="$HOME/$rel"
        if ! validate_deploy_path "$dst" >/dev/null 2>&1; then
            warn "backup target $dst rejected by validator — skipped"
            skipped=$((skipped+1))
            continue
        fi
        if [[ -e "$dst" || -L "$dst" ]]; then
            # live file exists: only restore if it is NOT user-modified (kept file)
            if [[ -n "$(grep -F -x "$dst" <<< "$KEPT_FILES")" ]]; then
                info "skip restore (user-modified: $rel)"
                skipped=$((skipped+1))
                continue
            fi
            if [[ -f "$dst" && ! -L "$dst" ]]; then
                # deployed file not in KEPT_FILES should have been removed above;
                # if it still exists it is unexpected — keep it, don't overwrite
                warn "live file $rel still present — keeping it (not overwriting)"
                skipped=$((skipped+1))
                continue
            fi
        fi
        if $DRY_RUN; then
            log_dry_cmd "restore $rel -> $dst"
            continue
        fi
        rm -rf "$dst"
        mkdir -p "$(dirname -- "$dst")"
        cp -a "$f" "$dst"
        restored=$((restored+1))
        success "restored $rel"
    done < <(find "$backup_dir" -type f -print0 | sort -z)
    info "Backup restore complete ($restored restored, $skipped skipped)"
}

# ----- Service links --------------------------------------------
reverse_services() {
    local link
    while IFS= read -r link; do
        [[ -z "$link" ]] && continue
        if [[ -L "$link" ]]; then
            if $DRY_RUN; then
                log_dry_cmd "remove service link $link"
                continue
            fi
            sudo rm -f "$link" 2>/dev/null || rm -f "$link" 2>/dev/null || warn "could not remove service link: $link"
            success "removed service link $link"
        else
            info "service link already gone (skip): $link"
        fi
        state_remove_row_matching service_link "$link"
    done < <(state_service_links_created)
}

# ----- Packages ---------------------------------------------------
remove_packages() {
    [[ "$REMOVE_PACKAGES" == true ]] || return 0
    local -a pkgs=()
    while IFS= read -r pkg; do [[ -n "$pkg" ]] && pkgs+=("$pkg"); done <<< "$(state_packages_installed_by_project)"
    if [[ ${#pkgs[@]} -eq 0 ]]; then
        info "No net-new packages recorded — nothing to remove."
        return 0
    fi
    warn "Only packages recorded as newly-installed by this project will be removed: ${pkgs[*]}"
    warn "Pre-existing packages are NEVER removed."
    if [[ "$YES" != true ]]; then
        local ans
        read -r -p "Remove these ${#pkgs[@]} package(s)? [y/N] " ans || ans=""
        [[ "$ans" =~ ^[yY]([eE][sS])?$ ]] || { info "Aborted package removal."; return 0; }
    fi
    if $DRY_RUN; then
        log_dry_cmd "sudo xbps-remove ${pkgs[*]}"
        return 0
    fi
    sudo xbps-remove "${pkgs[@]}" || warn "Some packages failed to remove — fix manually."
}

main() {
    echo "=================================================="
    echo "  Void Linux - Berserk Monochrome i3 Setup"
    echo "  Uninstaller ($VERSION)"
    echo "=================================================="

    load_manifest || exit 1

    if [[ "$YES" != true ]]; then
        local ans
        echo "This will remove the Berserk Monochrome configs (restoring backups)."
        read -r -p "Continue? [y/N] " ans || ans=""
        [[ "$ans" =~ ^[yY]([eE][sS])?$ ]] || { info "Aborted."; exit 0; }
    fi

    if $DRY_RUN; then
        info "Dry-run — nothing will be changed:"
    fi

    process_deployed
    restore_backups
    reverse_services
    remove_packages

    # manifest cleanup (skip when kept files remain)
    if [[ -n "$KEPT_FILES" ]]; then
        warn "Some files were preserved (user-modified) — keeping the state manifest."
        echo "$KEPT_FILES" | while IFS= read -r f; do [[ -n "$f" ]] && info "preserved: $f"; done
    elif ! $DRY_RUN; then
        rm -f "$STATE_FILE"
        info "state manifest removed"
    else
        info "Dry-run: state manifest left untouched"
    fi

    echo
    success "Uninstall complete. Log out and back in (or 'exec i3') to return to default."
}

main "$@"
