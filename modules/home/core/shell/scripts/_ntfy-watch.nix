# Runs as a transient user unit: with linger it outlives the shell, agent
# session and login that started it, though not a reboot.
{ pkgs, ntfy }:
pkgs.writeShellApplication {
  name = "ntfy-watch";
  runtimeInputs = with pkgs; [
    coreutils
    systemd
  ];
  text = ''
    usage() {
      cat <<'USAGE'
    Usage: ntfy-watch pid [options] <pid>
           ntfy-watch until [options] <predicate>

    Notify through ntfy, from the background, when a process exits or when a
    bash predicate exits 0.

      -m, --message TEXT    notification text
      -i, --interval TIME   time between checks (default 30s)
      -t, --timeout TIME    give up, and say so, after this long (default 24h)

    TIME is seconds or a number with s, m, h or d.
    USAGE
    }

    die() {
      echo "ntfy-watch: $*" >&2
      exit 1
    }

    seconds() {
      [[ $1 =~ ^([1-9][0-9]*)([smhd]?)$ ]] || die "invalid time: $1"
      case ''${BASH_REMATCH[2]} in
        m) echo $((BASH_REMATCH[1] * 60)) ;;
        h) echo $((BASH_REMATCH[1] * 3600)) ;;
        d) echo $((BASH_REMATCH[1] * 86400)) ;;
        *) echo "''${BASH_REMATCH[1]}" ;;
      esac
    }

    # Tells a process from a later one that reuses its pid. The command name
    # before it may hold spaces and parentheses.
    start_time() {
      local stat fields
      stat=$(cat "/proc/$1/stat" 2>/dev/null) || return 1
      read -ra fields <<<"''${stat##*) }"
      # An unreaped zombie has finished
      [[ ''${fields[0]} != Z ]] || return 1
      echo "''${fields[19]}"
    }

    # 0: met, 126 or 127: the predicate can't run, anything else: not yet
    check() {
      if [[ $mode == pid ]]; then
        [[ $(start_time "$target") != "$started" ]]
      else
        timeout 60 bash -c "$target" </dev/null
      fi
    }

    # The machine may be offline when the moment comes
    send() {
      echo "$1"
      until ${ntfy}/bin/ntfy "$1"; do
        sleep 60
      done
      exit 0
    }

    watch() {
      local broken=0 status
      while true; do
        status=0
        check || status=$?
        case $status in
          0) send "$message" ;;
          126 | 127)
            broken=$((broken + 1))
            ((broken < 3)) || send "Watch failed, its predicate can't run: $message"
            ;;
          *) broken=0 ;;
        esac
        ((SECONDS < timeout)) || send "Gave up waiting: $message"
        sleep "$interval"
      done
    }

    mode=''${1:-}
    case $mode in
      pid | until) shift ;;
      _watch)
        mode=$2 target=$3 started=$4 message=$5 interval=$6 timeout=$7
        watch
        ;;
      -h | --help)
        usage
        exit 0
        ;;
      *)
        usage >&2
        exit 1
        ;;
    esac

    message="" interval=30 timeout=86400 started=""
    while (($# > 1)); do
      case $1 in
        -m | --message) message=$2 ;;
        -i | --interval) interval=$(seconds "$2") ;;
        -t | --timeout) timeout=$(seconds "$2") ;;
        *) break ;;
      esac
      shift 2
    done
    [[ ''${1:-} != -- ]] || shift
    (($# == 1)) || die "expected one $([[ $mode == pid ]] && echo pid || echo "predicate, quoted as a single argument")"
    target=$1

    if [[ $mode == pid ]]; then
      [[ $target =~ ^[1-9][0-9]*$ ]] || die "invalid pid: $target"
      started=$(start_time "$target") || die "no running process $target"
      message=''${message:-Finished: $(cat "/proc/$target/comm")}
    else
      message=''${message:-Condition met: $target}
      # Now, while there is someone to read the error
      bash -n -c "$target" || die "the predicate is not valid bash"
      status=0
      check || status=$?
      case $status in
        0) die "already true, nothing to watch" ;;
        126 | 127) die "the predicate can't run (exit $status)" ;;
      esac
    fi

    unit=ntfy-watch-$(date +%Y%m%d-%H%M%S)-$$
    systemd-run --user --quiet --collect --same-dir --expand-environment=no \
      --unit="$unit" --description="ntfy-watch: ''${message//$'\n'/ }" \
      --setenv=PATH="$PATH" \
      "$(readlink -f "$0")" _watch "$mode" "$target" "$started" "$message" "$interval" "$timeout"

    echo "Watching as $unit"
    echo "Log:  journalctl --user -u $unit"
    echo "Stop: systemctl --user stop $unit"
  '';
}
