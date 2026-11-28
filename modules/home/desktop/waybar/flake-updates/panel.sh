#!/usr/bin/env bash
set -eu

config_dir=$(dirname "$(realpath -s "$0")")
scripts="$config_dir/../scripts"
checker="$scripts/check_flake_updates.sh"
eww=(eww --config "$config_dir")

# shellcheck source=../eww_monitor.sh
source "$scripts/eww_monitor.sh"

update_panel() {
    local snapshot timestamp label=""
    snapshot=$("$checker" cache)
    timestamp=$(jq -r '.checked_at' <<< "$snapshot")
    if [ "$timestamp" -gt 0 ]; then
        label=$(date -d "@$timestamp" "+%a %d %b, %H:%M")
    fi
    snapshot=$(jq -c --arg label "$label" '
        (.inputs | map({name: ., highlight: test("(^|/)nixpkgs(-[^/]+)?$")})) as $rows
        | . + {
            checked_label: $label,
            count: ($rows | length),
            invalidated: (.invalidated // false),
            rows: ($rows | map(select(.highlight)) + map(select(.highlight | not)))
        }
    ' <<< "$snapshot")
    "${eww[@]}" update "update_data=$snapshot" "$@"
}

case "${1:-toggle}" in
    toggle)
        IFS=$'\t' read -r monitor offset <<< "$(popup_placement)"
        "${eww[@]}" ping >/dev/null 2>&1 || "${eww[@]}" daemon
        if "${eww[@]}" active-windows | cut -d: -f1 | grep -Fxq flake-updates; then
            "${eww[@]}" close flake-updates
        else
            update_panel
            "${eww[@]}" open flake-updates --arg "output=$monitor" --arg "offset=$offset"
        fi
        ;;
    request-check)
        "${eww[@]}" update launch_error=
        if ! systemd-run --user --collect --unit=waybar-flake-check -- "$0" check; then
            "${eww[@]}" update 'launch_error=Could not start the update check'
        fi
        ;;
    check)
        if ! "$checker" check; then
            "${eww[@]}" update 'launch_error=Could not save the update check result'
        fi
        ;;
    sync)
        if "${eww[@]}" ping >/dev/null 2>&1; then
            update_panel "checking=$2"
        fi
        ;;
    upgrade)
        if ! systemd-run --user --scope --collect -- "${TERMINAL:-ghostty}" -e "$scripts/flake_upgrade.sh"; then
            "${eww[@]}" update 'launch_error=Could not open the upgrade terminal'
        fi
        ;;
    close) "${eww[@]}" close flake-updates ;;
    *) exit 2 ;;
esac
