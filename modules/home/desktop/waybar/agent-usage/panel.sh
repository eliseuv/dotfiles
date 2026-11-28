#!/usr/bin/env bash
set -eu

config_dir=$(dirname "$(realpath -s "$0")")
usage="$config_dir/../scripts/claude_usage.sh"
eww=(eww --config "$config_dir")

format_date() {
    local value=$1
    if [ -n "$value" ]; then
        if [[ $value =~ ^[0-9]+$ ]]; then
            value="@$value"
        fi
        date -d "$value" "+%a %H:%M" 2>/dev/null || true
    fi
}

panel_state() {
    local snapshot=$1 provider period reset updated next_at next_label=""
    for provider in claude codex; do
        updated=$(jq -r --arg p "$provider" '.[$p].updated_at // empty' <<< "$snapshot")
        snapshot=$(jq -c --arg p "$provider" --arg updated "$(format_date "$updated")" '
            .[$p] |= (. + {updated: $updated, error: (.error // "")})
        ' <<< "$snapshot")
        for period in session weekly; do
            reset=$(jq -r --arg p "$provider" --arg w "$period" '.[$p][$w].reset // empty' <<< "$snapshot")
            snapshot=$(jq -c --arg p "$provider" --arg w "$period" --arg reset "$(format_date "$reset")" '
                .[$p][$w] |= {percent: (.percent // -1), reset: $reset}
            ' <<< "$snapshot")
        done
    done
    next_at=$(jq -r '.next_at' <<< "$snapshot")
    if [ "$next_at" -gt "$(date +%s)" ]; then
        next_label="Next refresh $(format_date "$next_at")"
    fi
    jq -c --arg next "$next_label" '. + {next_label: $next}' <<< "$snapshot"
}

update_panel() {
    "${eww[@]}" update "usage_data=$(panel_state "$("$usage" cache)")" "$@"
}

# shellcheck source=../eww_monitor.sh
source "$config_dir/../scripts/eww_monitor.sh"

case "${1:-toggle}" in
    toggle)
        IFS=$'\t' read -r monitor offset <<< "$(popup_placement)"
        "${eww[@]}" ping >/dev/null 2>&1 || "${eww[@]}" daemon
        if "${eww[@]}" active-windows | cut -d: -f1 | grep -Fxq agent-usage; then
            "${eww[@]}" close agent-usage
        else
            update_panel
            "${eww[@]}" open agent-usage --arg "output=$monitor" --arg "offset=$offset"
        fi
        ;;
    refresh)
        lock_dir="${XDG_CACHE_HOME:-$HOME/.cache}/waybar-agent-usage"
        umask 077
        mkdir -p "$lock_dir"
        exec 201>"$lock_dir/panel.lock"
        flock -n 201 || exit 0
        "${eww[@]}" update refreshing=true
        trap '"${eww[@]}" update refreshing=false' EXIT
        if "$usage" refresh; then
            update_panel refresh_error=
            systemctl --user kill --kill-whom=main --signal=SIGRTMIN+9 waybar.service || true
        else
            update_panel 'refresh_error=Refresh failed'
        fi
        ;;
    close) "${eww[@]}" close agent-usage ;;
    *) exit 2 ;;
esac
