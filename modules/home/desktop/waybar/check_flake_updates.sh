#!/usr/bin/env bash
# Waybar polls the cached result. Only an expired cache or an explicit check
# runs the expensive update against a throwaway copy of the flake.

FLAKE_DIR="$HOME/dotfiles"
CHECK_INTERVAL=$((8 * 60 * 60))
CACHE_DIR="${XDG_CACHE_HOME:-$HOME/.cache}/waybar-flake"
OUTPUT_FILE="$CACHE_DIR/output.json"
STATE_FILE="$CACHE_DIR/notified"
PANEL="$(dirname "$(realpath -s "$0")")/../flake-updates/panel.sh"
EMPTY='{"inputs":[],"checked_at":0,"error":""}'

signal_waybar() {
    systemctl --user kill --kill-whom=main --signal=SIGRTMIN+8 waybar.service 2>/dev/null || true
}

read_cache() {
    local mtime
    mtime=$(stat -c %Y "$OUTPUT_FILE" 2>/dev/null) || mtime=0
    jq -ce --argjson mtime "$mtime" '
        if (.inputs | type) == "array" then .
        elif .class == "clean" then {inputs: [], checked_at: $mtime, error: ""}
        elif .class == "updates" or .class == "updates-nixpkgs" then
            {inputs: (.tooltip | split("\n") | map(select(length > 0))), checked_at: $mtime, error: ""}
        else empty end
    ' "$OUTPUT_FILE" 2>/dev/null || printf '%s\n' "$EMPTY"
}

cache_is_fresh() {
    jq -e --argjson now "$(date +%s)" --argjson ttl "$CHECK_INTERVAL" '
        ($now - (.failed_at // 0) < 60)
        or (.checked_at > 0 and (.error == "") and (.invalidated != true)
            and ($now - .checked_at < $ttl))
    ' <<< "$1" >/dev/null
}

write_cache() {
    local temp
    temp=$(mktemp "$CACHE_DIR/output.XXXXXX") || return
    if ! printf '%s\n' "$1" > "$temp" || ! mv -f "$temp" "$OUTPUT_FILE"; then
        rm -f "$temp"
        return 1
    fi
}

notify_updates() {
    local names count signature previous
    names=$(jq -r '.inputs[]' <<< "$1")
    count=$(jq '.inputs | length' <<< "$1")
    signature="$count-$names"
    previous=$(cat "$STATE_FILE" 2>/dev/null)
    if [ "$count" -eq 0 ]; then
        printf '%s\n' clean > "$STATE_FILE"
    elif [ "$signature" != "$previous" ]; then
        if jq -e '.inputs | index("nixpkgs") != null' <<< "$1" >/dev/null; then
            notify-send -u critical -i software-update-available "Flake Update Available" "Inputs: $names"
        else
            notify-send -u normal -i package-x-generic "Flake Update Available" "Inputs: $names"
        fi
        printf '%s\n' "$signature" > "$STATE_FILE"
    fi
}

updated_inputs() (
    local temp output
    temp=$(mktemp -d) || return
    trap 'rm -rf -- "$temp"' EXIT

    if command -v rsync >/dev/null 2>&1; then
        rsync -a --exclude '.git' "$FLAKE_DIR/" "$temp/" || return
    else
        cp -r "$FLAKE_DIR/." "$temp/" || return
    fi
    if ! output=$(cd "$temp" && nix flake update 2>&1); then
        printf '%s\n' "$output" >&2
        return 1
    fi
    awk -F"'" '/Updated input/ && NF >= 3 {print $2}' <<< "$output" |
        jq -Rn '[inputs | select(length > 0)] | unique'
)

sync_panel() {
    if [ -x "$PANEL" ]; then
        "$PANEL" sync "$1" || true
    fi
}

check_updates() (
    local current result inputs error=""
    mkdir -p "$CACHE_DIR" || return
    exec 200>"$CACHE_DIR/check.lock" || return
    # The running check publishes its own result, so other bars can return cache.
    flock -n 200 || return 0
    current=$(read_cache)
    if [ "$1" = automatic ] && cache_is_fresh "$current"; then
        return 0
    fi
    sync_panel true
    trap 'sync_panel false' EXIT

    if [ ! -d "$FLAKE_DIR" ]; then
        error="Flake directory not found"
    elif ! inputs=$(updated_inputs); then
        error="Flake update check failed"
    fi

    if [ -n "$error" ]; then
        result=$(jq -c --arg error "$error" --argjson now "$(date +%s)" \
            '. + {error: $error, failed_at: $now}' <<< "$current")
        write_cache "$result" || return
    else
        result=$(jq -nc --argjson inputs "$inputs" --argjson now "$(date +%s)" \
            '{inputs: $inputs, checked_at: $now, error: ""}')
        write_cache "$result" || return
        notify_updates "$result"
    fi
    signal_waybar
)

invalidate_cache() (
    local current
    mkdir -p "$CACHE_DIR" || return
    exec 200>"$CACHE_DIR/check.lock" || return
    flock 200 || return
    current=$(read_cache)
    write_cache "$(jq -c '.invalidated = true | del(.failed_at)' <<< "$current")"
)

render_waybar() {
    jq -c '
        (.inputs | length) as $count |
        {text: (if $count > 0 then ($count | tostring) elif .error != "" then "!" else "" end),
         tooltip: (if .error != "" then ([.error] + .inputs | join("\n"))
                   elif $count > 0 then (.inputs | join("\n"))
                   elif .checked_at > 0 then "System up to date" else "Update check pending" end),
         class: (if .error != "" then "critical"
                 elif (.inputs | index("nixpkgs")) != null then "updates-nixpkgs"
                 elif $count > 0 then "updates" else "clean" end)}
    ' <<< "$1"
}

case "${1:-waybar}" in
    cache) read_cache ;;
    check) check_updates manual ;;
    --refresh)
        invalidate_cache || exit
        signal_waybar
        ;;
    waybar)
        current=$(read_cache)
        if ! cache_is_fresh "$current"; then
            check_updates automatic
            current=$(read_cache)
        fi
        render_waybar "$current"
        ;;
    *) exit 2 ;;
esac
