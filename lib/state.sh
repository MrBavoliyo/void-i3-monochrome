#!/usr/bin/env bash
#==========================================================
#  Installation-state manifest — ~/.local/state/void-i3-monochrome/manifest.tsv
#  TSV rows. Known keys:
#    version, installed_at, mode, repo_dir, version_tag, transaction_state,
#    backup_dir, backup_history, optional_requested, hardware_requested
#  List rows:
#    pkg_new / pkg_preexisted        <name>
#    service_link                    <absolute link path>
#    deployed                        <path>  <sha256>  [<mode>]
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
    # Strip trailing whitespace, carriage returns, and trailing newline before returning
    printf '%s' "${line#*$'\t'}" | sed 's/[[:space:]]*$//'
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
        # Drop an exact duplicate of the row before appending (idempotent
        # add). List keys (pkg_new, service_link, deployed, backup) keep
        # their multiple rows — only identical rows collapse.
        grep -v -x -F "$row" "$STATE_FILE" > "$tmp" 2>/dev/null || : > "$tmp"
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
    # Compare the first and second TSV fields exactly; keep every other
    # column of surviving rows untouched. A substring grep would also
    # drop rows whose second field merely starts with $match (e.g.
    # removing "deployed\t/home/user/config" must not remove the
    # same-prefix "deployed\t/home/user/config.backup\t<sha>" row).
    local line f1 f2
    while IFS= read -r line || [[ -n "$line" ]]; do
        if [[ "$line" == *$'\t'* ]]; then
            f1="${line%%$'\t'*}"
            f2="${line#*$'\t'}"
            f2="${f2%%$'\t'*}"
            if [[ "$f1" == "$key" && "$f2" == "$match" ]]; then
                continue
            fi
        fi
        printf '%s\n' "$line"
    done < "$STATE_FILE" > "$tmp"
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
            # 4th field (mode) is always present for uniform consumers;
            # symlink rows carry no mode.
            printf '%s\t%s\t%s\t%s\n' "$path" "$target" "$hash" ""
        done < "$STATE_FILE"
    else
        # Legacy 3-field rows leave $mode empty; consumers treat an empty
        # recorded mode as "unknown — compare content only".
        while IFS=$'\t' read -r key path hash mode; do
            [[ "$key" == "deployed" ]] || continue
            printf '%s\t%s\t%s\t%s\n' "$path" "" "$hash" "${mode:-}"
        done < "$STATE_FILE"
    fi
}

state_add_deployed_copy() {
    local path="$1" hash="$2" mode="${3:-}"
    state_remove_row_matching deployed "$path"
    state_add_row "deployed"$'\t'"$path"$'\t'"$hash"$'\t'"$mode"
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

file_mode() {
    # POSIX-ish octal permission bits of $1 (e.g. 644). Empty on failure.
    stat -c '%a' -- "$1" 2>/dev/null
}

# ----- Strict manifest validation --------------------------
# Security boundary: every destructive consumer (uninstall, recovery,
# verification) must call this before touching anything.

is_valid_sha256() {
    [[ "$1" =~ ^[0-9a-f]{64}$ ]]
}

is_valid_package_name() {
    [[ "$1" =~ ^[a-z0-9][a-z0-9+.-]*$ ]]
}

validate_manifest() {
    [[ -f "$STATE_FILE" ]] || { echo "manifest not found: $STATE_FILE" >&2; return 1; }
    [[ -r "$STATE_FILE" ]] || { echo "manifest not readable: $STATE_FILE" >&2; return 1; }

    local line key
    local -A seen=()
    local -a rows=()
    while IFS= read -r line || [[ -n "$line" ]]; do
        if [[ -z "$line" ]]; then
            echo "blank line in manifest" >&2; return 1
        fi
        if [[ "$line" == *$'\r'* ]]; then
            echo "malformed row (CR): $line" >&2; return 1
        fi
        key="${line%%$'\t'*}"
        case "$key" in
            version|installed_at|mode|repo_dir|version_tag|transaction_state|backup_dir|backup_history|optional_requested|hardware_requested|complete|pkg_new|pkg_preexisted|service_link|deployed|deployed_link|backup) ;;
            *)
                echo "line: unknown key '$key'" >&2; return 1 ;;
        esac
        case "$key" in
            version|installed_at|mode|repo_dir|version_tag|transaction_state|backup_dir|backup_history|optional_requested|hardware_requested|complete)
                if [[ -n "${seen[$key]:-}" ]]; then
                    echo "duplicate key: $key" >&2; return 1
                fi
                seen[$key]=1
                ;;
        esac
        rows+=("$line")
    done < "$STATE_FILE"

    # required singleton keys
    local req="version installed_at mode repo_dir version_tag transaction_state complete optional_requested hardware_requested"
    local r
    for r in $req; do
        [[ -n "${seen[$r]:-}" ]] || { echo "missing required key: $r" >&2; return 1; }
    done

    # ---- validate singleton values ----
    local mode state complete opt hw version vtag repo_dir
    mode="$(state_get mode 2>/dev/null || true)"
    [[ "$mode" == "copy" || "$mode" == "symlink" ]] || { echo "invalid mode '$mode'" >&2; return 1; }
    state="$(state_get transaction_state 2>/dev/null || true)"
    case "$state" in
        in-progress|complete|failed) ;;
        *) echo "invalid transaction_state '$state'" >&2; return 1 ;;
    esac
    complete="$(state_get complete 2>/dev/null || true)"
    [[ "$complete" == "yes" || "$complete" == "no" ]] || { echo "invalid complete value '$complete'" >&2; return 1; }
    if [[ "$complete" == "yes" ]]; then
        [[ "$state" == "complete" ]] || { echo "complete=yes requires transaction_state=complete" >&2; return 1; }
    else
        [[ "$state" != "complete" ]] || { echo "complete=no requires transaction_state != complete" >&2; return 1; }
    fi
    opt="$(state_get optional_requested 2>/dev/null || true)"
    [[ "$opt" == "yes" || "$opt" == "no" ]] || { echo "invalid optional_requested '$opt'" >&2; return 1; }
    hw="$(state_get hardware_requested 2>/dev/null || true)"
    [[ "$hw" == "yes" || "$hw" == "no" ]] || { echo "invalid hardware_requested '$hw'" >&2; return 1; }
    version="$(state_get version 2>/dev/null || true)"
    [[ "$version" =~ ^[0-9]+$ ]] || { echo "invalid version '$version'" >&2; return 1; }
    vtag="$(state_get version_tag 2>/dev/null || true)"
    [[ -n "$vtag" ]] || { echo "version_tag must not be empty" >&2; return 1; }
    repo_dir="$(state_get repo_dir 2>/dev/null || true)"
    [[ -n "$repo_dir" && -d "$repo_dir" ]] || { echo "repo_dir missing or not a directory: $repo_dir" >&2; return 1; }

    # backup_dir / backup_history
    local bd bh rest entry
    bd="$(state_get backup_dir 2>/dev/null || true)"
    if [[ -n "$bd" ]]; then
        if ! validate_backup_dir "$bd" >/dev/null 2>&1; then
            echo "invalid backup_dir: $bd" >&2; return 1
        fi
    fi
    bh="$(state_get backup_history 2>/dev/null || true)"
    if [[ -n "$bh" ]]; then
        rest="$bh"
        while [[ -n "$rest" ]]; do
            entry="${rest%%;*}"
            if [[ -z "$entry" ]]; then
                echo "empty entry in backup_history" >&2; return 1
            fi
            if ! validate_backup_dir "$entry" >/dev/null 2>&1; then
                echo "invalid backup_history entry: $entry" >&2; return 1
            fi
            if [[ "$rest" == *";"* ]]; then
                rest="${rest#*;}"
            else
                rest=""
            fi
        done
    fi

    # ---- validate row shapes ----
    local line path target hash
    for line in "${rows[@]}"; do
        local -a f
        IFS=$'\t' read -r -a f <<< "$line"
        case "${f[0]}" in
            version|installed_at|mode|repo_dir|version_tag|transaction_state|backup_dir|backup_history|optional_requested|hardware_requested|complete)
                continue
                ;;
            pkg_new|pkg_preexisted)
                if [[ "${#f[@]}" -ne 2 ]]; then
                    echo "row must have 2 fields: $line" >&2; return 1
                fi
                if ! is_valid_package_name "${f[1]}"; then
                    echo "invalid package name in row: $line" >&2; return 1
                fi
                ;;
            service_link)
                if [[ "${#f[@]}" -ne 2 ]]; then
                    echo "row must have 2 fields: $line" >&2; return 1
                fi
                if ! is_approved_service_link "${f[1]}"; then
                    echo "service_link not allowlisted: ${f[1]}" >&2; return 1
                fi
                ;;
            deployed)
                # 3 fields = legacy row (no mode); 4 fields = path, sha256,
                # mode (mode may be empty when the mode was unreadable).
                if [[ "${#f[@]}" -eq 4 && ! "${f[3]}" =~ ^([0-7]{3,4})?$ ]]; then
                    echo "deployed row has bad mode: $line" >&2; return 1
                elif [[ "${#f[@]}" -ne 3 && "${#f[@]}" -ne 4 ]]; then
                    echo "row must have 3 or 4 fields: $line" >&2; return 1
                fi
                if ! is_valid_sha256 "${f[2]}"; then
                    echo "deployed row has bad sha256: $line" >&2; return 1
                fi
                ;;
            deployed_link)
                if [[ "${#f[@]}" -ne 4 ]]; then
                    echo "row must have 4 fields: $line" >&2; return 1
                fi
                if [[ -z "${f[2]}" ]]; then
                    echo "deployed_link row missing target: $line" >&2; return 1
                fi
                if ! is_valid_sha256 "${f[3]}"; then
                    echo "deployed_link row has bad sha256: $line" >&2; return 1
                fi
                ;;
            backup)
                if [[ "${#f[@]}" -ne 2 ]]; then
                    echo "row must have 2 fields: $line" >&2; return 1
                fi
                ;;
            *)
                echo "unhandled row: $line" >&2; return 1
                ;;
        esac
    done

    # ---- validate paths / uniqueness for deployed*, backup rows ----
    local -A seen_paths_set=()
    local flag=""
    [[ "$mode" == "symlink" ]] && flag="allow-external-symlink"
    for line in "${rows[@]}"; do
        case "$line" in
            deployed_link*)
                path="$(printf '%s' "$line" | cut -f2)"
                local vflag="$flag"
                local vexpected=""
                if [[ "$line" == deployed_link*$'\t'* ]]; then
                    local vtarget
                    vtarget="$(printf '%s' "$line" | cut -f3)"
                    # for exact-file targets, allow the project symlink
                    # only if its target matches the recorded target
                    vexpected="$vtarget"
                fi
                if ! validate_deploy_path "$path" "$vflag" "$vexpected" >/dev/null 2>&1; then
                    echo "path rejected by validator: $path" >&2
                    return 1
                fi
                if [[ -n "${seen_paths_set[$path]:-}" ]]; then
                    echo "duplicate path in manifest: $path" >&2
                    return 1
                fi
                seen_paths_set[$path]=1
                ;;
            backup$'\t'*)
                path="${line#*$'\t'}"
                if ! validate_deploy_path "$path" "$flag" >/dev/null 2>&1; then
                    echo "path rejected by validator: $path" >&2
                    return 1
                fi
                ;;
            deployed*)
                path="$(printf '%s' "$line" | cut -f2)"
                if ! validate_deploy_path "$path" "$flag" >/dev/null 2>&1; then
                    echo "path rejected by validator: $path" >&2
                    return 1
                fi
                if [[ -n "${seen_paths_set[$path]:-}" ]]; then
                    echo "duplicate path in manifest: $path" >&2
                    return 1
                fi
                seen_paths_set[$path]=1
                ;;
        esac
    done

    # copy mode must not have deployed_link rows; symlink mode must not have deployed rows
    if [[ "$mode" == "copy" ]]; then
        if grep -q $'^deployed_link\t' "$STATE_FILE"; then
            echo "deployed_link rows present in copy mode manifest" >&2; return 1
        fi
    else
        if grep -q $'^deployed\t' "$STATE_FILE"; then
            echo "deployed rows present in symlink mode manifest" >&2; return 1
        fi
    fi

    return 0
}
