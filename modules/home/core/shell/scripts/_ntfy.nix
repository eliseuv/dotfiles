{
  pkgs,
  lib,
  topicFile,
}:
pkgs.writeShellScriptBin "ntfy" ''
  ${import ./_ntfy-topic.nix { inherit lib topicFile; }}
  BODY="$1"

  ${lib.getExe pkgs.curl} --fail \
  -H "Title: $(whoami)@$HOSTNAME" \
  -H "Tags: zap" \
  -d "$BODY" \
  ntfy.sh/"$NTFY_TOPIC";
''
