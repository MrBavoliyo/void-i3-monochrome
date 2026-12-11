#!/usr/bin/env bash
#==========================================================
#  Path validation for project-managed locations.
#  All deployment paths must be validated before any filesystem
#  operation. Never source the manifest.
#==========================================================

# Approved deployment prefixes (resolved under $HOME).
# Subdirectories of these are allowed; anything else is rejected.
allowed_deploy_prefixes() {
    printf '%s\n' \
        "$HOME/.config/i3" \
        "$HOME/.config/polybar" \
        "$HOME/.config/alacritty" \
        "$HOME/.config/rofi" \
        "$HOME/wallpapers"
}

exact_deploy_files() {
    printf '%s\n' \
        "$HOME/.zshrc" \
        "$HOME/.xinitrc"
}

nearest_existing_ancestor_raw() {
    local target="$1"
    local probe
    probe="$(dirname -- "$target")"
    while [[ ! -e "$probe" && ! -L "$probe" ]]; do
        if [[ "$probe" == "/" ]]; then return 1; fi
        probe="$(dirname -- "$probe")"
    done
    printf '%s\n' "$probe"
}

nearest_existing_ancestor() {
    local target="$1"
    local a
    a="$(nearest_existing_ancestor_raw "$target")" || return 1
    realpath -- "$a" 2>/dev/null
}

# Returns 0 if any ancestor directory between $HOME and $target is a symlink.
# The $HOME root itself being a symlink is acceptable (common user namespace setup).
has_symlink_ancestor() {
    local target="$1"
    local rel="${target#"$HOME"/}"
    local cur="$HOME" rest="$rel" comp
    # Skip checking the home root itself — it's OK if $HOME is a symlink.
    # Actually, we should start fresh for each component after the first.
    while [[ "$rest" == */* ]]; do
        comp="${rest%%/*}"
        cur="$cur/$comp"
        if [[ -L "$cur" ]]; then
            return 0
        fi
        rest="${rest#*/}"
    done
    # If rest is non-empty, the target itself is a file/directory — check if it's a symlink
    # that resolves outside (this is also OK if it's the known deployed symlink).
    return 1
}

# Returns 0 (valid) and prints the resolved absolute path on stdout,
# or returns non-zero with an error message on stderr.
validate_deploy_path() {
    local target="$1"
    local allow_external_symlink="${2:-}"
    local expected_target="${3:-}"
    [[ -n "$target" ]] || { echo "empty path" >&2; return 1; }
    [[ "$target" == /* ]] || { echo "path must be absolute: $target" >&2; return 1; }
    # reject traversal components
    case "$target" in
        *..*) echo "path contains '..': $target" >&2; return 1 ;;
    esac
    # must be under $HOME
    if [[ "$target" != "$HOME"/* && "$target" != "$HOME" ]]; then
        echo "path outside HOME: $target" >&2; return 1
    fi

    # exact single-file targets
    local exact
    while IFS= read -r exact; do
        if [[ "$target" == "$exact" ]]; then
            # Exact-file targets must not be symlinks unless the caller
            # explicitly says the link is the expected project symlink
            # (never follow a destination symlink and overwrite an
            # unrelated target such as ~/.ssh/config).
            if [[ -L "$target" ]]; then
                local rt
                rt="$(readlink -- "$target" 2>/dev/null || true)"
                if [[ -n "$expected_target" && "$rt" == "$expected_target" ]]; then
                    printf '%s\n' "$target"
                    return 0
                fi
                echo "refusing to overwrite existing symlink at exact-file target: $target (target: $rt)" >&2
                return 1
            fi
            printf '%s\n' "$target"
            return 0
        fi
    done < <(exact_deploy_files)

    # directory-based targets: must be inside an approved prefix
    local prefix
    while IFS= read -r prefix; do
        [[ "$target" == "$prefix" || "$target" == "$prefix"/* ]] || continue
        # Check the full path structure by traversing components
        local raw_ancestor
        raw_ancestor="$(nearest_existing_ancestor_raw "$target")" || { echo "cannot resolve ancestor of: $target" >&2; return 1; }
        local resolved_ancestor
        resolved_ancestor="$(realpath -- "$raw_ancestor" 2>/dev/null)" || { echo "cannot resolve ancestor of: $target" >&2; return 1; }
        local resolved_home
        resolved_home="$(realpath -- "$HOME" 2>/dev/null)" || resolved_home="$HOME"
        [[ "$resolved_ancestor" == "$resolved_home" || "$resolved_ancestor" == "$resolved_home"/* ]] || { echo "resolved ancestor outside HOME: $resolved_ancestor" >&2; return 1; }
        # proposed final path = resolved ancestor + remainder
        local rel="${target#"$raw_ancestor"/}"
        [[ "$rel" == "$target" ]] && rel="."
        local proposed="$resolved_ancestor/$rel"
        proposed="$(realpath --no-symlinks -- "$proposed" 2>/dev/null)" || proposed="$resolved_ancestor/$rel"
        [[ "$proposed" != "$prefix" && "$proposed" != "$prefix"/* ]] && { echo "proposed path escapes allowed prefix: $proposed (prefix: $prefix)" >&2; return 1; }
        # Reject if any PATH COMPONENT (parent directories) between the final target and
        # the home root is a symlink. The home root itself being a link is acceptable.
        local rel_component cur comp
        rel_component="${target#$HOME/}"  # e.g., ".config/i3/config"
        cur="$HOME"  # start at the full home path; the first component will be appended
        while [[ "$rel_component" == */* ]]; do
            comp="${rel_component%%/*}"
            cur="$cur/$comp"
            [[ -L "$cur" ]] && return 1
            rel_component="${rel_component#*/}"
        done
        # (Note: the final directory/component itself is allowed to be a symlink via
        # allow_external_symlink; we only check proper parents).
        if ! has_symlink_ancestor "$target" 2>/dev/null; then
            echo "path traverses a symlinked directory: $target" >&2
            return 1
        fi
        # the exact-file branch above already rejected symlink-to-outside targets;
        # also reject if the target itself is a symlink resolving outside HOME
        # (unless explicitly allowed for known project-deployed symlinks)
        if [[ -L "$target" && -z "$allow_external_symlink" ]]; then
            local rt
            rt="$(realpath -- "$target" 2>/dev/null || true)"
            if [[ -n "$rt" && "$rt" != "$HOME"/* && "$rt" != "$resolved_home"/* ]]; then
                echo "existing symlink target resolves outside HOME: $rt" >&2
                return 1
            fi
        fi
        printf '%s\n' "$target"
        return 0
    done < <(allowed_deploy_prefixes)

    echo "path not in any approved deployment location: $target" >&2
    return 1
}

# Approved runit service link names under /var/service.
is_approved_service_link() {
    local path="$1"
    [[ "$path" == "/var/service/"* ]] || return 1
    local name="${path#/var/service/}"
    case "$name" in
        dbus|elogind|alsa|NetworkManager) return 0 ;;
    esac
    return 1
}

# Validate a backup directory. Must be under $HOME, not a symlink, not traversal.
validate_backup_dir() {
    local d="$1"
    [[ -n "$d" ]] || { echo "empty backup dir" >&2; return 1; }
    [[ "$d" == /* ]] || { echo "backup dir must be absolute: $d" >&2; return 1; }
    case "$d" in
        *..*) echo "backup dir contains '..': $d" >&2; return 1 ;;
    esac
    [[ "$d" == "$HOME"/* ]] || { echo "backup dir outside HOME: $d" >&2; return 1; }
    [[ -d "$d" ]] || { echo "backup dir missing: $d" >&2; return 1; }
    if [[ -L "$d" ]]; then
        echo "backup dir is a symlink: $d" >&2
        return 1
    fi
    local resolved
    resolved="$(realpath -- "$d" 2>/dev/null)" || { echo "cannot resolve backup dir: $d" >&2; return 1; }
    [[ "$resolved" == "$HOME"/* ]] || { echo "backup dir resolves outside HOME: $resolved" >&2; return 1; }
    printf '%s\n' "$resolved"
    return 0
}
