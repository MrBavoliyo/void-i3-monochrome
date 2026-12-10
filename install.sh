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

VERSION="v2.2.0"
MODE=""
YES=false
WITH_OPTIONAL=false
WITH_HARDWARE=false
NO_VERIFY=false
ALLOW_NON_VOID=false
DEPLOYED_PATHS=()
BACKED_UP_PATHS=()
BACKUP_DIR=""

# ---------- Logging (timestamped) ----------
timestamped_log() {
    printf '[%s] %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*"
}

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
  --no-verify         Skip the post-install verification step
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
        --no-verify)  NO_VERIFY=true ;;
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

preflight_checks() {
    info "Pre-flight checks ..."
    if command -v ping >/dev/null 2>&1; then
        if ! ping -c 1 -W 2 1.1.1.1 >/dev/null 2>&1; then
            warn "No network reachability to 1.1.1.1 — package installs may fail"
        else
            success "Network reachable (1.1.1.1)"
        fi
    fi
    local free_kb free_gb
    free_kb="$(df -k "$HOME" | awk 'NR==2 {print $4}')"
    free_gb=$((free_kb / 1024 / 1024))
    if [[ "$free_gb" -lt 2 ]]; then
        die "Only ${free_gb}GB free on $HOME — need at least 2GB"
    fi
    success "Disk space OK (${free_gb}GB free)"
}

acquire_lock() {
    $DRY_RUN && return 0  # genuinely read-only: no lock file, no state
    ensure_state_dir
    exec 9>"$LOCK_FILE"
    if ! flock -n 9; then
        die "Another installer instance is already running (lock: $LOCK_FILE)."
    fi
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
    printf '%s\n' "${list[@]}"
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
        success "All packages installed"
        return 0
    fi
    warn "Bulk install failed — falling back to per-package install"
    for pkg in "${packages[@]}"; do
        if sudo xbps-install -S -y "$pkg"; then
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

backup_existing() {
    local target label
    for target in "$@"; do
        [[ -e "$target" || -L "$target" ]] || continue
        label="${target#"$HOME"/}"
        if $DRY_RUN; then
            log_dry "backup $label"
            continue
        fi
        mkdir -p "$BACKUP_DIR/$(dirname "$label")"
        cp -a "$target" "$BACKUP_DIR/$label"
        BACKED_UP_PATHS+=("$label")
        success "Backed up $label -> $BACKUP_DIR/$label"
    done
}

# ---------- Deploy ----------
deploy_mapping() {
    # prints "src_dir<TAB>dst_dir" pairs for the payload
    printf '%s\t%s\n' "$REPO_DIR/i3"      "$HOME/.config/i3"
    printf '%s\t%s\n' "$REPO_DIR/polybar"  "$HOME/.config/polybar"
    printf '%s\t%s\n' "$REPO_DIR/alacritty" "$HOME/.config/alacritty"
    printf '%s\t%s\n' "$REPO_DIR/rofi"     "$HOME/.config/rofi"
    printf '%s\t%s\n' "$REPO_DIR/wallpapers" "$HOME/wallpapers"
}

copy_tree() {
    local src="$1" dst="$2" f
    mkdir -p "$dst"
    while IFS= read -r -d '' f; do
        local rel="${f#"$src"/}"
        local relpath
        relpath="$(dirname "$rel")"
        mkdir -p "$dst/$relpath"
        cp -a "$f" "$dst/$rel"
        DEPLOYED_PATHS+=("$dst/$rel")
    done < <(find "$src" -type f -print0)
}

symlink_tree() {
    local src="$1" dst="$2" f
    mkdir -p "$dst"
    while IFS= read -r -d '' f; do
        local rel="${f#"$src"/}"
        local relpath
        relpath="$(dirname "$rel")"
        mkdir -p "$dst/$relpath"
        ln -sfn "$f" "$dst/$rel"
        DEPLOYED_PATHS+=("$dst/$rel")
    done < <(find "$src" -type f -print0)
}

resolve_src_inner() {
    # each payload dir may wrap payloads in .config/<item>/
    local item="$1"
    if [[ -d "$REPO_DIR/$item/.config/$item" ]]; then
        printf '%s\n' "$REPO_DIR/$item/.config/$item"
    elif [[ -d "$REPO_DIR/$item/.config" ]]; then
        # e.g. zsh/.zshrc is not under .config — handle specially below
        printf '%s\n' "$REPO_DIR/$item"
    else
        printf '%s\n' "$REPO_DIR/$item"
    fi
}

deploy_files() {
    local item src dst
    while IFS=$'\t' read -r src dst; do
        $DRY_RUN && { log_dry "deploy $src -> $dst (mode=$MODE)"; continue; }
        src="$(resolve_src_inner "$(basename "$src")")"
        [[ -d "$src" ]] || { warn "skipping missing $src"; continue; }
        mkdir -p "$dst"
        if [[ "$MODE" == "symlink" ]]; then
            symlink_tree "$src" "$dst"
        else
            copy_tree "$src" "$dst"
        fi
        success "deployed $dst"
    done < <(deploy_mapping)

    # zsh payload — flat file: repo zsh/.zshrc -> ~/.zshrc
    local zsh_src="$REPO_DIR/zsh/.zshrc"
    local zsh_dst="$HOME/.zshrc"
    if [[ -f "$zsh_src" ]]; then
        if $DRY_RUN; then
            log_dry "place $zsh_src -> $zsh_dst (mode=$MODE)"
        else
            if [[ "$MODE" == "symlink" ]]; then
                ln -sfn "$zsh_src" "$zsh_dst"
            else
                cp -a "$zsh_src" "$zsh_dst"
            fi
            chmod +x "$zsh_dst" 2>/dev/null || true
            DEPLOYED_PATHS+=("$zsh_dst")
            success "deployed $zsh_dst"
        fi
    fi
}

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
    if $DRY_RUN; then log_dry "write $target"; return; fi
    if [[ -e "$target" || -L "$target" ]]; then
        # backup happens in backup_existing; nothing here
        :
    fi
    printf '%s\n' "$content" > "$target"
    chmod +x "$target"
    DEPLOYED_PATHS+=("$target")
    success "wrote ~/.xinitrc (exec i3)"
}

# ---------- Services ----------
enable_services() {
    local services=(dbus elogind NetworkManager alsa pulseaudio)
    for svc in "${services[@]}"; do
        local src="/etc/sv/$svc"
        local dst="/var/service/$svc"
        if $DRY_RUN; then
            log_dry "enable $svc (ln -s $src $dst)"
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
        if sudo ln -s "$src" "$dst"; then
            info "enabled $svc"
        else
            warn "could not enable $svc — enable manually: sudo ln -s $src $dst"
        fi
    done
}

# ---------- Rollback ----------
rollback() {
    warn "Installation failed — rolling back ..."
    # restore backups (reverse order)
    for label in "${BACKED_UP_PATHS[@]}"; do
        local rel="$label"
        local dst="$HOME/$rel"
        local src="$BACKUP_DIR/$rel"
        [[ -e "$src" || -L "$src" ]] || continue
        rm -rf "$dst"
        mkdir -p "$(dirname "$dst")"
        cp -a "$src" "$dst"
        info "restored $rel"
    done
    # remove files we deployed that weren't backed up (net-new)
    for path in "${DEPLOYED_PATHS[@]}"; do
        local rel="${path#"$HOME"/}"
        local already=false
        for b in "${BACKED_UP_PATHS[@]}"; do
            if [[ "$b" == "$rel" || "$rel" == "$b"/* ]]; then already=true; break; fi
        done
        if [[ "$already" == false && ( -e "$path" || -L "$path" ) ]]; then
            rm -rf "$path"
            info "removed $rel"
        fi
    done
    rm -f "$STATE_FILE"
    warn "Rollback complete. Log: $LOG_FILE"
}

# ---------- Verification ----------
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

    # ---- install + deploy (transactional) ----
    local FAILED=()
    if ! install_packages; then
        FAILED+=("packages")
    fi

    # capture backups for all paths about to be written
    local to_backup=()
    while IFS=$'\t' read -r _ dst; do
        [[ -e "$dst" || -L "$dst" ]] && to_backup+=("$dst")
    done < <(deploy_mapping)
    [[ -e "$HOME/.zshrc" || -L "$HOME/.zshrc" ]] && to_backup+=("$HOME/.zshrc")
    [[ -e "$HOME/.xinitrc" || -L "$HOME/.xinitrc" ]] && to_backup+=("$HOME/.xinitrc")

    if [[ ${#to_backup[@]} -gt 0 ]]; then
        if $DRY_RUN; then
            BACKUP_DIR="<dry-run-backup-dir>"
        else
            BACKUP_DIR="$(unique_backup_dir)"
            info "Backing up ${#to_backup[@]} existing item(s) to $BACKUP_DIR"
            backup_existing "${to_backup[@]}"
        fi
    else
        info "No existing configs to back up"
        BACKUP_DIR=""
    fi

    deploy_files
    write_xinitrc
    enable_services

    if [[ ${#FAILED[@]} -gt 0 ]]; then
        warn "Some install steps failed — rolling back ..."
        $DRY_RUN || rollback
        exit 1
    fi

    echo
    if $DRY_RUN; then
        success "Dry-run complete — nothing was changed."
        return 0
    fi

    # post-deploy: hash deployed files into state
    ensure_state_dir
    state_reset
    state_set version 1
    state_set installed_at "$(date -Iseconds)"
    state_set mode "$MODE"
    state_set repo_dir "$REPO_DIR"
    state_set backup_dir "$BACKUP_DIR"
    state_set version_tag "$VERSION"
    for path in "${DEPLOYED_PATHS[@]}"; do
        [[ -f "$path" ]] && state_add_deployed "$path" "$(hash_file "$path")"
    done

    state_mark_complete
    # chmod executable scripts we deployed
    chmod +x "$HOME/.config/polybar/launch.sh" 2>/dev/null || true

    success "Setup complete."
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

main "$@"
