#!/usr/bin/env bash
#==========================================================
#  Write-ahead transaction journal.
#  Rows: <op>\t<target>\t<status>
#  op: backup | deploy | service_link | package | verify
#  status: planned | done
#  The journal is persisted atomically (temp file + rename) with
#  restrictive permissions. It records the intended operation and
#  enough information to reverse it *before* the operation runs.
#==========================================================

journal_init() {
    local dir
    dir="$(dirname -- "$JOURNAL_FILE")"
    mkdir -p "$dir"
    : > "$JOURNAL_FILE"
    chmod 600 "$JOURNAL_FILE"
}

journal_add() {
    local op="$1" target="$2" status="$3"
    local tmp
    tmp="$(mktemp "${JOURNAL_FILE}.XXXXXX")" || return 1
    cat "$JOURNAL_FILE" > "$tmp" 2>/dev/null || : > "$tmp"
    printf '%s\t%s\t%s\n' "$op" "$target" "$status" >> "$tmp"
    mv "$tmp" "$JOURNAL_FILE" && chmod 600 "$JOURNAL_FILE"
}

journal_planned_targets() {
    local op target status
    [[ -f "$JOURNAL_FILE" ]] || return 0
    while IFS=$'\t' read -r op target status; do
        [[ -z "$op" || -z "$target" ]] && continue
        # Only reversible, on-filesystem operations are removed during
        # recovery: backup targets are pre-existing user files and
        # package installs are undone by ownership, not by path removal.
        case "$op" in
            deploy|service_link)
                if [[ "$status" == "planned" ]]; then
                    printf '%s\n' "$target"
                fi
                ;;
        esac
    done < "$JOURNAL_FILE"
}

journal_rows() {
    [[ -f "$JOURNAL_FILE" ]] || return 0
    cat "$JOURNAL_FILE"
}

# Validate every journal row. Refuse malformed, ambiguous or unsafe
# entries before any destructive operation.
journal_validate() {
    local op target status
    [[ -f "$JOURNAL_FILE" ]] || return 0
    local mode=""
    if declare -F state_get >/dev/null; then
        mode="$(state_get mode 2>/dev/null || echo copy)"
    fi
    local vflag=""
    [[ "$mode" == "symlink" ]] && vflag="allow-external-symlink"
    while IFS=$'\t' read -r op target status; do
        [[ -z "$op" && -z "$target" && -z "$status" ]] && continue
        case "$op" in
            backup|deploy|service_link|package) ;;
            *) echo "invalid journal op: $op" >&2; return 1 ;;
        esac
        case "$status" in
            planned|done) ;;
            *) echo "invalid journal status: $status" >&2; return 1 ;;
        esac
        case "$op" in
            service_link)
                if ! is_approved_service_link "$target"; then
                    echo "journal service_link not allowlisted: $target" >&2
                    return 1
                fi
                ;;
            package)
                if ! is_valid_package_name "$target"; then
                    echo "invalid journal package: $target" >&2
                    return 1
                fi
                ;;
            *)
                if ! validate_deploy_path "$target" "$vflag" >/dev/null 2>&1; then
                    echo "invalid journal target: $target" >&2
                    return 1
                fi
                ;;
        esac
    done < "$JOURNAL_FILE"
    return 0
}
