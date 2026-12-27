# Daily restic snapshots of Home Assistant to the NAS, encrypted, as they hold
# its tokens.
#
# Home Assistant keeps running: its settings files are replaced atomically,
# and the database is copied by SQLite itself, whose own files could be caught
# mid-write. Stopping it instead would leave it down whenever the NAS hangs.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  stateDir = config.services.home-assistant.configDir;
  database = "home-assistant_v2.db";
  # In the backup unit's cache directory: local, and root's only.
  snapshotDir = "/var/cache/restic-backups-home-assistant/snapshot";
in
{

  sops.secrets."home-assistant/restic-password" = { };

  services.restic.backups.home-assistant = {
    repository = "/mnt/drive/home-assistant";
    initialize = true;
    passwordFile = config.sops.secrets."home-assistant/restic-password".path;
    paths = [
      stateDir
      snapshotDir
    ];
    # The live database, its -wal and -shm; and logs.
    exclude = [
      "${stateDir}/${database}*"
      "${stateDir}/*.log*"
    ];
    timerConfig = {
      OnCalendar = "04:30"; # Minecraft's is at 04:00.
      Persistent = true;
    };
    pruneOpts = [
      "--keep-daily 7"
      "--keep-weekly 4"
      "--keep-monthly 6"
    ];
    backupPrepareCommand = ''
      set -e
      rm -rf ${snapshotDir}
      mkdir -p ${snapshotDir}
      if [ -e ${stateDir}/${database} ]; then
        ${lib.getExe pkgs.sqlite} -cmd '.timeout 60000' ${stateDir}/${database} \
          "VACUUM INTO '${snapshotDir}/${database}'"
      fi
    '';
    backupCleanupCommand = "rm -rf ${snapshotDir}";
  };

  # As for Minecraft: never back up into the bare mountpoint if the NAS is
  # down.
  systemd.services.restic-backups-home-assistant.unitConfig.RequiresMountsFor = "/mnt/drive";

}
