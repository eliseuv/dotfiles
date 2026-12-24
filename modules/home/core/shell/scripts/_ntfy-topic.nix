# Shell snippet shared by ntfy and ntfy-done. NTFY_TOPIC is only exported by
# interactive zsh, so services and scripts fall back to the secret itself.
{ lib, topicFile }:
''
  ${lib.optionalString (topicFile != null) ''
    if [ -z "$NTFY_TOPIC" ] && [ -r "${topicFile}" ]; then
      NTFY_TOPIC=$(<"${topicFile}")
    fi
  ''}
  if [ -z "$NTFY_TOPIC" ]; then
    echo "''${0##*/}: no topic: NTFY_TOPIC is unset and the ntfy/topic secret is not readable" >&2
    exit 1
  fi
''
