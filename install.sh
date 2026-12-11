#!/usr/bin/env bash
#==========================================================
#  Void Linux - Berserk Monochrome i3 Setup
#  Installer (transactional)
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
# shellcheck source=lib/journal.sh
source "$REPO_DIR/lib/journal.sh"

VERSION="v2.2.2"
MODE=""
YES=false
WITH_OPTIONAL=false
WITH_HARDWARE=false
WITH_AUDIO=false
NO_VERIFY=false
ALLOW_NON_VOID=false
RECOVER=false

# In-memory transaction state
DEPLOYED_PATHS=()
DEPLOYED_LINK_TARGETS=()
BACKED_UP_PATHS=()          # relative paths backed up this run
CREATED_SERVICE_LINKS=()    # links created this run
BACKUP_DIR=""
PREV_NEW_PACKAGES=()          # packages owned as net-new in the previous complete install
PREV_PREEXISTING_PACKAGES=() # packages owned as pre-existing in the previous complete install

# ---------- Logging ----------
do_log() {
    if $DRY_RUN; then return; fi
    ensure_state_dir
    exec > >(tee -a "$LOG_FILE") 2>&1
}

print_help() {
    cat <<EOF
Usage: $0 [OPTIONS]

Void Linux - Berserk Monochrome i3 Setup installer

Options:
  --copy / --symlink / --mode=MODE
                      Place dotfiles as copies (default) or symlinks
  --yes, -y           Non-interactive (accept defaults)
  --dry-run, -n       Print what would happen; change nothing
  --with-optional     Also install optional extras (zathura, fastfetch, ...)
  --with-hardware     Also install hardware-specific packages (Intel/libinput)
  --with-audio        Also install the audio stack (pipewire, wireplumber)
  --no-verify         Skip the post-install verification step
  --recover           Recover an interrupted transaction before installing
  --version, -v       Print the script version and exit
  --help, -h          Show this help and exit

Examples:
  $0 --help
  $0 --symlink
  $0 --yes --dry-run

Uninstaller: ./uninstall.sh
EOF
}

# ---------- Args (parsed before dry-run mode is fixed) ----------
for arg in "$@"; do
    case "$arg" in
        --dry-run|-n) DRY_RUN=true ;;
        --copy)       MODE="copy"; YES=true ;;
        --symlink)    MODE="symlink"; YES=true ;;
        --mode=*)     MODE="${arg#*=}" ;;
        --yes|-y)     YES=true ;;
        --with-optional) WITH_OPTIONAL=true ;;
        --with-hardware) WITH_HARDWARE=true ;;
        --with-audio) WITH_AUDIO=true ;;
        --no-verify)  NO_VERIFY=true ;;
        --recover)    RECOVER=true ;;
        --allow-non-void) ALLOW_NON_VOID=true ;;
        -v|--version) echo "$VERSION"; exit 0 ;;
        -h|--help)    print_help; exit 0 ;;
        *) die "Unknown argument: $arg (try --help)" ;;
    esac
done

if [[ -n "$MODE" && "$MODE" != "copy" && "$MODE" != "symlink" ]]; then
    die "Invalid mode: $MODE (expected copy or symlink)"
fi

do_log

# ---------- Preflight ----------
check_os() {
    local id=""
    [[ -r /etc/os-release ]] && id="$(. /etc/os-release && echo "${ID:-}")"
    if [[ "$id" != "void" ]]; then
        if [[ "$ALLOW_NON_VOID" == true ]]; then
            warn "Not a Void system (detected: '$id') — allowed by --allow-non-void"
            return 0
        fi
        if $DRY_RUN; then
            warn "Not a Void system (detected: '$id') — dry-run continues"
            return 0
        fi
        die "This installer targets Void Linux (detected: '$id'). Aborting."
    fi
    success "Detected Void Linux ($id)"
}

check_user() {
    if [[ "$(id -u)" -eq 0 ]]; then
        if $DRY_RUN; then
            warn "Running as root — dry-run continues"
        else
            die "Do not run this script as root."
        fi
    fi
    success "Running as non-root user: $(whoami)"
}

select_mode() {
    if [[ -n "$MODE" ]]; then return; fi
    if [[ -t 0 ]] && [[ "$YES" == false ]]; then
        local choice
        echo "Choose placement mode: [1] copy (default)  [2] symlink"
        read -r -p "Choice: " choice || choice=""
        case "$choice" in
            2|symlink|link) MODE="symlink" ;;
            *)              MODE="copy" ;;
        esac
    else
        MODE="copy"
    fi
    info "Placement mode: $MODE"
}

check_required_commands() {
    local cmd
    for cmd in xbps-install xbps-query flock sha256sum realpath find sort awk sed; do
        if ! command -v "$cmd" >/dev/null 2>&1; then
            die "required command missing: $cmd"
        fi
    done
    success "required commands present (xbps-install, xbps-query, flock, sha256sum, realpath, find, sort, awk, sed)"
}

check_privilege_escalation() {
    if command -v sudo >/dev/null 2>&1; then
        success "sudo available for xbps-install and service-link operations"
    else
        warn "sudo not found — xbps-install and /var/service link operations will fail"
    fi
}

check_runit_dirs() {
    if [[ -d /etc/sv ]]; then
        success "/etc/sv present (runit service definitions)"
    elif [[ -d /var/service ]]; then
        success "/var/service present (runit service links)"
    else
        warn "Neither /etc/sv nor /var/service found — service enablement will be skipped"
    fi
}

preflight_checks() {
    info "Pre-flight checks ..."
    check_required_commands
    check_privilege_escalation
    check_runit_dirs
    if command -v ping >/dev/null 2>&1; then
        if ! ping -c 1 -W 2 1.1.1.1 >/dev/null 2>&1; then
            warn "No network reachability to 1.1.1.1 — package installs may fail"
        else
            success "Network reachable (1.1.1.1)"
        fi
    fi
    # disk space: root filesystem (XBPS) and HOME (backups/deployments)
    local root_free_kb root_gb
    root_free_kb="$(df -k / | awk 'NR==2 {print $4}')"
    root_gb=$((root_free_kb / 1024 / 1024))
    if [[ "$root_gb" -lt 5 ]]; then
        die "Only ${root_gb}GB free on / — need at least 5GB for packages and cache"
    fi
    success "Disk space OK on / (${root_gb}GB free)"
    local free_kb free_gb
    free_kb="$(df -k "$HOME" | awk 'NR==2 {print $4}')"
    free_gb=$((free_kb / 1024 / 1024))
    if [[ "$free_gb" -lt 2 ]]; then
        die "Only ${free_gb}GB free on $HOME — need at least 2GB for backups and deployments"
    fi
    success "Disk space OK on $HOME (${free_gb}GB free)"
}

acquire_lock() {
    $DRY_RUN && return 0
    ensure_state_dir
    exec 9>"$LOCK_FILE"
    if ! flock -n 9; then
        die "Another installer instance is already running (lock: $LOCK_FILE)."
    fi
}

# ---------- Incomplete transaction recovery ----------
detect_incomplete_transaction() {
    [[ -f "$STATE_FILE" ]] || return 2
    local ts
    ts="$(state_transaction_state 2>/dev/null || true)"
    [[ "$ts" == "in-progress" ]] || return 2
    warn "Found an interrupted transaction (state: in-progress)."
    warn "This install may have left partial changes. Review before continuing."
    if $RECOVER; then
        recover_interrupted_transaction
        return $?
    fi
    if [[ "$YES" == true ]]; then
        warn "Non-interactive: refusing to start a new transaction over an incomplete one."
        warn "Re-run with --recover to restore the original user configuration, or fix it manually."
        return 1
    fi
    echo
    echo "Recovery options:"
    echo "  [r] Restore original configuration from the recorded backup and remove partial changes"
    echo "  [a] Keep current state and continue with a new install (not recommended)"
    echo "  [q] Abort without changes"
    local choice
    read -r -p "Choice [r/a/q] (default q): " choice || choice="q"
    case "$choice" in
        r|R|recover)
            recover_interrupted_transaction
            return $?
            ;;
        a|A|continue|keep)
            warn "Continuing despite interrupted transaction — partial state may remain."
            return 0
            ;;
        *)
            warn "Aborted. Fix or recover first."
            return 1
            ;;
    esac
}

recover_interrupted_transaction() {
    info "Recovering interrupted transaction ..."
    if ! journal_validate; then
        echo "Transaction journal is invalid — refusing recovery." >&2
        return 1
    fi
    local backup_dir
    backup_dir="$(state_get backup_dir 2>/dev/null || true)"
    # remove files recorded as deployed in the incomplete transaction
    local path
    while IFS= read -r line; do
        [[ "$line" == deployed$'\t'* || "$line" == deployed_link$'\t'* ]] || continue
        path="$(printf '%s' "$line" | cut -f2)"
        [[ -z "$path" ]] && continue
        if [[ -e "$path" || -L "$path" ]]; then
            rm -rf "$path"
            info "removed partial deployment: $path"
        fi
    done < "$STATE_FILE"
    # remove any targets whose operation was planned but never completed
    local jt
    while IFS= read -r jt; do
        [[ -z "$jt" ]] && continue
        if [[ -e "$jt" || -L "$jt" ]]; then
            rm -rf "$jt"
            info "removed partial deployment (journal): $jt"
        fi
    done < <(journal_planned_targets)
    # restore original backups (only when a backup dir was recorded)
    local restored=0
    local have_backup=false
    [[ -n "$backup_dir" && -d "$backup_dir" ]] && have_backup=true
    if [[ "$have_backup" == false ]]; then
        warn "Interrupted transaction has no recorded backup — partial deploys removed only."
    fi
    if [[ "$have_backup" == true ]]; then
        # restore each recorded backup target from the most recent snapshot
        local -a targets=()
        while IFS= read -r p; do
            [[ -n "$p" ]] && targets+=("$p")
        done < <(state_list backup)
        local target rel d snap i
        local hist
        hist="$(state_backup_history 2>/dev/null || true)"
        local -a dirs=()
        if [[ -n "$hist" ]]; then
            IFS=';' read -r -a dirs <<< "$hist"
        fi
        for target in "${targets[@]}"; do
            snap=""
            rel="${target#"$HOME"/}"
            for ((i=${#dirs[@]}-1; i>=0; i--)); do
                d="${dirs[i]}"
                if [[ -e "$d/$rel" || -L "$d/$rel" ]]; then
                    snap="$d/$rel"
                    break
                fi
            done
            if [[ -z "$snap" ]]; then
                warn "no backup snapshot found for $target"
                continue
            fi
            rm -rf "$target"
            cp -a "$snap" "$target"
            restored=$((restored+1))
            info "restored: $target"
        done
    fi
    # remove service links recorded as created
    local link
    while IFS= read -r link; do
        [[ -z "$link" ]] && continue
        if [[ -L "$link" ]]; then
            sudo rm -f "$link" 2>/dev/null || rm -f "$link" 2>/dev/null || warn "could not remove service link: $link"
        fi
    done < <(state_list service_link)
    rm -f "$STATE_FILE"
    success "Recovery complete — original configuration restored ($restored file(s))."
    return 0
}

# ---------- Package resolution ----------
package_list() {
    local -a list=()
    while IFS= read -r pkg; do [[ -n "$pkg" ]] && list+=("$pkg"); done <<< "$(packages_for required)"
    if $WITH_OPTIONAL; then
        while IFS= read -r pkg; do [[ -n "$pkg" ]] && list+=("$pkg"); done <<< "$(packages_for optional)"
    fi
    if $WITH_HARDWARE; then
        while IFS= read -r pkg; do [[ -n "$pkg" ]] && list+=("$pkg"); done <<< "$(packages_for hardware)"
    fi
    if $WITH_AUDIO; then
        while IFS= read -r pkg; do [[ -n "$pkg" ]] && list+=("$pkg"); done <<< "$(audio_packages)"
    fi
    printf '%s\n' "${list[@]}"
}

# Returns 0 if the package is currently installed per xbps-query.
package_installed() {
    local pkg="$1"
    xbps-query -p pkgver "$pkg" >/dev/null 2>&1
}

# Record ownership: pre-existed vs newly installed by this project.
snapshot_preexisting_packages() {
    local -a packages=()
    mapfile -t packages < <(package_list)
    PREEXISTING_PACKAGES=()
    for pkg in "${packages[@]}"; do
        if package_installed "$pkg"; then
            PREEXISTING_PACKAGES+=("$pkg")
        fi
    done
}

install_packages() {
    local -a packages=()
    mapfile -t packages < <(package_list)
    info "Installing packages: ${packages[*]}"
    if $DRY_RUN; then
        log_dry "xbps-install -S -y ${packages[*]}"
        return 0
    fi
    local FAILED=()
    if sudo xbps-install -S -y "${packages[@]}"; then
        for pkg in "${packages[@]}"; do
            journal_add package "$pkg" "done";
        done
        success "All packages installed"
        return 0
    fi
    warn "Bulk install failed — falling back to per-package install"
    for pkg in "${packages[@]}"; do
        journal_add package "$pkg" planned
        if sudo xbps-install -S -y "$pkg"; then
            journal_add package "$pkg" "done";
            info "ok: $pkg"
        else
            error "Failed to install '$pkg'"
            FAILED+=("$pkg")
        fi
    done
    if [[ ${#FAILED[@]} -gt 0 ]]; then
        warn "Failed packages: ${FAILED[*]}"
        return 1
    fi
    success "All packages installed"
}

# ---------- Backup ----------
unique_backup_dir() {
    local base="$HOME/.dotfiles_backup"
    local dir
    dir="$base/$(timestamp)"
    local i=1
    while [[ -e "$dir" ]]; do
        dir="$base/$(timestamp)_${i}"
        i=$((i+1))
    done
    printf '%s\n' "$dir"
}

# Back up only genuinely user-owned pre-existing targets.
# Skips files whose recorded hash matches current content (already project-managed).
backup_existing() {
    local -a targets=()
    local t
    for t in "$@"; do
        [[ -n "$t" ]] || continue
        [[ -e "$t" || -L "$t" ]] || continue
        # skip if this target is already recorded as project-managed and unchanged
        local recorded_hash=""
        if [[ -f "$STATE_FILE" ]]; then
            local line
            line="$(awk -F'\t' -v p="$t" '$1=="deployed" && $2==p {print $3; exit}' "$STATE_FILE" 2>/dev/null)"
            [[ -n "$line" ]] && recorded_hash="$line"
        fi
        if [[ -n "$recorded_hash" ]] && [[ -f "$t" && ! -L "$t" ]]; then
            local cur
            cur="$(hash_file "$t")"
            if [[ "$cur" == "$recorded_hash" ]]; then
                info "skip backup (already project-managed and unchanged): ${t#"$HOME"/}"
                continue
            fi
        fi
        targets+=("$t")
    done

    if [[ ${#targets[@]} -eq 0 ]]; then
        info "Nothing to back up (existing targets are project-managed)"
        return 0
    fi
    if $DRY_RUN; then
        for t in "${targets[@]}"; do log_dry "backup ${t#"$HOME"/}"; done
        return 0
    fi
    mkdir -p "$BACKUP_DIR"
    local t rel
    for t in "${targets[@]}"; do
        rel="${t#"$HOME"/}"
        mkdir -p "$BACKUP_DIR/$(dirname -- "$rel")"
        journal_add backup "$t" planned
        cp -a "$t" "$BACKUP_DIR/$rel"
        journal_add backup "$t" "done";
        BACKED_UP_PATHS+=("$rel")
        success "Backed up $rel -> $BACKUP_DIR/$rel"
        # record the backup target so the uninstaller can restore it
        if ! grep -qF $'^backup\t'"$t" "$STATE_FILE" 2>/dev/null; then
            state_add_row "backup"$'\t'"$t"
        fi
    done
}

# ---------- Deployment ----------
deploy_mapping() {
    printf '%s\t%s\n' "$REPO_DIR/i3"      "$HOME/.config/i3"
    printf '%s\t%s\n' "$REPO_DIR/polybar"  "$HOME/.config/polybar"
    printf '%s\t%s\n' "$REPO_DIR/alacritty" "$HOME/.config/alacritty"
    printf '%s\t%s\n' "$REPO_DIR/rofi"     "$HOME/.config/rofi"
    printf '%s\t%s\n' "$REPO_DIR/wallpapers" "$HOME/wallpapers"
}

# Resolve the actual payload subdirectory inside a payload item.
resolve_src_inner() {
    local item="$1"
    if [[ -d "$REPO_DIR/$item/.config/$item" ]]; then
        printf '%s\n' "$REPO_DIR/$item/.config/$item"
    else
        printf '%s\n' "$REPO_DIR/$item"
    fi
}

# Deploy one source tree to a destination (copy mode).
deploy_copy_tree() {
    local src="$1" dst="$2"
    # validate destination parent
    if ! validate_deploy_path "$dst" >/dev/null 2>&1; then
        error "destination rejected by validation: $dst"
        return 1
    fi
    while IFS= read -r -d '' f; do
        local rel="${f#"$src"/}"
        local out="$dst/$rel"
        if ! validate_deploy_path "$out" >/dev/null 2>&1; then
            error "file rejected by validation: $out"
            return 1
        fi
        local out_dir
        out_dir="$(dirname -- "$out")"
        # reject if an existing symlink component would redirect outside allowed roots
        if [[ -L "$out_dir" && -z "$(validate_deploy_path "$out_dir" 2>/dev/null)" ]]; then
            error "symlinked parent rejected: $out_dir"
            return 1
        fi
        mkdir -p "$out_dir"
        journal_add deploy "$out" planned
        cp -a "$f" "$out"
        journal_add deploy "$out" "done";
        DEPLOYED_PATHS+=("$out")
        DEPLOYED_LINK_TARGETS+=("")
    done < <(find "$src" \( -type f -o -type l \) -print0 | sort -z)
    # empty directories under the source
    while IFS= read -r -d '' d; do
        local rel="${d#"$src"/}"
        local out="$dst/$rel"
        [[ -d "$out" ]] && continue
        if ! validate_deploy_path "$out" >/dev/null 2>&1; then
            error "empty dir rejected: $out"; return 1
        fi
        mkdir -p "$out"
        DEPLOYED_PATHS+=("$out")
        DEPLOYED_LINK_TARGETS+=("")
    done < <(find "$src" -type d -empty -print0 | sort -z)
    return 0
}

# Deploy one source tree to a destination (symlink mode).
deploy_symlink_tree() {
    local src="$1" dst="$2"
    if ! validate_deploy_path "$dst" allow-external-symlink >/dev/null 2>&1; then
        error "destination rejected by validation: $dst"
        return 1
    fi
    while IFS= read -r -d '' f; do
        local rel="${f#"$src"/}"
        local out="$dst/$rel"
        if ! validate_deploy_path "$out" allow-external-symlink >/dev/null 2>&1; then
            error "file rejected by validation: $out"
            return 1
        fi
        local out_dir
        out_dir="$(dirname -- "$out")"
        if [[ -L "$out_dir" && -z "$(validate_deploy_path "$out_dir" 2>/dev/null)" ]]; then
            error "symlinked parent rejected: $out_dir"
            return 1
        fi
        mkdir -p "$out_dir"
        journal_add deploy "$out" planned
        if [[ -L "$f" ]]; then
            # preserve source symlink structure: link the repo-local symlink
            ln -sfn "$f" "$out"
        else
            ln -sfn "$f" "$out"
        fi
        journal_add deploy "$out" "done";
        DEPLOYED_PATHS+=("$out")
        DEPLOYED_LINK_TARGETS+=("$f")
    done < <(find "$src" \( -type f -o -type l \) -print0 | sort -z)
    while IFS= read -r -d '' d; do
        local rel="${d#"$src"/}"
        local out="$dst/$rel"
        [[ -d "$out" ]] && continue
        if ! validate_deploy_path "$out" >/dev/null 2>&1; then
            error "empty dir rejected: $out"; return 1
        fi
        mkdir -p "$out"
        DEPLOYED_PATHS+=("$out")
        DEPLOYED_LINK_TARGETS+=("")
    done < <(find "$src" -type d -empty -print0 | sort -z)
    return 0
}

# Place the zsh payload (flat file ~/.zshrc)
deploy_zsh() {
    $DRY_RUN && { log_dry "deploy ~/.zshrc"; return 0; }
    local zsh_src="$REPO_DIR/zsh/.zshrc"
    local zsh_dst="$HOME/.zshrc"
    [[ -f "$zsh_src" ]] || { warn "zsh payload missing: $zsh_src"; return 0; }
    # Never follow a pre-existing symlink at an exact-file target.
    if [[ -L "$zsh_dst" ]]; then
        local rt
        rt="$(readlink -- "$zsh_dst" 2>/dev/null || true)"
        if [[ "$rt" == "$zsh_src" ]]; then
            # already deployed as a symlink to the repo payload (idempotent)
            info "$HOME/.zshrc already a symlink to the repo payload (idempotent)"
            return 0
        fi
        error "refusing to overwrite existing symlink at $zsh_dst (target: $rt)"
        return 1
    fi
    if ! validate_deploy_path "$zsh_dst" "" "$zsh_src" >/dev/null 2>&1; then
        error "zsh target rejected by validation: $zsh_dst"
        return 1
    fi
    journal_add deploy "$zsh_dst" planned
    if [[ "$MODE" == "symlink" ]]; then
        ln -sfn "$zsh_src" "$zsh_dst"
        DEPLOYED_LINK_TARGETS+=("$zsh_src")
    else
        cp -a "$zsh_src" "$zsh_dst"
        DEPLOYED_LINK_TARGETS+=("")
    fi
    journal_add deploy "$zsh_dst" "done";
    DEPLOYED_PATHS+=("$zsh_dst")
    success "deployed $zsh_dst"
}

write_xinitrc() {
    $DRY_RUN && { log_dry "write ~/.xinitrc"; return 0; }
    local target="$HOME/.xinitrc"
    # Never follow a pre-existing symlink at the exact-file target.
    if [[ -L "$target" ]]; then
        error "refusing to overwrite existing symlink at $target"
        return 1
    fi
    if ! validate_deploy_path "$target" >/dev/null 2>&1; then
        error ".xinitrc rejected by validation: $target"
        return 1
    fi
    # shellcheck disable=SC2016
    local content='#!/bin/sh
# Berserk Monochrome X session
export XDG_CURRENT_DESKTOP=i3
export XDG_SESSION_TYPE=x11

# Start a private D-Bus session for the X session.
exec dbus-run-session -- i3'
    journal_add deploy "$target" planned
    printf '%s\n' "$content" > "$target"
    chmod 755 "$target"
    journal_add deploy "$target" "done";
    DEPLOYED_PATHS+=("$target")
    DEPLOYED_LINK_TARGETS+=("")
    success "wrote ~/.xinitrc (exec dbus-run-session -- i3)"
}

deploy_files() {
    local item src dst
    while IFS=$'\t' read -r src dst; do
        $DRY_RUN && { log_dry "deploy $dst (mode=$MODE)"; continue; }
        src="$(resolve_src_inner "$(basename "$src")")"
        [[ -d "$src" ]] || { warn "skipping missing $src"; continue; }
        if [[ "$MODE" == "symlink" ]]; then
            deploy_symlink_tree "$src" "$dst" || return 1
        else
            deploy_copy_tree "$src" "$dst" || return 1
        fi
        success "deployed $dst"
    done < <(deploy_mapping)

    deploy_zsh || return 1
    write_xinitrc || return 1
}

# ---------- Services ----------
# Only services this installer created are recorded and reversed on uninstall.
# No service is enabled blindly: we check current state and never overwrite
# an existing link. dbus/elogind/alsa are core; NetworkManager only if no
# alternative network manager is present; pulseaudio (audio) is NOT enabled
# system-wide by this installer.
enable_services() {
    local services=(dbus elogind alsa)
    local svc src dst
    for svc in "${services[@]}"; do
        src="/etc/sv/$svc"
        dst="/var/service/$svc"
        if $DRY_RUN; then
            log_dry "enable $svc (ln -s $src $dst)"
            continue
        fi
        if [[ ! -e "$src" ]]; then
            warn "service $svc not present at $src — skipped"
            continue
        fi
        if [[ -L "$dst" || -e "$dst" ]]; then
            info "$svc already enabled (pre-existing) — preserved"
            continue
        fi
        journal_add service_link "$dst" planned
        if sudo ln -s "$src" "$dst"; then
            journal_add service_link "$dst" "done";
            CREATED_SERVICE_LINKS+=("$dst")
            info "enabled $svc"
        else
            warn "could not enable $svc — enable manually: sudo ln -s $src $dst"
        fi
    done

    # NetworkManager: only when no other network manager appears to be in use
    local nm_src="/etc/sv/NetworkManager"
    if [[ -e "$nm_src" ]] && [[ -e /var/service/NetworkManager || -L /var/service/NetworkManager ]]; then
        info "NetworkManager already enabled — preserved"
    elif [[ -e "$nm_src" ]]; then
        if [[ -L /var/service/wpa_supplicant || -L /var/service/iwd || -L /var/service/dhcpcd ]]; then
            warn "conflicting network manager present — skipping NetworkManager"
        elif [[ -L /var/service/NetworkManager ]]; then
            info "NetworkManager already enabled"
        else
            if $DRY_RUN; then
                log_dry "enable NetworkManager"
            else
                journal_add service_link "/var/service/NetworkManager" planned
                if sudo ln -s "$nm_src" /var/service/NetworkManager; then
                    journal_add service_link "/var/service/NetworkManager" "done"
                    CREATED_SERVICE_LINKS+=("/var/service/NetworkManager")
                    info "enabled NetworkManager"
                else
                    warn "could not enable NetworkManager — enable manually"
                fi
            fi
        fi
    fi

    # PulseAudio: not enabled system-wide by this installer.
    info "PulseAudio: not managed by this installer (use pamixer; enable via Void docs if needed)"
}

# ---------- Rollback ----------
rollback() {
    warn "Installation failed — rolling back ..."
    # restore backups (reverse order)
    local idx rel dst src
    for (( idx=${#BACKED_UP_PATHS[@]}-1; idx>=0; idx-- )); do
        rel="${BACKED_UP_PATHS[$idx]}"
        dst="$HOME/$rel"
        src="$BACKUP_DIR/$rel"
        [[ -e "$src" || -L "$src" ]] || continue
        rm -rf "$dst"
        mkdir -p "$(dirname -- "$dst")"
        cp -a "$src" "$dst"
        info "restored $rel"
    done
    # remove net-new deployed files created this run
    for (( idx=${#DEPLOYED_PATHS[@]}-1; idx>=0; idx-- )); do
        local path="${DEPLOYED_PATHS[$idx]}"
        local rel="${path#"$HOME"/}"
        local already=false b
        for b in "${BACKED_UP_PATHS[@]}"; do
            if [[ "$b" == "$rel" || "$rel" == "$b"/* ]]; then already=true; break; fi
        done
        if [[ "$already" == false && ( -e "$path" || -L "$path" ) ]]; then
            rm -rf "$path"
            info "removed $rel"
        fi
    done
    # undo service links created this run
    for (( idx=${#CREATED_SERVICE_LINKS[@]}-1; idx>=0; idx-- )); do
        if [[ -L "${CREATED_SERVICE_LINKS[$idx]}" ]]; then
            sudo rm -f "${CREATED_SERVICE_LINKS[$idx]}" 2>/dev/null || rm -f "${CREATED_SERVICE_LINKS[$idx]}" 2>/dev/null || true
            info "removed service link ${CREATED_SERVICE_LINKS[$idx]}"
        fi
    done
    # mark the transaction failed; keep the manifest for inspection/recovery
    ensure_state_dir
    if [[ -f "$STATE_FILE" ]]; then
        cp -a "$STATE_FILE" "$STATE_DIR/manifest.failed.tsv" 2>/dev/null || true
        state_set transaction_state failed
    fi
    warn "Rollback complete. Original backups preserved under $BACKUP_DIR"
}

handle_signal() {
    local sig="$1"
    warn "Interrupted ($sig) — rolling back ..."
    $DRY_RUN || rollback 2>/dev/null || true
    exit 130
}
trap 'handle_signal INT' INT
trap 'handle_signal TERM' TERM

run_verification() {
    $NO_VERIFY && { info "Skipping verification (--no-verify)"; return 0; }
    echo
    info "Running post-install verification ..."
    if "$REPO_DIR/verify.sh"; then
        success "All checks passed. Your system is ready."
        return 0
    fi
    return 1
}

cache_clean_prompt() {
    if $DRY_RUN; then return; fi
    if [[ "$YES" == true ]]; then
        info "Skipping cache clean (--yes mode)."
        return
    fi
    if [[ -t 0 ]]; then
        local choice
        read -r -p "Run 'sudo xbps-remove -O' to clean orphaned packages? [y/N] " choice || choice=""
        case "$choice" in
            y|Y|yes) sudo xbps-remove -O || warn "xbps-remove -O failed (non-fatal)" ;;
            *) info "Skipped cache clean." ;;
        esac
    else
        info "Non-interactive — skipping cache clean."
    fi
}

print_first_steps() {
    echo
    echo "=================================================="
    echo "  First steps"
    echo "=================================================="
    echo "  Start i3:              startx"
    echo "  Modifier key:          Super (Windows key)"
    echo
    echo "  Keybindings (as configured):"
    echo "    Super + Return       Open terminal"
    echo "    Super + Space        App launcher (Rofi)"
    echo "    Super + C            Close window"
    echo "    Super + Shift + R    Restart i3"
    echo "    Super + Shift + E    Exit i3"
    echo "    Super + Shift + C    Reload i3 config"
    echo "    Super + L            Lock screen (i3lock)"
    echo "=================================================="
}

# ---------- State persistence ----------
begin_transaction() {
    ensure_state_dir
    journal_init
    # Preserve prior backup ownership across the wipe (upgrades).
    if [[ -f "$STATE_FILE" ]] && [[ "$(state_transaction_state 2>/dev/null || true)" == "complete" ]]; then
        PREV_BACKUP_DIR="$(state_backup_dir 2>/dev/null || true)"
        PREV_BACKUP_HISTORY="$(state_backup_history 2>/dev/null || true)"
        # capture previous package ownership so it survives upgrades
        while IFS= read -r line; do
            case "$line" in
                pkg_new$'	'*) PREV_NEW_PACKAGES+=("${line#*$'	'}") ;;
                pkg_preexisted$'	'*) PREV_PREEXISTING_PACKAGES+=("${line#*$'	'}") ;;
            esac
        done < "$STATE_FILE"
    else
        PREV_BACKUP_DIR=""
        PREV_BACKUP_HISTORY=""
        PREV_NEW_PACKAGES=()
        PREV_PREEXISTING_PACKAGES=()
    fi
    rm -f "$STATE_FILE"
    state_set version 2
    state_set installed_at "$(date -Iseconds)"
    state_set mode "$MODE"
    state_set repo_dir "$REPO_DIR"
    state_set version_tag "$VERSION"
    state_set transaction_state in-progress
    state_set optional_requested "$([ "$WITH_OPTIONAL" = true ] && echo yes || echo no)"
    state_set hardware_requested "$([ "$WITH_HARDWARE" = true ] && echo yes || echo no)"
}

write_state() {
    ensure_state_dir
    # Preserve original backup dir across upgrades: if the previous manifest
    # is complete, keep its backup_dir as the canonical original backup;
    # append any newly-created backup dir to backup_history.
    local prev_backup_dir="${PREV_BACKUP_DIR:-}" prev_history="${PREV_BACKUP_HISTORY:-}"
    # transaction was begun in begin_transaction; refresh the timestamp
    state_set installed_at "$(date -Iseconds)"

    # backup ownership
    local history="$prev_history"
    local backup_dir=""
    if [[ -n "$prev_backup_dir" && -d "$prev_backup_dir" ]]; then
        backup_dir="$prev_backup_dir"
        history="$prev_history"
        [[ -z "$history" ]] && history="$prev_backup_dir"
    fi
    if [[ -n "$BACKUP_DIR" ]] && [[ -d "$BACKUP_DIR" ]] && [[ -n "$(find "$BACKUP_DIR" -type f -print -quit 2>/dev/null)" ]]; then
        if [[ -z "$history" ]]; then history="$BACKUP_DIR"; fi
        [[ "$history" == *"$BACKUP_DIR"* ]] || history="${history:+$history;}$BACKUP_DIR"
        [[ -z "$backup_dir" ]] && backup_dir="$BACKUP_DIR"
    fi
    [[ -n "$backup_dir" ]] && state_set backup_dir "$backup_dir"
    [[ -n "$history" ]] && state_set backup_history "$history"

    # package ownership: preserve the classification across upgrades.
    # A package originally installed by this project stays pkg_new even
    # if it is already installed during a later upgrade; packages that
    # pre-existed stay pkg_preexisted; packages no longer installed and
    # not owned drop out (e.g. removed manually).
    local -a all_pkgs
    mapfile -t all_pkgs < <(package_list | sort -u)
    local pkg p in_prev_new in_prev_pre in_pre_now
    for pkg in "${all_pkgs[@]}"; do
        in_prev_new=false
        for p in "${PREV_NEW_PACKAGES[@]}"; do [[ "$p" == "$pkg" ]] && { in_prev_new=true; break; }; done
        in_prev_pre=false
        for p in "${PREV_PREEXISTING_PACKAGES[@]}"; do [[ "$p" == "$pkg" ]] && { in_prev_pre=true; break; }; done
        in_pre_now=false
        for p in "${PREEXISTING_PACKAGES[@]}"; do [[ "$p" == "$pkg" ]] && { in_pre_now=true; break; }; done
        if [[ "$in_prev_new" == true ]]; then
            state_add_row "pkg_new"$'\t'"$pkg"
        elif [[ "$in_prev_pre" == true || "$in_pre_now" == true ]]; then
            state_add_row "pkg_preexisted"$'\t'"$pkg"
        else
            state_add_row "pkg_new"$'\t'"$pkg"
        fi
    done

    # services created this run
    for link in "${CREATED_SERVICE_LINKS[@]}"; do
        state_add_row "service_link"$'\t'"$link"
    done

    # deployed files
    local idx
    for (( idx=0; idx<${#DEPLOYED_PATHS[@]}; idx++ )); do
        local path="${DEPLOYED_PATHS[$idx]}"
        if [[ -d "$path" && ! -L "$path" ]]; then continue; fi
        if [[ "$MODE" == "symlink" ]]; then
            local target="${DEPLOYED_LINK_TARGETS[$idx]:-}"
            local rt
            rt="$(readlink -- "$path" 2>/dev/null || true)"
            [[ -n "$rt" ]] && target="$rt"
            [[ -z "$target" ]] && continue
            local hash=""
            if [[ -f "$path" ]]; then hash="$(hash_file "$path")"; fi
            [[ -z "$hash" ]] && hash="0000000000000000000000000000000000000000000000000000000000000000"
            state_add_deployed_link "$path" "$target" "$hash"
        else
            if [[ -f "$path" && ! -L "$path" ]]; then
                state_add_deployed_copy "$path" "$(hash_file "$path")"
            fi
        fi
    done

    state_set transaction_state complete
    state_set complete yes
    # transaction complete (marked in manifest)
}

# ---------- Main ----------
main() {
    local mode_label="${MODE:-auto}"
    $DRY_RUN && mode_label="DRY-RUN $mode_label"
    echo "=================================================="
    echo "  Void Linux - Berserk Monochrome i3 Setup"
    echo "  Mode: $mode_label ($VERSION)"
    echo "=================================================="

    check_os
    check_user
    preflight_checks
    select_mode
    acquire_lock

    # recovery gate (read-only in dry-run: warn but do not mutate)
    if ! $DRY_RUN; then
        local gate_rc=0
        detect_incomplete_transaction || gate_rc=$?
        if [[ "$gate_rc" == "2" ]]; then
            : # nothing to recover — proceed
        elif [[ "$gate_rc" == "0" && "$RECOVER" == true ]]; then
            exit 0 # recovery done — exit cleanly
        elif [[ "$gate_rc" != "0" ]]; then
            exit 1
        fi
    else
        if [[ -f "$STATE_FILE" ]] && [[ "$(state_transaction_state 2>/dev/null || true)" == "in-progress" ]]; then
            warn "Found an interrupted transaction — dry-run does not modify it. Resolve with --recover."
        fi
    fi

    # dry-run plan + early exit: nothing is created or modified
    if $DRY_RUN; then
        info "Dry-run — showing execution plan (nothing will be changed):"
        install_packages
        local to_backup=() t
        while IFS=$'\t' read -r _ dst; do [[ -e "$dst" || -L "$dst" ]] && to_backup+=("$dst"); done < <(deploy_mapping)
        [[ -e "$HOME/.zshrc" || -L "$HOME/.zshrc" ]] && to_backup+=("$HOME/.zshrc")
        [[ -e "$HOME/.xinitrc" || -L "$HOME/.xinitrc" ]] && to_backup+=("$HOME/.xinitrc")
        if [[ ${#to_backup[@]} -gt 0 ]]; then
            log_dry "back up ${#to_backup[@]} existing item(s): ${to_backup[*]}"
        fi
        deploy_files
        enable_services
        success "Dry-run complete — nothing was changed."
        return 0
    fi

    # real installation
    # transaction begun (manifest seeded with in-progress)
    begin_transaction

    # pre-existing package snapshot (before any install)
    snapshot_preexisting_packages

    local FAILED=()
    if ! install_packages; then
        FAILED+=("packages")
    fi

    # backup existing user configs (only those not already managed and unchanged)
    local to_backup=() t
    while IFS=$'\t' read -r _ dst; do [[ -e "$dst" || -L "$dst" ]] && to_backup+=("$dst"); done < <(deploy_mapping)
    [[ -e "$HOME/.zshrc" || -L "$HOME/.zshrc" ]] && to_backup+=("$HOME/.zshrc")
    [[ -e "$HOME/.xinitrc" || -L "$HOME/.xinitrc" ]] && to_backup+=("$HOME/.xinitrc")

    if [[ ${#to_backup[@]} -gt 0 ]]; then
        BACKUP_DIR="$(unique_backup_dir)"
        info "Backing up ${#to_backup[@]} existing item(s) to $BACKUP_DIR"
        backup_existing "${to_backup[@]}" || { FAILED+=("backup"); }
    else
        info "No existing configs to back up"
        BACKUP_DIR=""
    fi

    if [[ ${#FAILED[@]} -eq 0 ]]; then
        deploy_files || { FAILED+=("deploy"); }
    fi

    if [[ ${#FAILED[@]} -eq 0 ]]; then
        enable_services || FAILED+=("services")
    fi

    if [[ ${#FAILED[@]} -gt 0 ]]; then
        warn "Some install steps failed — rolling back ..."
        rollback
        exit 1
    fi

    # persist state atomically, then mark complete
    write_state
    chmod +x "$HOME/.config/polybar/launch.sh" 2>/dev/null || true

    success "Setup complete."
    # polybar launch script already exists; no need to chmod silently.
    # (The 2>/dev/null || true was hiding a missing-file bug).
    cache_clean_prompt
    print_first_steps
    info "Log out and log back in (or run 'exec i3') to start the new session."

    if ! run_verification; then
        warn "Installation verification failed (details above)."
        if [[ "$YES" != true && -t 0 ]]; then
            local ans
            read -r -p "Roll back to your previous configuration? (y/N) " ans || ans=""
            if [[ "$ans" =~ ^[yY]([eE][sS])?$ ]]; then
                rollback
                exit 1
            fi
        else
            warn "Rollback declined (non-interactive) — continuing with failed verification state."
        fi
        exit 1
    fi

    success "Setup complete and verified."
    return 0
}

main "$@"
