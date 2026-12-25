# Command line for the passwordless SFTPGo share of the NAS drive
# (hosts/wheatley/services/drive.nix). The share's ID is all it takes to get
# in, so it is a secret: it stays out of the store and curl's arguments.
{
  pkgs,
  lib,
  shareFile,
}:
pkgs.writeShellApplication {
  name = "drive";
  runtimeInputs = with pkgs; [
    coreutils
    curl
    findutils
    jq
  ];
  text = ''
    usage() {
      cat <<'USAGE'
    Usage: drive put [-f] <path>...        upload files or directories to the top of the drive
           drive get [-f] <path> [<dest>]  download a file, here by default
           drive ls [<directory>]          list a directory
           drive link                      print the address to open in a browser

      -f    replace files that already exist; a directory is merged into the one
            on the drive, whose other files stay
    USAGE
    }

    die() {
      echo "drive: $*" >&2
      exit 1
    }

    encode() {
      jq -rn --arg text "$1" '$text | @uri'
    }

    # The share's address goes through a config file, as arguments are visible
    # to every user on the machine.
    request() {
      local path=$1
      shift
      curl --silent --show-error --fail --connect-timeout 5 "$@" \
        --config <(printf 'url = "%s/api/v2/shares/%s%s"\n' "$server" "$share" "$path")
    }

    list() {
      request "/dirs?path=$(encode "$1")"
    }

    # upload <file> <path on the drive>
    upload() {
      request "/$(encode "$2")?mkdir_parents=true" --request POST --upload-file "$1" --output /dev/null \
        --header "X-SFTPGO-MTIME: $(($(stat -L -c %Y -- "$1") * 1000))" ||
        die "failed to upload $1"
      echo "$2"
    }

    share=''${DRIVE_SHARE:-}
    share_files=(${lib.optionalString (shareFile != null) (lib.escapeShellArg shareFile)} "''${XDG_CONFIG_HOME:-$HOME/.config}/drive/share")
    for file in "''${share_files[@]}"; do
      if [[ -z $share && -r $file ]]; then
        share=$(<"$file")
      fi
    done

    command=''${1:-}
    [[ $# -eq 0 ]] || shift
    case $command in
      put | get | ls | link) ;;
      -h | --help | help) usage; exit 0 ;;
      *) usage >&2; exit 1 ;;
    esac

    force=
    if [[ ''${1:-} == -f ]]; then
      force=1
      shift
    fi

    [[ -n $share ]] || die "no share ID; put it in ~/.config/drive/share"
    [[ $share =~ ^[A-Za-z0-9_-]+$ ]] || die "the share ID should be only the ID, not the whole link"

    # The short name resolves over the tailnet, the other one on the LAN.
    server=''${DRIVE_SERVER:-}
    if [[ -z $server ]]; then
      for host in wheatley wheatley.local; do
        if curl --silent --fail --output /dev/null --connect-timeout 3 --max-time 5 "http://$host:8081/healthz"; then
          server=http://$host:8081
          break
        fi
      done
      [[ -n $server ]] || die "can't reach wheatley; is Tailscale up?"
    fi

    case $command in
      put)
        [[ $# -gt 0 ]] || { usage >&2; exit 1; }
        for file in "$@"; do
          [[ -f $file || -d $file ]] || die "not a file or directory: $file"
          [[ -r $file ]] || die "can't read: $file"
        done
        for file in "$@"; do
          # Resolved so that `.` and `..` have a name, but symlinks keep theirs.
          name=$(basename -- "$(realpath -s -- "$file")")
          [[ $name != / ]] || die "can't upload /"
          # Asked again for each file: two of them may share a name. SFTPGo
          # itself replaces files without asking.
          existing=$(list /) || die "can't list the drive"
          if jq -e --arg name "$name" 'any(.[]; .name == $name)' <<<"$existing" >/dev/null && [[ -z $force ]]; then
            die "$name is already on the drive (-f replaces it)"
          fi
          if [[ -f $file ]]; then
            upload "$file" "$name"
            continue
          fi
          # Listed in full first, so an unreadable directory stops it early.
          listing=$(mktemp)
          trap 'rm -f -- "$listing"' EXIT
          find "$file/" -type f -printf '%P\0' >"$listing" || die "can't read all of $file"
          while IFS= read -r -d "" inner <&3; do
            upload "$file/$inner" "$name/$inner"
          done 3<"$listing"
          skipped=$(find "$file/" \( -type d -empty -o ! -type d ! -type f \) -printf x | wc -c)
          [[ $skipped -eq 0 ]] || echo "drive: skipped $skipped empty directories, symlinks or special files in $file" >&2
          rm -f -- "$listing"
        done
        ;;
      get)
        [[ $# -eq 1 || $# -eq 2 ]] || { usage >&2; exit 1; }
        destination=''${2:-.}
        [[ ! -d $destination ]] || destination=$destination/$(basename -- "$1")
        [[ -n $force || ! -e $destination ]] || die "$destination already exists (-f replaces it)"
        # Beside the destination, so a failed download never leaves half a file.
        partial=$(mktemp -- "$destination.XXXXXX")
        trap 'rm -f -- "$partial"' EXIT
        request "/files?path=$(encode "$1")" --remote-time --output "$partial" || die "failed to download $1"
        chmod "$(printf '%o' $((0666 & ~$(umask))))" -- "$partial"
        mv -fT -- "$partial" "$destination"
        echo "$destination"
        ;;
      ls)
        [[ $# -le 1 ]] || { usage >&2; exit 1; }
        contents=$(list "''${1:-/}") || die "can't list ''${1:-/}"
        # Go's file mode marks a directory with its top bit.
        jq -r 'sort_by(.name)[] | if .mode >= 2147483648 then .name + "/" else .name end' <<<"$contents"
        ;;
      link)
        echo "$server/web/client/pubshares/$share/browse"
        ;;
    esac
  '';
}
