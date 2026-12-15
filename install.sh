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

VERSION="v2.4.0"
MODE=""
YES=false
WITH_OPTIONAL=false
WITH_HARDWARE=false
WITH_AUDIO=false
GPU_DRIVER_OVERRIDE=""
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

# Hardware detection results (populated by detect_hardware)
DETECTED_BATTERY=false        # true when a BAT* power supply exists
DETECTED_BATTERY_DEV=""       # first battery device name (e.g. BAT0)
DETECTED_VIRT=""              # virtualization type (systemd-detect-virt/DMI); "" = bare metal
DETECTED_GPU_KIND=""          # intel|amd|nvidia|vmware|virtio|hyperv|unknown|"" (undetected)
HARDWARE_PACKAGES=()          # resolved hardware package list (filled by resolve_hardware_packages)
PREV_PREEXISTING_PACKAGES=() # packages owned as pre-existing in the previous complete install
# Previous manifest's deployed-file fingerprints, captured by
# begin_transaction BEFORE it wipes STATE_FILE, so backup_existing can
# skip re-backing-up files that are already project-managed and unchanged.
declare -A PREV_DEPLOYED_HASHES  # path -> sha256 recorded at last write_state
declare -A PREV_DEPLOYED_MODES   # path -> mode recorded at last write_state ("" = legacy row)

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
  --with-hardware     Also install hardware-specific packages (GPU driver
                      auto-detected via lspci; see --gpu-driver)
  --with-audio        Also install the audio stack (pipewire, wireplumber)
  --gpu-driver=KIND   Force the GPU driver family instead of detection:
                      intel | amd | nvidia | vmware | virtio | hyperv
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
        --gpu-driver=*) GPU_DRIVER_OVERRIDE="${arg#*=}" ;;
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

if [[ -n "$GPU_DRIVER_OVERRIDE" ]]; then
    case "$GPU_DRIVER_OVERRIDE" in
        intel|amd|nvidia|vmware|virtio|hyperv) : ;;
        *) die "Invalid --gpu-driver: $GPU_DRIVER_OVERRIDE (expected intel|amd|nvidia|vmware|virtio|hyperv)" ;;
    esac
fi

do_log

# ---------- Preflight ----------
check_os() {
    local id=""
    # shellcheck source=/dev/null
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

# ---------- Hardware detection (P3.1) ----------
# All detection is best-effort: a missing tool or sysfs node leaves the
# result empty instead of failing the install. HOST_SYSFS overrides the
# sysfs root (used by the test suite); it defaults to /sys.

# Sets DETECTED_BATTERY/DETECTED_BATTERY_DEV from the first BAT* device
# under /sys/class/power_supply. Returns 0 when a battery exists.
detect_battery() {
    DETECTED_BATTERY=false
    DETECTED_BATTERY_DEV=""
    local dev
    for dev in "${HOST_SYSFS:-/sys}"/class/power_supply/BAT*; do
        [[ -d "$dev" ]] || continue
        DETECTED_BATTERY=true
        DETECTED_BATTERY_DEV="${dev##*/}"
        return 0
    done
    return 1
}

# Virtualization: systemd-detect-virt when available, DMI product_name as
# fallback. Sets DETECTED_VIRT to a label, or leaves it "" for bare metal.
detect_virtualization() {
    DETECTED_VIRT=""
    if command -v systemd-detect-virt >/dev/null 2>&1; then
        local out rc=0
        out="$(systemd-detect-virt 2>/dev/null)" || rc=$?
        if [[ "$rc" -eq 0 && -n "$out" && "$out" != "none" ]]; then
            DETECTED_VIRT="$out"
            return 0
        fi
    fi
    local dmi="${HOST_SYSFS:-/sys}/class/dmi/id/product_name"
    if [[ -r "$dmi" ]]; then
        local name
        name="$(head -n1 -- "$dmi" 2>/dev/null | tr -d '\n' || true)"
        if [[ "$name" =~ Virtual|VMware|KVM|QEMU|Bochs|Xen|HVM ]]; then
            DETECTED_VIRT="$name"
            return 0
        fi
    fi
    return 1
}

# GPU vendor via lspci display-controller entries. Sets DETECTED_GPU_KIND
# to intel|amd|nvidia|vmware|virtio|hyperv|unknown, or "" when lspci is
# absent or finds no display controller. On multi-GPU hosts the discrete
# vendor wins (check order: nvidia, amd, intel).
detect_gpu() {
    DETECTED_GPU_KIND=""
    command -v lspci >/dev/null 2>&1 || return 1
    local out
    out="$(lspci -nn 2>/dev/null)" || return 1
    [[ -n "$out" ]] || return 1
    local lower
    lower="$(printf '%s\n' "$out" \
        | grep -iE '(VGA compatible controller|3D controller|Display controller|SVGA)' \
        | tr '[:upper:]' '[:lower:]')" || true
    [[ -n "$lower" ]] || return 1
    case "$lower" in
        *nvidia*)                            DETECTED_GPU_KIND="nvidia" ;;
        *amd/ati*|*"advanced micro devices"*|*radeon*)
                                             DETECTED_GPU_KIND="amd" ;;
        *intel*)                             DETECTED_GPU_KIND="intel" ;;
        *vmware*)                            DETECTED_GPU_KIND="vmware" ;;
        *virtio*|*"red hat"*|*qemu*)         DETECTED_GPU_KIND="virtio" ;;
        *microsoft*|*hyperv*)                DETECTED_GPU_KIND="hyperv" ;;
        *)                                   DETECTED_GPU_KIND="unknown" ;;
    esac
    return 0
}

# Resolve the hardware package list from detection results (or the
# --gpu-driver override). Unknown/virtio/hyperv GPUs need no extra package:
# kernel modesetting plus mesa-dri covers them.
resolve_hardware_packages() {
    HARDWARE_PACKAGES=()
    case "$DETECTED_GPU_KIND" in
        intel)  HARDWARE_PACKAGES+=(xf86-video-intel) ;;
        amd)    HARDWARE_PACKAGES+=(xf86-video-amdgpu xf86-video-ati) ;;
        nvidia) HARDWARE_PACKAGES+=(nvidia) ;;
        vmware) HARDWARE_PACKAGES+=(xf86-video-vmware) ;;
        *)      : ;;
    esac
}

# Run all detection and report what was found. Best-effort throughout.
detect_hardware() {
    detect_battery || true
    detect_virtualization || true
    detect_gpu || true
    info "Hardware detection -> battery: $( [[ "$DETECTED_BATTERY" == true ]] && echo "$DETECTED_BATTERY_DEV" || echo none ) | virtualization: ${DETECTED_VIRT:-none} | gpu: ${DETECTED_GPU_KIND:-undetected}"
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

    # The journal is the authoritative source for crash recovery.
    # Without it we cannot determine what was changed, so we fail closed.
    if [[ ! -f "$JOURNAL_FILE" ]]; then
        error "No transaction journal found at $JOURNAL_FILE"
        error "Refusing destructive recovery without a journal."
        return 1
    fi

    if ! journal_validate; then
        error "Transaction journal is invalid — refusing recovery."
        journal_validate 2>&1 | sed 's/^/    /' >&2 || true
        error "Preserve the journal and backups for manual inspection."
        return 1
    fi

    # Validate the manifest if present (informational; journal takes priority).
    if [[ -f "$STATE_FILE" ]] && ! validate_manifest >/dev/null 2>&1; then
        warn "State manifest is invalid — recovery will proceed using journal only."
    fi

    local restored=0 removed=0 skipped=0
    local op target status existed otype otarget bp
    local line

    # First pass: recover "done" deployments (operations that completed).
    # journal_split_row keeps empty fields exact; an IFS=read would
    # collapse them and shift backup_path into the wrong slot.
    while IFS= read -r line || [[ -n "$line" ]]; do
        [[ -n "$line" ]] || continue
        journal_split_row "$line"
        op="${JOURNAL_FIELDS[0]}"; target="${JOURNAL_FIELDS[1]}"; status="${JOURNAL_FIELDS[2]}"
        existed="${JOURNAL_FIELDS[3]}"; otype="${JOURNAL_FIELDS[4]}"; otarget="${JOURNAL_FIELDS[5]}"; bp="${JOURNAL_FIELDS[6]}"
        [[ -z "$op" || -z "$target" || -z "$status" ]] && continue
        [[ "$op" == "journal" ]] && continue
        [[ "$op" != "deploy" ]] && continue

        case "$status" in
            done)
                if [[ "$existed" == "yes" && -n "$bp" && ( -e "$bp" || -L "$bp" ) ]]; then
                    # The target existed before the transaction and we have a backup.
                    if restore_backup_entry "$bp" "$target"; then
                        restored=$((restored+1))
                        info "restored original: $target"
                    else
                        skipped=$((skipped+1))
                        warn "could not restore original: $target"
                    fi
                elif [[ "$existed" == "no" && ( -e "$target" || -L "$target" ) ]]; then
                    # The installer created this path; it did not exist before.
                    if ! $DRY_RUN; then
                        rm -rf "$target"
                    fi
                    removed=$((removed+1))
                    info "removed installer-created: $target"
                elif [[ "$existed" == "unknown" ]]; then
                    skipped=$((skipped+1))
                    warn "original state of $target unknown — leaving in place"
                fi
                ;;
            planned)
                # The operation may or may not have executed. Inspect the disk.
                if [[ -e "$target" || -L "$target" ]]; then
                    if [[ "$existed" == "yes" && -n "$bp" && ( -e "$bp" || -L "$bp" ) ]]; then
                        if restore_backup_entry "$bp" "$target"; then
                            restored=$((restored+1))
                            info "restored original (planned): $target"
                        else
                            skipped=$((skipped+1))
                            warn "could not restore (planned): $target"
                        fi
                    elif [[ "$existed" == "no" ]]; then
                        # Likely created by a partially-executed deployment.
                        if ! $DRY_RUN; then
                            rm -rf "$target"
                        fi
                        removed=$((removed+1))
                        info "removed partially deployed: $target"
                    else
                        skipped=$((skipped+1))
                        warn "uncertain state of $target — leaving in place"
                    fi
                fi
                # If the path is absent, nothing to recover.
                ;;
        esac
    done < "$JOURNAL_FILE"

    # Second pass: recover service links.
    while IFS= read -r line || [[ -n "$line" ]]; do
        [[ -n "$line" ]] || continue
        journal_split_row "$line"
        op="${JOURNAL_FIELDS[0]}"; target="${JOURNAL_FIELDS[1]}"; status="${JOURNAL_FIELDS[2]}"
        existed="${JOURNAL_FIELDS[3]}"; otype="${JOURNAL_FIELDS[4]}"; otarget="${JOURNAL_FIELDS[5]}"; bp="${JOURNAL_FIELDS[6]}"
        [[ -z "$op" || -z "$target" || -z "$status" ]] && continue
        [[ "$op" == "journal" ]] && continue
        [[ "$op" != "service_link" ]] && continue

        local expected="/etc/sv/${target##*/}"
        local rt
        rt="$(readlink -- "$target" 2>/dev/null || true)"

        case "$status" in
            done)
                if [[ "$existed" == "no" && -L "$target" && "$rt" == "$expected" ]]; then
                    if ! $DRY_RUN; then
                        if ! sudo rm -f "$target" 2>/dev/null; then
                            error "cannot remove service link $target — privilege required"
                            skipped=$((skipped+1))
                            continue
                        fi
                    fi
                    removed=$((removed+1))
                    info "removed service link: $target"
                fi
                ;;
            planned)
                if [[ -L "$target" && "$rt" == "$expected" && "$existed" == "no" ]]; then
                    if ! $DRY_RUN; then
                        if ! sudo rm -f "$target" 2>/dev/null; then
                            error "cannot remove service link $target — privilege required"
                            skipped=$((skipped+1))
                            continue
                        fi
                    fi
                    removed=$((removed+1))
                    info "removed service link (planned): $target"
                fi
                ;;
        esac
    done < "$JOURNAL_FILE"

    # Third pass: restore backups (done backup rows).
    while IFS= read -r line || [[ -n "$line" ]]; do
        [[ -n "$line" ]] || continue
        journal_split_row "$line"
        op="${JOURNAL_FIELDS[0]}"; target="${JOURNAL_FIELDS[1]}"; status="${JOURNAL_FIELDS[2]}"
        existed="${JOURNAL_FIELDS[3]}"; otype="${JOURNAL_FIELDS[4]}"; otarget="${JOURNAL_FIELDS[5]}"; bp="${JOURNAL_FIELDS[6]}"
        [[ -z "$op" || -z "$target" ]] && continue
        [[ "$op" == "journal" ]] && continue
        [[ "$op" != "backup" ]] && continue
        [[ "$status" != "done" ]] && continue
        # -L as well as -e: the backup of a dangling symlink is itself
        # dangling, and must still be restored.
        [[ -z "$bp" || ( ! -e "$bp" && ! -L "$bp" ) ]] && continue

        if restore_backup_entry "$bp" "$target"; then
            restored=$((restored+1))
            info "restored backup: $target"
        else
            skipped=$((skipped+1))
            warn "could not restore backup: $target"
        fi
    done < "$JOURNAL_FILE"

    # Do not delete the journal or manifest until recovery is verified.
    # They remain as evidence for manual inspection if needed.
    success "Recovery complete — restored $restored, removed $removed, skipped $skipped."
    if [[ -n "$BACKUP_DIR" ]]; then
        warn "Transaction evidence preserved: journal=$JOURNAL_FILE manifest=$STATE_FILE backup=$BACKUP_DIR"
    else
        warn "Transaction evidence preserved: journal=$JOURNAL_FILE manifest=$STATE_FILE"
    fi
    return 0
}

# ---------- Package resolution ----------
package_list() {
    local -a list=()
    while IFS= read -r pkg; do [[ -n "$pkg" ]] && list+=("$pkg"); done <<< "$(packages_for required)"
    if $WITH_OPTIONAL; then
        while IFS= read -r pkg; do [[ -n "$pkg" ]] && list+=("$pkg"); done <<< "$(packages_for optional)"
    fi
    if $WITH_HARDWARE || [[ -n "$GPU_DRIVER_OVERRIDE" ]]; then
        local pkg
        for pkg in "${HARDWARE_PACKAGES[@]}"; do
            [[ -n "$pkg" ]] && list+=("$pkg")
        done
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

# Print a deterministic, content-verified signature of a directory tree:
# entry types, symlink targets, permission modes, and — for regular files —
# a sha256 of their contents. Two trees with equal signatures are identical
# down to their bytes. (The old type/target-only signature accepted a
# structurally complete but content-corrupted backup copy — F6.)
tree_signature() {
    local dir="$1"
    (
        cd -- "$dir" 2>/dev/null || exit 1
        find . -mindepth 1 -printf '%P\t%y\t%l\t%m\n' | sort
        find . -mindepth 1 -type f -exec sha256sum -- {} + | sort
    )
}

# Verify that a backup copy preserves the source: type, symlink target,
# directory structure, and (for regular files) the sha256 content.
backup_copy_verified() {
    local src="$1" dst="$2"
    if [[ -L "$src" ]]; then
        [[ -L "$dst" ]] || return 1
        [[ "$(readlink -- "$src" 2>/dev/null || true)" == "$(readlink -- "$dst" 2>/dev/null || true)" ]]
        return $?
    fi
    if [[ -d "$src" ]]; then
        [[ -d "$dst" ]] || return 1
        [[ "$(tree_signature "$src")" == "$(tree_signature "$dst")" ]]
        return $?
    fi
    if [[ -f "$src" ]]; then
        [[ -f "$dst" && ! -L "$dst" ]] || return 1
        local h1 h2
        h1="$(hash_file "$src")"
        h2="$(hash_file "$dst")"
        [[ -n "$h1" && -n "$h2" && "$h1" == "$h2" ]]
        return $?
    fi
    return 1
}

# Back up only genuinely user-owned pre-existing targets.
# Skips files whose recorded hash matches current content (already project-managed).
backup_existing() {
    local -a targets=()
    local t
    for t in "$@"; do
        [[ -n "$t" ]] || continue
        [[ -e "$t" || -L "$t" ]] || continue
        # skip if this target is already recorded as project-managed and
        # unchanged. The previous manifest's rows were captured by
        # begin_transaction BEFORE it wiped STATE_FILE, so the comparison
        # survives re-runs. Directory targets are never skipped (the
        # manifest records only files), so they are always re-copied.
        local recorded_hash="${PREV_DEPLOYED_HASHES[$t]:-}"
        if [[ -n "$recorded_hash" ]] && [[ -f "$t" && ! -L "$t" ]]; then
            local cur cur_mode
            cur="$(hash_file "$t")"
            if [[ "$cur" == "$recorded_hash" ]]; then
                # Empty recorded mode = legacy 3-field row: content-only
                # comparison. Otherwise a mode change counts as user drift.
                cur_mode="$(file_mode "$t")"
                if [[ -z "${PREV_DEPLOYED_MODES[$t]:-}" || "$cur_mode" == "${PREV_DEPLOYED_MODES[$t]}" ]]; then
                    info "skip backup (already project-managed and unchanged): ${t#"$HOME"/}"
                    continue
                fi
            fi
        fi
        targets+=("$t")
    done

    if [[ ${#targets[@]} -eq 0 ]]; then
        info "Nothing to back up (existing targets are project-managed and unchanged)"
        # main pre-created BACKUP_DIR; remove it when nothing was backed up
        # so re-runs do not accumulate empty backup directories.
        if [[ -n "$BACKUP_DIR" && -d "$BACKUP_DIR" ]]; then
            rmdir -- "$BACKUP_DIR" 2>/dev/null && BACKUP_DIR="" || true
        fi
        return 0
    fi
    info "Backing up ${#targets[@]} existing item(s) to $BACKUP_DIR"
    if $DRY_RUN; then
        for t in "${targets[@]}"; do log_dry "backup ${t#"$HOME"/}"; done
        return 0
    fi
    if ! mkdir -p "$BACKUP_DIR"; then
        error "failed to create backup dir: $BACKUP_DIR"
        return 1
    fi
    local t rel
    for t in "${targets[@]}"; do
        rel="${t#"$HOME"/}"
        if ! mkdir -p "$BACKUP_DIR/$(dirname -- "$rel")"; then
            error "failed to create backup parent directory for $t"
            return 1
        fi
        # capture original state of the source before backing it up
        local existed otype otarget
        read -r existed otype otarget < <(journal_capture_original_state "$t")
        journal_add backup "$t" planned "$existed" "$otype" "$otarget" "$BACKUP_DIR/$rel"
        if ! cp -a "$t" "$BACKUP_DIR/$rel"; then
            error "backup copy failed: $t -> $BACKUP_DIR/$rel"
            return 1
        fi
        if ! backup_copy_verified "$t" "$BACKUP_DIR/$rel"; then
            error "backup verification failed for $t (copy incomplete or altered)"
            return 1
        fi
        journal_mark_done backup "$t"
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

# Existing backup targets: every deploy_mapping destination that exists
# (or is a symlink), plus the two top-level dotfiles. Emits one
# destination per line; callers read it into their own arrays.
existing_backup_targets() {
    local dst
    while IFS=$'\t' read -r _ dst; do
        [[ -n "$dst" ]] || continue
        if [[ -e "$dst" || -L "$dst" ]]; then printf '%s\n' "$dst"; fi
    done < <(deploy_mapping)
    for dst in "$HOME/.zshrc" "$HOME/.xinitrc"; do
        if [[ -e "$dst" || -L "$dst" ]]; then printf '%s\n' "$dst"; fi
    done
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
        # allow-external-symlink: a mode switch from symlink mode leaves a
        # project symlink here; copy mode replaces it with a real copy
        # (the rm -f below), so the link must not fail validation. Parent
        # components are still walked by the validator.
        if ! validate_deploy_path "$out" allow-external-symlink >/dev/null 2>&1; then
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
        if ! mkdir -p "$out_dir"; then
            error "failed to create output directory: $out_dir"
            return 1
        fi
        # capture original state of the destination before overwriting
        local dexisted dtype dtarget
        read -r dexisted dtype dtarget < <(journal_capture_original_state "$out")
        journal_add deploy "$out" planned "$dexisted" "$dtype" "$dtarget" ""
        # Mode switch symlink->copy: replace an existing symlink with a
        # real copy. cp -a would otherwise write through the link back
        # into the repo, leaving the symlink in place. The journal
        # already recorded the original link, so rollback restores it.
        [[ -L "$out" ]] && rm -f -- "$out"
        if ! cp -a "$f" "$out"; then
            error "deploy copy failed: $f -> $out"
            return 1
        fi
        journal_mark_done deploy "$out"
        DEPLOYED_PATHS+=("$out")
        DEPLOYED_LINK_TARGETS+=("")
    done < <(find "$src" \( -type f -o -type l \) -print0 | sort -z)
    # empty directories under the source
    while IFS= read -r -d '' d; do
        local rel="${d#"$src"/}"
        local out="$dst/$rel"
        if [[ -d "$out" ]]; then
            continue
        fi
        if ! validate_deploy_path "$out" >/dev/null 2>&1; then
            error "empty dir rejected: $out"
            return 1
        fi
        if ! mkdir -p "$out"; then
            error "failed to create directory: $out"
            return 1
        fi
        # capture original state (should be absent for new dirs)
        local dexisted dtype dtarget
        read -r dexisted dtype dtarget < <(journal_capture_original_state "$out")
        journal_add deploy "$out" planned "$dexisted" "$dtype" "$dtarget" ""
        journal_mark_done deploy "$out"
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
        if ! mkdir -p "$out_dir"; then
            error "failed to create output directory: $out_dir"
            return 1
        fi
        # capture original state of the destination before symlinking
        local dexisted dtype dtarget
        read -r dexisted dtype dtarget < <(journal_capture_original_state "$out")
        journal_add deploy "$out" planned "$dexisted" "$dtype" "$dtarget" ""
        if ! ln -sfn "$f" "$out"; then
            error "deploy symlink failed: $f -> $out"
            return 1
        fi
        journal_mark_done deploy "$out"
        DEPLOYED_PATHS+=("$out")
        DEPLOYED_LINK_TARGETS+=("$f")
    done < <(find "$src" \( -type f -o -type l \) -print0 | sort -z)
    while IFS= read -r -d '' d; do
        local rel="${d#"$src"/}"
        local out="$dst/$rel"
        if [[ -d "$out" ]]; then
            continue
        fi
        if ! validate_deploy_path "$out" >/dev/null 2>&1; then
            error "empty dir rejected: $out"
            return 1
        fi
        if ! mkdir -p "$out"; then
            error "failed to create directory: $out"
            return 1
        fi
        local dexisted dtype dtarget
        read -r dexisted dtype dtarget < <(journal_capture_original_state "$out")
        journal_add deploy "$out" planned "$dexisted" "$dtype" "$dtarget" ""
        journal_mark_done deploy "$out"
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
        local rt existed otype otarget
        rt="$(readlink -- "$zsh_dst" 2>/dev/null || true)"
        if [[ "$rt" == "$zsh_src" ]]; then
            read -r existed otype otarget < <(journal_capture_original_state "$zsh_dst")
            if [[ "$MODE" == "symlink" ]]; then
                # already deployed as a symlink to the repo payload (idempotent)
                # Still register it as project-managed so ownership survives.
                info "$HOME/.zshrc already a symlink to the repo payload (idempotent)"
                journal_add deploy "$zsh_dst" "done" "$existed" "$otype" "$otarget" ""
                DEPLOYED_PATHS+=("$zsh_dst")
                DEPLOYED_LINK_TARGETS+=("$zsh_src")
                return 0
            fi
            # Mode switch symlink->copy: replace the project symlink with a
            # real copy. The journal already recorded the original link, so
            # rollback can restore it.
            rm -f -- "$zsh_dst"
            if ! cp -a "$zsh_src" "$zsh_dst"; then
                error "failed to copy $zsh_src -> $zsh_dst (mode switch)"
                return 1
            fi
            journal_add deploy "$zsh_dst" planned "$existed" "$otype" "$otarget" ""
            journal_mark_done deploy "$zsh_dst"
            DEPLOYED_PATHS+=("$zsh_dst")
            DEPLOYED_LINK_TARGETS+=("")
            success "deployed $zsh_dst (copy)"
            return 0
        fi
        error "refusing to overwrite existing symlink at $zsh_dst (target: $rt)"
        return 1
    fi
    if ! validate_deploy_path "$zsh_dst" "" "$zsh_src" >/dev/null 2>&1; then
        error "zsh target rejected by validation: $zsh_dst"
        return 1
    fi
    # capture original state before deploying
    local existed otype otarget
    read -r existed otype otarget < <(journal_capture_original_state "$zsh_dst")
    journal_add deploy "$zsh_dst" planned "$existed" "$otype" "$otarget" ""
    if [[ "$MODE" == "symlink" ]]; then
        if ! ln -sfn "$zsh_src" "$zsh_dst"; then
            error "failed to symlink $zsh_dst -> $zsh_src"
            return 1
        fi
        DEPLOYED_LINK_TARGETS+=("$zsh_src")
    else
        if ! cp -a "$zsh_src" "$zsh_dst"; then
            error "failed to copy $zsh_src -> $zsh_dst"
            return 1
        fi
        DEPLOYED_LINK_TARGETS+=("")
    fi
    journal_mark_done deploy "$zsh_dst"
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
    # capture original state before writing
    local existed otype otarget
    read -r existed otype otarget < <(journal_capture_original_state "$target")
    journal_add deploy "$target" planned "$existed" "$otype" "$otarget" ""
    if ! printf '%s\n' "$content" > "$target"; then
        error "failed to write $target"
        return 1
    fi
    if ! chmod 755 "$target"; then
        error "failed to chmod $target"
        return 1
    fi
    journal_mark_done deploy "$target"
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
        # capture original state of the service link destination
        local existed otype otarget
        read -r existed otype otarget < <(journal_capture_original_state "$dst")
        journal_add service_link "$dst" planned "$existed" "$otype" "$otarget" ""
        if sudo ln -s "$src" "$dst"; then
            journal_mark_done service_link "$dst"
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
                local existed otype otarget
                read -r existed otype otarget < <(journal_capture_original_state "/var/service/NetworkManager")
                journal_add service_link "/var/service/NetworkManager" planned "$existed" "$otype" "$otarget" ""
                if sudo ln -s "$nm_src" /var/service/NetworkManager; then
                    journal_mark_done service_link "/var/service/NetworkManager"
                    CREATED_SERVICE_LINKS+=("/var/service/NetworkManager")
                    info "enabled NetworkManager"
                else
                    warn "could not enable NetworkManager — enable manually"
                fi
            fi
        fi
    fi

    # Audio: no server is enabled system-wide by this installer; report
    # what was detected so users know what serves pamixer (or what makes
    # the i3 volume keys fall back to amixer).
    case "$DETECTED_AUDIO_BACKEND" in
        pipewire)
            info "PipeWire detected — pamixer works via its pulse-compatible interface" ;;
        pulseaudio)
            info "PulseAudio detected — enable via Void docs if needed (volume keys use pamixer)" ;;
        alsa)
            info "Plain ALSA detected — volume keys fall back to amixer" ;;
        none)
            info "No audio server detected — volume keys fall back to amixer" ;;
        *)
            info "Audio backend unknown — volume keys fall back to amixer" ;;
    esac
}

# ---------- Rollback ----------
# Restore a backup snapshot to a target path, preserving user-created
# entries that are not part of the backup. Safe to run multiple times.
restore_backup_entry() {
    local snap="$1" target="$2"
    if [[ -L "$snap" ]]; then
        if [[ -e "$target" || -L "$target" ]]; then
            rm -rf "$target"
        fi
        mkdir -p "$(dirname -- "$target")"
        cp -a "$snap" "$target"
        return 0
    elif [[ -f "$snap" ]]; then
        if [[ -e "$target" || -L "$target" ]]; then
            rm -rf "$target"
        fi
        mkdir -p "$(dirname -- "$target")"
        cp -a "$snap" "$target"
        return 0
    elif [[ -d "$snap" ]]; then
        mkdir -p "$target"
        local entry
        while IFS= read -r -d '' entry; do
            local name="${entry#"$snap"/}"
            local tentry="$target/$name"
            if [[ -e "$tentry" || -L "$tentry" ]]; then
                rm -rf "$tentry"
            fi
            if ! cp -a "$entry" "$tentry"; then
                warn "rollback: failed to restore $tentry"
                continue
            fi
        done < <(find "$snap" -mindepth 1 -maxdepth 1 -print0 | sort -z)
        return 0
    else
        warn "rollback: unknown snapshot type for $snap"
        return 1
    fi
}

rollback() {
    warn "Installation failed — rolling back ..."
    # restore backups (reverse order), entry-level to preserve user data
    local idx rel dst src
    for (( idx=${#BACKED_UP_PATHS[@]}-1; idx>=0; idx-- )); do
        rel="${BACKED_UP_PATHS[$idx]}"
        dst="$HOME/$rel"
        src="$BACKUP_DIR/$rel"
        [[ -e "$src" || -L "$src" ]] || continue
        if ! restore_backup_entry "$src" "$dst"; then
            warn "rollback: failed to restore $rel from $src"
            continue
        fi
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
            if ! sudo rm -f "${CREATED_SERVICE_LINKS[$idx]}" 2>/dev/null; then
                warn "rollback: could not remove service link ${CREATED_SERVICE_LINKS[$idx]} (privilege required)"
            else
                info "removed service link ${CREATED_SERVICE_LINKS[$idx]}"
            fi
        fi
    done
    # Record package ownership on the failure path, too: without this the
    # net-new packages stay installed while the manifest is reset by the
    # next run, and a retry re-classifies them as pre-existing — a
    # permanent ownership leak. The full classification (pre-existing AND
    # net-new) is written so the failed manifest is a complete ownership
    # record for inspection/recovery. Rows are idempotent (state_add_row
    # collapses exact duplicates), so re-adding after a later successful
    # run is safe. Skipped when the pre-existing snapshot was never taken
    # (signal before main reached it).
    if [[ -n "${PREEXISTING_PACKAGES[*]+set}" ]]; then
        ensure_state_dir
        local pkg
        local -a rollback_pkgs=()
        mapfile -t rollback_pkgs < <(package_list)
        for pkg in "${rollback_pkgs[@]}"; do
            if [[ " ${PREEXISTING_PACKAGES[*]} " == *" $pkg "* ]]; then
                state_add_row "pkg_preexisted"$'\t'"$pkg"
            elif package_installed "$pkg"; then
                state_add_row "pkg_new"$'\t'"$pkg"
            fi
        done
    fi
    # mark the transaction failed; keep the manifest for inspection/recovery
    ensure_state_dir
    if [[ -f "$STATE_FILE" ]]; then
        cp -a "$STATE_FILE" "$STATE_DIR/manifest.failed.tsv" 2>/dev/null || true
        state_set transaction_state failed
        state_set complete no
    fi
    if [[ -n "$BACKUP_DIR" ]]; then
        warn "Rollback complete. Original backups preserved under $BACKUP_DIR"
    else
        warn "Rollback complete."
    fi
}

handle_signal() {
    local sig="$1"
    if [[ -n "${SIGNAL_HANDLED:-}" ]]; then
        # Second signal (e.g. a second Ctrl-C): stop waiting and exit now;
        # the first rollback already finished or was interrupted by us.
        exit 130
    fi
    SIGNAL_HANDLED=1
    if $DRY_RUN; then
        warn "Interrupted ($sig) — dry run, nothing to roll back."
        exit 130
    fi
    warn "Interrupted ($sig) — rolling back ..."
    # Do not swallow rollback's stderr: its diagnostics are the only record
    # of what was restored on an interrupted run.
    rollback || warn "rollback reported errors (see above)"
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
    # Preserve prior backup ownership and package ownership across the wipe
    # (upgrades AND retries after a failure: a failed or in-progress manifest
    # still records what this project installed, so a retry must not
    # re-classify its packages as pre-existing).
    if [[ -f "$STATE_FILE" ]]; then
        PREV_BACKUP_DIR="$(state_backup_dir 2>/dev/null || true)"
        PREV_BACKUP_HISTORY="$(state_backup_history 2>/dev/null || true)"
        # capture previous package ownership so it survives upgrades
        local line d_path d_hash d_mode
        while IFS= read -r line; do
            case "$line" in
                pkg_new$'	'*) PREV_NEW_PACKAGES+=("${line#*$'	'}") ;;
                pkg_preexisted$'	'*) PREV_PREEXISTING_PACKAGES+=("${line#*$'	'}") ;;
                deployed$'	'*)
                    # Capture deployed-file fingerprints before the wipe so
                    # backup_existing can skip unchanged managed files.
                    # Legacy 3-field rows leave d_mode empty (content-only compare).
                    d_path="${line#deployed$'	'}"
                    IFS=$'	' read -r d_path d_hash d_mode <<< "$d_path"
                    PREV_DEPLOYED_HASHES["$d_path"]="${d_hash:-}"
                    PREV_DEPLOYED_MODES["$d_path"]="${d_mode:-}"
                    ;;
            esac
        done < "$STATE_FILE"
    else
        PREV_BACKUP_DIR=""
        PREV_BACKUP_HISTORY=""
        PREV_NEW_PACKAGES=()
        PREV_PREEXISTING_PACKAGES=()
        PREV_DEPLOYED_HASHES=()
        PREV_DEPLOYED_MODES=()
    fi
    rm -f "$STATE_FILE"
    state_set version 2
    state_set installed_at "$(date -Iseconds)"
    state_set mode "$MODE"
    state_set repo_dir "$REPO_DIR"
    state_set version_tag "$VERSION"
    state_set transaction_state in-progress
    # An in-progress transaction is explicitly incomplete.
    state_set complete no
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
                state_add_deployed_copy "$path" "$(hash_file "$path")" "$(file_mode "$path")"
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

    # Audio backend detection (P3.3): read-only probe, safe in dry-run.
    # Consumed by enable_services messaging and the volume-key fallback
    # in the deployed i3 config (pamixer || amixer).
    detect_audio_backend
    info "Audio backend: $DETECTED_AUDIO_BACKEND"

    # Hardware detection for --with-hardware / --gpu-driver (read-only,
    # safe in dry-run: it mutates no state).
    if $WITH_HARDWARE || [[ -n "$GPU_DRIVER_OVERRIDE" ]]; then
        if [[ -n "$GPU_DRIVER_OVERRIDE" ]]; then
            DETECTED_GPU_KIND="$GPU_DRIVER_OVERRIDE"
            info "GPU driver overridden via --gpu-driver: $DETECTED_GPU_KIND"
        else
            detect_hardware
        fi
        resolve_hardware_packages
        if [[ ${#HARDWARE_PACKAGES[@]} -eq 0 ]]; then
            warn "No GPU driver packages resolved (gpu: ${DETECTED_GPU_KIND:-undetected}) — nothing extra to install. Override with --gpu-driver=KIND."
        fi
    fi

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
        while IFS= read -r t; do to_backup+=("$t"); done < <(existing_backup_targets)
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
    while IFS= read -r t; do to_backup+=("$t"); done < <(existing_backup_targets)

    if [[ ${#to_backup[@]} -gt 0 ]]; then
        BACKUP_DIR="$(unique_backup_dir)"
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
    # No chmod for launch.sh here: deploy_copy_tree uses cp -a, which
    # preserves the payload's 755 mode. A chmod +x with 2>/dev/null || true
    # used to live here and silently hid missing-file bugs.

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

main "$@"
