#!/usr/bin/env bash
#==========================================================
#  Installation-state manifest — ~/.local/state/void-i3-monochrome/manifest.tsv
#  TSV rows. Known keys:
#    version, installed_at, mode, repo_dir, version_tag, transaction_state,
#    backup_dir, backup_history, optional_requested, hardware_requested
#  List rows:
#    pkg_new / pkg_preexisted        <name>
#    service_link                    <absolute link path>
#    deployed                        <path>  <sha256>
#    deployed_link                   <path>  <readlink target>  <sha256>
# Never source or execute the manifest. Validate strictly before use.
#==========================================================

# ----- IO ---------------------------------------------------
state_ensure() { [[ -f "$STATE_FILE" ]] || return 0; }

state_get() {
    local key="$1"
    [[ -f "$STATE_FILE" ]] || return 1
    local line
    line="$(grep -F -m1 "$key"$'\t' "$STATE_FILE" 2>/dev/null)" || return 1
    [[ -n "$line" ]] || return 1
    printf '%s' "${line#*$'\t'}"
}

state_set() {
    local key="$1" value="$2"
    local tmp
    tmp="$(mktemp "${STATE_FILE}.XXXXXX")" || return 1
    if [[ -f "$STATE_FILE" ]]; then
        grep -v -F "$key"$'\t' "$STATE_FILE" > "$tmp" 2>/dev/null || true
    else
        : > "$tmp"
    fi
    printf '%s\t%s\n' "$key" "$value" >> "$tmp"
    mv "$tmp" "$STATE_FILE" && chmod 600 "$STATE_FILE"
}

state_add_row() {
    local row="$1"   # full row, e.g. "pkg_new\tfoo"
    local tmp
    tmp="$(mktemp "${STATE_FILE}.XXXXXX")" || return 1
    if [[ -f "$STATE_FILE" ]]; then
        cat "$STATE_FILE" > "$tmp"
    else
        : > "$tmp"
    fi
    printf '%s\n' "$row" >> "$tmp"
    mv "$tmp" "$STATE_FILE" && chmod 600 "$STATE_FILE"
}

state_remove_row_matching() {
    local key="$1" match="$2"   # key + exact second field match
    [[ -f "$STATE_FILE" ]] || return 0
    local tmp
    tmp="$(mktemp "${STATE_FILE}.XXXXXX")" || return 1
    grep -v -F "$key"$'\t'"$match" "$STATE_FILE" > "$tmp" 2>/dev/null || true
    mv "$tmp" "$STATE_FILE" && chmod 600 "$STATE_FILE"
}

state_reset() {
    rm -f "$STATE_FILE"
}

state_transaction_state() {
    state_get transaction_state 2>/dev/null || echo ""
}
state_mark_in_progress() { state_set transaction_state in-progress; }
state_mark_complete()   { state_set transaction_state complete; state_set complete yes; }

# ----- List accessors ---------------------------------------
state_list() {
    # $1 = key prefix; prints remaining fields, one per line
    local key="$1"
    [[ -f "$STATE_FILE" ]] || return 0
    while IFS= read -r line; do
        [[ "$line" == "$key"$'\t'* ]] || continue
        printf '%s\n' "${line#*$'\t'}"
    done < "$STATE_FILE"
}

state_deployed_list() {
    local mode
    mode="$(state_get mode 2>/dev/null || echo copy)"
    [[ -f "$STATE_FILE" ]] || return 0
    if [[ "$mode" == "symlink" ]]; then
        while IFS=$'\t' read -r key path target hash; do
            [[ "$key" == "deployed_link" ]] || continue
            printf '%s\t%s\t%s\n' "$path" "$target" "$hash"
        done < "$STATE_FILE"
    else
        while IFS=$'\t' read -r key path hash; do
            [[ "$key" == "deployed" ]] || continue
            printf '%s\t%s\t%s\n' "$path" "" "$hash"
        done < "$STATE_FILE"
    fi
}

state_add_deployed_copy() {
    local path="$1" hash="$2"
    state_remove_row_matching deployed "$path"
    state_add_row "deployed"$'\t'"$path"$'\t'"$hash"
}

state_add_deployed_link() {
    local path="$1" target="$2" hash="$3"
    state_remove_row_matching deployed_link "$path"
    state_add_row "deployed_link"$'\t'"$path"$'\t'"$target"$'\t'"$hash"
}

state_remove_deployed() {
    local path="$1"
    state_remove_row_matching deployed "$path"
    state_remove_row_matching deployed_link "$path"
}

state_packages_installed_by_project() {
    state_list pkg_new
}

state_packages_preexisted() {
    state_list pkg_preexisted
}

state_service_links_created() {
    state_list service_link
}

state_backup_dir() { state_get backup_dir 2>/dev/null || true; }
state_backup_history() {
    state_get backup_history 2>/dev/null || true
}

state_add_backup_dir() {
    local d="$1"
    local cur
    cur="$(state_backup_history)"
    if [[ -z "$cur" ]]; then
        state_set backup_history "$d"
    else
        state_set backup_history "$cur;$d"
    fi
}

hash_file() {
    sha256sum "$1" 2>/dev/null | cut -d' ' -f1
}

# ----- Strict manifest validation --------------------------
# Returns 0 on success; prints a diagnostic on stderr and returns non-zero on failure.
validate_manifest() {
    [[ -f "$STATE_FILE" ]] || { echo "manifest not found: $STATE_FILE" >&2; return 1; }
    [[ -r "$STATE_FILE" ]] || { echo "manifest not readable: $STATE_FILE" >&2; return 1; }

    local line lineno=0
    local mode=""
    local backup_dir=""
    local seen_paths=""

    # read keys
    while IFS= read -r line || [[ -n "$line" ]]; do
        lineno=$((lineno+1))
        [[ -z "$line" ]] && continue
        local key
        key="${line%%$'\t'*}"
        case "$key" in
            version|installed_at|mode|repo_dir|version_tag|transaction_state|backup_dir|backup_history|optional_requested|hardware_requested|complete)
                ;;
            pkg_new|pkg_preexisted)
                local name="${line#*$'\t'}"
                [[ -z "$name" ]] && { echo "line $lineno: $key missing package name" >&2; return 1; }
                ;;
            service_link)
                local sp="${line#*$'\t'}"
                [[ -z "$sp" ]] && { echo "line $lineno: service_link missing path" >&2; return 1; }
                ;;
            deployed)
                local path hash
                path="$(printf '%s' "$line" | cut -f2)"
                hash="$(printf '%s' "$line" | cut -f3)"
                [[ -z "$path" ]] && { echo "line $lineno: deployed row missing path" >&2; return 1; }
                [[ -n "$hash" ]] || { echo "line $lineno: deployed row missing sha256" >&2; return 1; }
                [[ "$hash" =~ ^[0-9a-f]{64}$ ]] || { echo "line $lineno: deployed row has bad sha256" >&2; return 1; }
                ;;
            deployed_link)
                local path target hash
                path="$(printf '%s' "$line" | cut -f2)"
                target="$(printf '%s' "$line" | cut -f3)"
                hash="$(printf '%s' "$line" | cut -f4)"
                [[ -z "$path" || -z "$target" ]] && { echo "line $lineno: deployed_link row missing path/target" >&2; return 1; }
                [[ -n "$hash" ]] || { echo "line $lineno: deployed_link row missing sha256" >&2; return 1; }
                [[ "$hash" =~ ^[0-9a-f]{64}$ ]] || { echo "line $lineno: deployed_link row has bad sha256" >&2; return 1; }
                ;;
            *)
                echo "line $lineno: unknown key '$key'" >&2; return 1 ;;
        esac
    done < "$STATE_FILE"

    # mode
    mode="$(state_get mode 2>/dev/null || true)"
    [[ -n "$mode" ]] || { echo "missing 'mode'" >&2; return 1; }
    [[ "$mode" == "copy" || "$mode" == "symlink" ]] || { echo "invalid mode '$mode'" >&2; return 1; }

    # symlink rows must not appear in copy mode and vice versa
    if [[ "$mode" == "copy" ]]; then
        if grep -q $'^deployed_link\t' "$STATE_FILE"; then
            echo "deployed_link rows present in copy mode manifest" >&2; return 1
        fi
    else
        if grep -q $'^deployed\t' "$STATE_FILE"; then
            echo "deployed rows present in symlink mode manifest" >&2; return 1
        fi
    fi

    # repo_dir
    local repo_dir
    repo_dir="$(state_get repo_dir 2>/dev/null || true)"
    [[ -n "$repo_dir" ]] || { echo "missing 'repo_dir'" >&2; return 1; }
    [[ -d "$repo_dir" ]] || { echo "repo_dir missing: $repo_dir" >&2; return 1; }

    # backup_dir
    backup_dir="$(state_get backup_dir 2>/dev/null || true)"
    if [[ -n "$backup_dir" ]]; then
        # validation with the path validator (sourced by caller)
        if declare -F validate_backup_dir >/dev/null; then
            validate_backup_dir "$backup_dir" >/dev/null 2>&1 || { echo "backup_dir invalid: $backup_dir" >&2; return 1; }
        else
            [[ "$backup_dir" == "$HOME"/* ]] || { echo "backup_dir outside HOME: $backup_dir" >&2; return 1; }
            [[ -d "$backup_dir" ]] || { echo "backup_dir missing: $backup_dir" >&2; return 1; }
        fi
    fi

    # deployed path validation
    if declare -F validate_deploy_path >/dev/null; then
        local seen_paths=""
        while IFS= read -r line; do
            [[ "$line" == deployed*$'\t'* ]] || continue
            local key="${line%%$'\t'*}"
            local path
            path="$(printf '%s' "$line" | cut -f2)"
            local flag=""
            [[ "$key" == "deployed_link" ]] && flag="allow-external-symlink"
            if ! validate_deploy_path "$path" "$flag" >/dev/null 2>&1; then
                echo "deployed path rejected: $path" >&2
                return 1
            fi
            if [[ -z "$seen_paths" ]]; then seen_paths="$path"
            else
                [[ ";$seen_paths;" == *";$path;"* ]] && { echo "duplicate deployed path: $path" >&2; return 1; }
                seen_paths="$seen_paths;$path"
            fi
        done < "$STATE_FILE"
    fi

    return 0
}
