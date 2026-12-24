#!/usr/bin/env bash
set -eu
export LC_ALL=C

config_dir=$(dirname "$(realpath -s "$0")")
eww=(eww --config "$config_dir")

wifi_device() {
    nmcli -t -f DEVICE,TYPE dev | awk -F: '$2 == "wifi" && !found { print $1; found=1 }'
}

snapshot() {
    local device radio rows='[]' error=''
    device=$(wifi_device)
    radio=$(nmcli radio wifi)
    if [[ -n "$device" && "$radio" == enabled ]]; then
        if rows=$(nmcli -t -e no -f IN-USE,SIGNAL,SECURITY,SSID dev wifi list ifname "$device" --rescan no); then
            # Keep the active AP first, then the strongest AP for each SSID.
            rows=$(jq -Rsc '
                split("\n") | map(select(length > 0) |
                  capture("^(?<active>[^:]*):(?<signal>[0-9]+):(?<security>[^:]*):(?<ssid>.*)$") |
                  select(.ssid != "") |
                  .active = (.active == "*") | .signal |= tonumber |
                  .secured = (.security != "--" and .security != "") |
                  .token = (.ssid | @base64)) |
                sort_by([(.active | not), -.signal]) |
                reduce .[] as $row ([]; if any(.[]; .ssid == $row.ssid) then . else . + [$row] end)
            ' <<< "$rows")
        else
            rows='[]'
            error='Could not read nearby networks'
        fi
    fi
    jq -cn --arg device "$device" --arg radio "$radio" --arg error "$error" --argjson rows "$rows" '
        {available: ($device != ""), enabled: ($radio == "enabled"), error: $error,
         current: ([$rows[] | select(.active)] | first // {ssid: "", signal: 0, secured: false}),
         nearby: [$rows[] | select(.active | not)]}'
}

update_panel() {
    "${eww[@]}" update "wifi_data=$(snapshot)" "$@"
}

saved_profile() {
    local ssid=$1 uuid type
    while IFS=: read -r uuid type; do
        [[ "$type" == 802-11-wireless ]] || continue
        if [[ "$(nmcli -e no -g 802-11-wireless.ssid con show uuid "$uuid")" == "$ssid" ]]; then
            printf '%s\n' "$uuid"
            return
        fi
    done < <(nmcli -t -f UUID,TYPE con show)
}

connect_network() {
    local token=$1 ssid profile password secured output
    # Only base64 is passed through an Eww shell command. Resolve it against
    # the current scan before using the SSID as a quoted nmcli argument.
    ssid=$(base64 -d <<< "$token") || return 1
    secured=$(snapshot | jq -r --arg token "$token" '.nearby[] | select(.token == $token) | .secured')
    [[ -n "$secured" ]] || { echo 'Network is no longer available. Rescan and try again.'; return 1; }
    profile=$(saved_profile "$ssid")
    if [[ -n "$profile" ]]; then
        nmcli --wait 30 con up uuid "$profile" ifname "$device"
    elif [[ "$secured" == true ]]; then
        password=$(rofi -dmenu -password -p "Wi-Fi password" -theme "$HOME/.config/rofi/config/askpass.rasi" < /dev/null) || return 0
        [[ -n "$password" ]] || return 0
        if ! output=$(nmcli --wait 30 dev wifi connect "$ssid" ifname "$device" password "$password" 2>&1); then
            # NetworkManager can leave a profile after a failed first connection.
            profile=$(saved_profile "$ssid")
            if [[ -n "$profile" ]]; then
                nmcli con delete uuid "$profile" >/dev/null 2>&1 || true
            fi
            printf '%s\n' "$output"
            return 1
        fi
    else
        nmcli --wait 30 dev wifi connect "$ssid" ifname "$device"
    fi
}

# shellcheck source=../eww_monitor.sh
source "$config_dir/../scripts/eww_monitor.sh"

case "${1:-toggle}" in
    snapshot) snapshot ;;
    toggle)
        IFS=$'\t' read -r monitor offset <<< "$(popup_placement)"
        "${eww[@]}" ping >/dev/null 2>&1 || "${eww[@]}" daemon
        if "${eww[@]}" active-windows | cut -d: -f1 | grep -Fxq wifi; then
            "${eww[@]}" close wifi
        else
            update_panel action_error=
            "${eww[@]}" open wifi --arg "output=$monitor" --arg "offset=$offset"
        fi
        ;;
    close) "${eww[@]}" close wifi ;;
    radio-on|radio-off|rescan|disconnect|connect)
        lock_dir="${XDG_CACHE_HOME:-$HOME/.cache}/waybar-wifi"
        umask 077
        mkdir -p "$lock_dir"
        exec 201>"$lock_dir/panel.lock"
        flock -n 201 || exit 0
        device=$(wifi_device)
        [[ -n "$device" ]] || { update_panel 'action_error=No Wi-Fi adapter available'; exit 1; }
        case "$1" in
            radio-on) message='Turning Wi-Fi on…'; command=(nmcli radio wifi on) ;;
            radio-off) message='Turning Wi-Fi off…'; command=(nmcli radio wifi off) ;;
            rescan) message='Scanning for networks…'; command=(nmcli --wait 15 dev wifi list ifname "$device" --rescan yes) ;;
            disconnect) message='Disconnecting…'; command=(nmcli --wait 15 dev disconnect "$device") ;;
            connect) message='Connecting…'; command=(connect_network "$2") ;;
        esac
        "${eww[@]}" update "busy=$message" action_error=
        trap '"${eww[@]}" update busy=' EXIT
        if output=$("${command[@]}" 2>&1); then
            update_panel action_error=
        else
            update_panel "action_error=${output##*Error: }"
        fi
        ;;
    *) exit 2 ;;
esac
