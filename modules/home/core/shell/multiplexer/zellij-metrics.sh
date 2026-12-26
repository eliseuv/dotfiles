# Edit these rows to select metrics in display order.
show_metrics() {
    #      reader            icon unit  color   warn critical
    metric read_cpu          ''  '%'   cyan    75   90
    metric read_memory       ''  '%'   violet  75   90
    metric read_temperature  '󰔏'  '°C'  orange  75   85
    : # An empty list is valid.
}

# Readers print one integer or nothing when the reading is unavailable.
read_cpu() {
    local user nice system idle wait irq softirq steal busy total uptime now
    local sample cpu last previous_busy previous_total
    # Tabs poll independently. Share the last sample and reuse the percentage
    # for near-simultaneous polls. Guest time is already counted in user/nice.
    read -r _ user nice system idle wait irq softirq steal _ < /proc/stat
    busy=$((user + nice + system + irq + softirq + steal))
    total=$((busy + idle + wait))
    read -r uptime _ < /proc/uptime
    now=${uptime%.*}
    sample=${XDG_RUNTIME_DIR:-/run/user/$UID}/zellij-cpu
    cpu=
    last=-1
    if [[ -r $sample ]] && read -r last previous_busy previous_total cpu < "$sample"; then
        if (( now > last && total > previous_total )); then
            cpu=$((100 * (busy - previous_busy) / (total - previous_total)))
        fi
    fi
    if [[ -d ${sample%/*} ]] && (( now != last )); then
        printf '%d %d %d %s\n' "$now" "$busy" "$total" "$cpu" > "$sample.$$"
        mv -f "$sample.$$" "$sample"
    fi
    printf '%s' "$cpu"
}

read_memory() {
    local memory available key value
    memory=0
    available=
    while read -r key value _; do
        case $key in
            MemTotal:) memory=$value ;;
            MemAvailable:) available=$value; break ;;
        esac
    done < /proc/meminfo
    if (( memory > 0 )) && [[ -n $available ]]; then
        printf '%d' "$((100 * (memory - available) / memory))"
    fi
}

read_temperature() {
    local hottest device label input temp
    # Ignore unrelated hwmon devices such as NVMe drives and GPUs.
    hottest=0
    for device in /sys/class/hwmon/hwmon*; do
        [[ -r $device/name ]] || continue
        case $(< "$device/name") in
            coretemp|k10temp|zenpower|cpu_thermal) ;;
            *) continue ;;
        esac
        for label in "$device"/temp*_label; do
            [[ -r $label ]] || continue
            case $(< "$label") in
                'Package id '*|Tctl|Tdie) ;;
                *) continue ;;
            esac
            input=${label%_label}_input
            [[ -r $input ]] || continue
            read -r temp < "$input" || continue
            if [[ $temp =~ ^[0-9]+$ ]] && (( temp > hottest )); then
                hottest=$temp
            fi
        done
    done
    if (( hottest > 0 )); then
        printf '%d' "$(((hottest + 500) / 1000))"
    fi
}

metric() {
    local reader=$1 icon=$2 unit=$3 color=$4 warning=$5 critical=$6 value
    value=$("$reader") || return 0
    [[ $value =~ ^-?[0-9]+$ ]] || return 0
    if (( value >= critical )); then
        color=red
    elif (( value >= warning )); then
        color=amber
    fi
    # shellcheck disable=SC2016 # zjstatus resolves $night.
    printf '#[fg=$%s,bg=$night] %s %d%s ' "$color" "$icon" "$value" "$unit"
    rendered=true
}

rendered=false
show_metrics
if "$rendered"; then
    printf '%s' "$1"
fi
