{
  pkgs,
  lib,
  topicFile,
}:
pkgs.writeShellScriptBin "ntfy-done" ''
  ${import ./_ntfy-topic.nix { inherit lib topicFile; }}
  PID="$1"
  COMM=$(</proc/"$PID"/comm)

  while [ -d "/proc/$PID" ]
    do sleep 60
  done

  ${lib.getExe pkgs.curl} \
  -H "Title: $(whoami)@$HOSTNAME" \
  -H "Tags: checkered_flag" \
  -d "Finished: $COMM" \
  ntfy.sh/"$NTFY_TOPIC";
''
