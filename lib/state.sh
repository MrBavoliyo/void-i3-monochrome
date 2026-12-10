#!/usr/bin/env bash
#==========================================================
#  Installation-state manifest (~/.local/state/void-i3-monochrome/manifest.tsv)
#  TSV: key<TAB>value; deployed rows: "deployed"<TAB>path<TAB>sha256
#==========================================================

state_ensure() {
    [[ -f "$STATE_FILE" ]] || return 0
}

state_get() {
    local key="$1"
    [[ -f "$STATE_FILE" ]] || return 1
    local line
    line="$(grep -F -m1 "$key""$(printf '\t')" "$STATE_FILE" 2>/dev/null)" || return 1
    [[ -n "$line" ]] || return 1
    printf '%s' "${line#*"$(printf '\t')"}"
}

state_set() {
    local key="$1" value="$2"
    local tmp
    tmp="$(mktemp "${STATE_FILE}.XXXXXX")"
    if [[ -f "$STATE_FILE" ]]; then
        grep -v -F "$key""$(printf '\t')" "$STATE_FILE" > "$tmp" 2>/dev/null || true
    else
        : > "$tmp"
    fi
    printf '%s\t%s\n' "$key" "$value" >> "$tmp"
    mv "$tmp" "$STATE_FILE"
    chmod 600 "$STATE_FILE"
}

state_deployed_list() {
    [[ -f "$STATE_FILE" ]] || return 0
    while IFS=$'\t' read -r key path hash; do
        [[ "$key" == "deployed" ]] || continue
        printf '%s\t%s\n' "$path" "$hash"
    done < "$STATE_FILE"
}

state_add_deployed() {
    local path="$1" hash="$2"
    local tmp
    tmp="$(mktemp "${STATE_FILE}.XXXXXX")"
    if [[ -f "$STATE_FILE" ]]; then
        grep -v -F $'deployed\t'"$path" "$STATE_FILE" > "$tmp" 2>/dev/null || true
    else
        : > "$tmp"
    fi
    printf 'deployed\t%s\t%s\n' "$path" "$hash" >> "$tmp"
    mv "$tmp" "$STATE_FILE"
    chmod 600 "$STATE_FILE"
}

state_remove_deployed() {
    local path="$1"
    [[ -f "$STATE_FILE" ]] || return 0
    local tmp
    tmp="$(mktemp "${STATE_FILE}.XXXXXX")"
    grep -v -F $'deployed\t'"$path" "$STATE_FILE" > "$tmp" 2>/dev/null || true
    mv "$tmp" "$STATE_FILE"
    chmod 600 "$STATE_FILE"
}

state_complete()    { [[ "$(state_get complete 2>/dev/null)" == "yes" ]]; }
state_mark_complete() { state_set complete yes; }
state_reset() {
    rm -f "$STATE_FILE"
}

hash_file() {
    sha256sum "$1" 2>/dev/null | cut -d' ' -f1
}
