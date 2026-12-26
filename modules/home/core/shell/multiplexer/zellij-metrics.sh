# Render zjstatus markup. Only numbers and fixed labels reach the formatter.
metric() {
    local color=$1 value=$2
    if (( value >= $4 )); then
        color=red
    elif (( value >= $3 )); then
        color=amber
    fi
    # shellcheck disable=SC2016 # zjstatus resolves $night.
    printf '#[fg=$%s,bg=$night] %s %d%s ' "$color" "$5" "$value" "$6"
}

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
if [[ -n $cpu ]]; then
    metric cyan "$cpu" 75 90 '' '%'
fi

memory=0
available=
while read -r key value _; do
    case $key in
        MemTotal:) memory=$value ;;
        MemAvailable:) available=$value; break ;;
    esac
done < /proc/meminfo
if (( memory > 0 )) && [[ -n $available ]]; then
    metric violet "$((100 * (memory - available) / memory))" 75 90 '' '%'
fi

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
    metric orange "$(((hottest + 500) / 1000))" 75 85 '󰔏' '°C'
fi
