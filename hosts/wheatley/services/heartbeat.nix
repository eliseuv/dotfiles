# Dead man's switch: pings healthchecks.io every minute, which alerts from
# outside the apartment once the pings stop. It says only that wheatley is up
# and online, so it covers crashes, power cuts and internet outages, not the
# state of any service.
#
# The check itself (period 1 minute, grace 5 minutes) and who it notifies are
# set on healthchecks.io.
{
  config,
  lib,
  pkgs,
  ...
}:
{

  sops.secrets."healthchecks/wheatley-ping-url" = { };
  # A curl config, as anyone with the URL can fake a ping and arguments are
  # visible to every user.
  sops.templates."heartbeat.curlrc".content = ''
    url = "${config.sops.placeholder."healthchecks/wheatley-ping-url"}"
  '';

  systemd.services.heartbeat = {
    description = "Tell healthchecks.io that wheatley is up";
    serviceConfig = {
      Type = "oneshot";
      DynamicUser = true;
      LoadCredential = "curlrc:${config.sops.templates."heartbeat.curlrc".path}";
      ExecStart = "${lib.getExe pkgs.curl} --config %d/curlrc --fail --silent --show-error --output /dev/null --max-time 10 --retry 2";
      # Keeps a start and a finish line per minute out of the journal, but
      # not curl's errors.
      LogLevelMax = "notice";
      SyslogLevel = "err";
    };
  };

  systemd.timers.heartbeat = {
    description = "Ping healthchecks.io every minute";
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnCalendar = "minutely";
      AccuracySec = "5s";
    };
  };

}
