#!/usr/bin/env bash
#==========================================================
#  Write-ahead transaction journal (schema v2).
#  Header: journal\tv2
#  Rows: <op>\t<target>\t<status>\t<existed_before>\t<original_type>\t<original_target>\t<backup_path>
#  op: backup | deploy | service_link | package | verify
#  status: planned | done
#  existed_before: yes | no | unknown   (did the path exist before this op?)
#  original_type: file | dir | symlink | absent | unknown
#  original_target: readlink result if original was a symlink, else empty
#  backup_path: path to the backup snapshot, else empty
#  The journal is persisted atomically (temp file + rename) with
#  restrictive permissions. It records the intended operation and
#  enough information to reverse it *before* the operation runs.
#==========================================================

JOURNAL_SCHEMA="v2"

# Initialize a fresh journal with schema header.
journal_init() {
    local dir
    dir="$(dirname -- "$JOURNAL_FILE")"
    mkdir -p "$dir"
    : > "$JOURNAL_FILE"
    chmod 600 "$JOURNAL_FILE"
    printf 'journal\t%s\n' "$JOURNAL_SCHEMA" >> "$JOURNAL_FILE"
    chmod 600 "$JOURNAL_FILE"
}

# Add a journal row. Fields: op target status [existed_before] [original_type] [original_target] [backup_path]
journal_add() {
    local op="$1" target="$2" status="$3"
    local existed_before="${4:-unknown}"
    local original_type="${5:-unknown}"
    local original_target="${6:-}"
    local backup_path="${7:-}"
    local tmp
    tmp="$(mktemp "${JOURNAL_FILE}.XXXXXX")" || return 1
    cat "$JOURNAL_FILE" > "$tmp" 2>/dev/null || : > "$tmp"
    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
        "$op" "$target" "$status" "$existed_before" "$original_type" "$original_target" "$backup_path" >> "$tmp"
    mv "$tmp" "$JOURNAL_FILE" && chmod 600 "$JOURNAL_FILE"
}

# Update the status of the most recent row matching op+target to the new status.
journal_mark_done() {
    local op="$1" target="$2"
    [[ -f "$JOURNAL_FILE" ]] || return 0
    local tmp
    tmp="$(mktemp "${JOURNAL_FILE}.XXXXXX")" || return 1
    local found=0
    # All loop variables must be local: a non-local `t` here clobbered the
    # caller's target variable (backup rows were written with an empty target).
    local o t s eb ot otarg bp
    while IFS=$'\t' read -r o t s eb ot otarg bp; do
        if [[ "$o" == "journal" ]]; then
            # Pass the schema header through untouched (do not pad it
            # with empty trailing fields).
            printf '%s\t%s\n' "$o" "$t" >> "$tmp"
            continue
        fi
        if [[ "$o" == "$op" && "$t" == "$target" && "$s" == "planned" && $found -eq 0 ]]; then
            printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$o" "$t" "done" "$eb" "$ot" "$otarg" "$bp" >> "$tmp"
            found=1
        else
            printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$o" "$t" "$s" "$eb" "$ot" "$otarg" "$bp" >> "$tmp"
        fi
    done < "$JOURNAL_FILE"
    mv "$tmp" "$JOURNAL_FILE" && chmod 600 "$JOURNAL_FILE"
    return 0
}

# Return planned deploy/service_link targets (target column only).
journal_planned_targets() {
    local op target status rest
    [[ -f "$JOURNAL_FILE" ]] || return 0
    while IFS=$'\t' read -r op target status rest; do
        [[ -z "$op" || -z "$target" ]] && continue
        case "$op" in
            deploy|service_link)
                if [[ "$status" == "planned" ]]; then
                    printf '%s\n' "$target"
                fi
                ;;
        esac
    done < "$JOURNAL_FILE"
}

# Return all journal rows (for debugging / inspection).
journal_rows() {
    [[ -f "$JOURNAL_FILE" ]] || return 0
    cat "$JOURNAL_FILE"
}

# Record the original state of a target before it is modified.
# Returns: existed_before original_type original_target (tab-separated on stdout)
journal_capture_original_state() {
    local target="$1"
    local existed="no" otype="absent" otarget=""
    if [[ -L "$target" ]]; then
        existed="yes"
        otype="symlink"
        otarget="$(readlink -- "$target" 2>/dev/null || true)"
    elif [[ -e "$target" ]]; then
        existed="yes"
        if [[ -d "$target" ]]; then
            otype="dir"
        elif [[ -f "$target" ]]; then
            otype="file"
        else
            otype="other"
        fi
    fi
    printf '%s\t%s\t%s\n' "$existed" "$otype" "$otarget"
}

# Validate every journal row. Refuse malformed, ambiguous or unsafe
# entries before any destructive operation. A missing journal file is
# treated as invalid when recovery is expected (caller checks existence).
journal_validate() {
    [[ -f "$JOURNAL_FILE" ]] || { echo "journal missing: $JOURNAL_FILE" >&2; return 1; }
    [[ -r "$JOURNAL_FILE" ]] || { echo "journal not readable: $JOURNAL_FILE" >&2; return 1; }

    local op target status existed otype otarget bp
    local seen_header=0
    local mode=""
    if declare -F state_get >/dev/null; then
        mode="$(state_get mode 2>/dev/null || echo copy)"
    fi
    local vflag=""
    [[ "$mode" == "symlink" ]] && vflag="allow-external-symlink"

    while IFS=$'\t' read -r op target status existed otype otarget bp; do
        [[ -z "$op" && -z "$target" && -z "$status" ]] && continue
        # Schema header line
        if [[ "$op" == "journal" && "$target" == "v2" ]]; then
            seen_header=1
            continue
        fi
        if [[ $seen_header -eq 0 ]]; then
            echo "journal missing schema header" >&2; return 1
        fi
        case "$op" in
            backup|deploy|service_link|package|verify) ;;
            *) echo "invalid journal op: $op" >&2; return 1 ;;
        esac
        case "$status" in
            planned|done) ;;
            *) echo "invalid journal status: $status" >&2; return 1 ;;
        esac
        case "$existed" in
            yes|no|unknown) ;;
            *) echo "invalid existed_before: $existed" >&2; return 1 ;;
        esac
        case "$otype" in
            file|dir|symlink|absent|other|unknown) ;;
            *) echo "invalid original_type: $otype" >&2; return 1 ;;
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
