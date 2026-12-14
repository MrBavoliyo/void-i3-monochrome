#!/usr/bin/env bash
#==========================================================
#  Void Linux - Berserk Monochrome i3 Setup
#  Uninstaller (state-manifest aware) — v2.3.0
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

VERSION="v2.3.0"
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
    # only a complete installation may be uninstalled
    local ts
    ts="$(state_transaction_state 2>/dev/null || true)"
    if [[ "$ts" != "complete" ]]; then
        error "Installation is not complete (transaction_state: '${ts:-none}') — refusing to uninstall."
        error "Run a successful install first, or recover the incomplete transaction."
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
        local path target hash recorded_mode
        path="$(printf '%s' "$line" | cut -f1)"
        target="$(printf '%s' "$line" | cut -f2)"
        hash="$(printf '%s' "$line" | cut -f3)"
        recorded_mode="$(printf '%s' "$line" | cut -f4)"
        [[ -z "$path" ]] && continue
        local reason=""
        local flag=""
        local vexpected=""
        [[ "$mode" == "symlink" ]] && flag="allow-external-symlink"
        if [[ "$mode" == "symlink" && -n "$target" ]]; then
            vexpected="$target"
        fi
        if ! validate_deploy_path "$path" "$flag" "$vexpected" >/dev/null 2>&1; then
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
            elif [[ -n "$recorded_mode" && "$(file_mode "$path")" != "$recorded_mode" ]]; then
                # content untouched but permissions changed (chmod-only
                # user edit): preserve in place instead of restoring the
                # backup copy with its old mode.
                reason="mode changed since install"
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
# True when two entries differ: symlink targets, file contents, file or
# directory modes, or — recursively — directory contents. Used to keep
# user work that changed after the backup was taken.
mode_tree() {
    # Newline-separated "path<TAB>mode" listing of every entry under $1,
    # used to compare permission bits recursively (diff -rq ignores them).
    local root="$1" p m
    (cd -- "$root" || exit 1
     while IFS= read -r -d '' p; do
         m="$(file_mode "$root/$p")"
         printf '%s\t%s\n' "$p" "$m"
     done < <(find . -mindepth 1 -print0 | sort -z))
}

entries_differ() {
    local a="$1" b="$2"
    if [[ -L "$a" || -L "$b" ]]; then
        [[ -L "$a" && -L "$b" ]] || return 0
        [[ "$(readlink -- "$a")" == "$(readlink -- "$b")" ]] && return 1
        return 0
    fi
    if [[ -d "$a" || -d "$b" ]]; then
        [[ -d "$a" && -d "$b" ]] || return 0
        diff -rq -- "$a" "$b" >/dev/null 2>&1 || return 0
        [[ "$(mode_tree "$a")" == "$(mode_tree "$b")" ]] && return 1
        return 0
    fi
    [[ "$(file_mode "$a")" == "$(file_mode "$b")" ]] || return 0
    cmp -s -- "$a" "$b" && return 1
    return 0
}

# Restore the most recent user-owned snapshot for each recorded backup
# target. User-modified (kept) files are never overwritten.
restore_backups() {
    # Collect backup targets recorded in the manifest (rows: backup<TAB>path)
    local -a targets=()
    while IFS= read -r p; do
        [[ -n "$p" ]] && targets+=("$p")
    done < <(state_list backup)
    if [[ ${#targets[@]} -eq 0 ]]; then
        info "No backup targets recorded — skipping restore."
        return 0
    fi
    local target rel d snap
    local hist
    hist="$(state_backup_history 2>/dev/null || true)"
    local -a dirs=()
    if [[ -n "$hist" ]]; then
        IFS=';' read -r -a dirs <<< "$hist"
    fi
    for target in "${targets[@]}"; do
        # find the most recent snapshot dir that contains this target
        snap=""
        rel="${target#"$HOME"/}"
        local i
        for ((i=${#dirs[@]}-1; i>=0; i--)); do
            d="${dirs[i]}"
            if [[ -e "$d/$rel" || -L "$d/$rel" ]]; then
                snap="$d/$rel"
                break
            fi
        done
        if [[ -z "$snap" ]]; then
            warn "no backup snapshot found for $target — skipping"
            continue
        fi
        # validate the snapshot's parent dir
        d="$(dirname -- "$snap")"
        if ! validate_backup_dir "$d" >/dev/null 2>&1; then
            warn "backup snapshot dir invalid: $d — skipping"
            continue
        fi
        # never overwrite a currently user-modified file. Directory
        # snapshots are restored entry-by-entry below, so untouched
        # siblings are still restored even when a sibling is kept.
        local skip=false
        if grep -qxF "$target" <<< "$KEPT_FILES"; then
            skip=true
        fi
        if [[ "$skip" == true ]]; then
            info "skip restore (user-modified: $target)"
            continue
        fi
        if $DRY_RUN; then
            log_dry_cmd "restore $target from $snap"
            continue
        fi
        if [[ -L "$snap" ]]; then
            # symlink snapshot: replace the link itself
            if [[ -e "$target" || -L "$target" ]]; then
                rm -rf "$target"
            fi
            mkdir -p "$(dirname -- "$target")"
            cp -a "$snap" "$target"
            success "restored $target (symlink)"
        elif [[ -f "$snap" ]]; then
            # regular file snapshot
            if [[ -e "$target" || -L "$target" ]]; then
                rm -rf "$target"
            fi
            mkdir -p "$(dirname -- "$target")"
            cp -a "$snap" "$target"
            success "restored $target (file)"
        elif [[ -d "$snap" ]]; then
            # directory snapshot: restore entry-by-entry, preserving
            # user-created entries that are not in the backup, and keeping
            # entries the user changed since the backup in place.
            mkdir -p "$target"
            local entry name tentry
            while IFS= read -r -d '' entry; do
                name="${entry#"$snap"/}"
                tentry="$target/$name"
                if [[ -e "$tentry" || -L "$tentry" ]]; then
                    if entries_differ "$entry" "$tentry"; then
                        info "skip restore (modified since backup: $tentry)"
                        continue
                    fi
                    rm -rf "$tentry"
                fi
                if ! cp -a "$entry" "$tentry"; then
                    warn "failed to restore $tentry"
                fi
            done < <(find "$snap" -mindepth 1 -maxdepth 1 -print0 | sort -z)
            success "restored $target (directory, entry-level)"
        else
            warn "snapshot type unknown for $target — skipping"
            continue
        fi
    done
    info "Backup restore complete"
}

# ----- Service links --------------------------------------------
reverse_services() {
    local link
    while IFS= read -r link; do
        [[ -z "$link" ]] && continue
        if $DRY_RUN; then
            log_dry_cmd "remove service link $link (record would be dropped)"
            continue
        fi
        if [[ -L "$link" ]]; then
            # only reverse links whose current target still matches the
            # expected service directory; never remove a repurposed link
            local rt expected
            rt="$(readlink -- "$link" 2>/dev/null || true)"
            expected="/etc/sv/${link##*/}"
            if [[ "$rt" != "$expected" ]]; then
                warn "service link $link target is '$rt' (expected $expected) — keeping link"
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

    # acquire the shared transaction lock (never in dry-run)
    if ! $DRY_RUN; then
        ensure_state_dir
        exec 9>"$LOCK_FILE"
        if ! flock -n 9; then
            die "Another installer/uninstaller instance is already running (lock: $LOCK_FILE)."
        fi
    fi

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
        local f
        while IFS= read -r f; do
            [[ -n "$f" ]] || continue
            info "preserved: $f"
        done <<< "$KEPT_FILES"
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
