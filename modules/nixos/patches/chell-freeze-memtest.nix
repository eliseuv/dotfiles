{
  config,
  lib,
  ...
}:
let
  id = "chell-freeze-memtest";
in
{

  config = lib.mkIf (config.my.host.name == "chell" && config.boot.loader.systemd-boot.enable) {

    # A boot menu entry rather than a USB stick, so the test can run on the
    # machine as it is, whenever it can be left alone.
    boot.loader.systemd-boot.memtest86.enable = true;

    my.patches.${id} = {
      description = ''
        Adds memtest86+ to chell's systemd-boot menu, to test its RAM while
        the cause of its hard freezes is unknown. A diagnostic, not a fix:
        no upstream defect is known.
      '';
      upstream = [ ];
      removeWhen = ''
        memtest86+ has completed at least one full pass on chell, and the
        freezes are explained or have stopped (no boot in
        `journalctl --list-boots` ends without a shutdown during heavy builds).
      '';
      added = "2026-12-14";
      status = {
        checked = "2026-12-14";
        note = ''
          On 2026-12-14 chell froze with no log during two large home builds
          (14:26, 15:47), on two generations with the same kernel, then froze
          about 4 s into two boots in a row and booted normally a few minutes
          later. No out-of-memory, lockup or machine-check messages were logged.
          memtest86+ not run yet.
        '';
      };
    };

  };

}
