# evf's working agreement for every coding agent, written to each one's global
# instructions so no rule reaches only one of them. The work-tracking part is
# kept in the same file, after a marker, and cut where aven is not enabled.
{ config, lib, ... }:
let
  marker = "<!-- work-tracking: everything below is dropped where aven is not enabled -->";
  parts = lib.splitString "${marker}\n" (builtins.readFile ./working-agreement.md);
  agreement =
    assert lib.assertMsg (lib.length parts == 2) "working-agreement.md must contain the work-tracking marker exactly once";
    if config.programs.aven.enable then lib.concatStrings parts else lib.head parts;
in
{

  config = lib.mkIf (config.home.username == "evf") {
    programs.claude-code.context = agreement;
    programs.codex.context = agreement;
  };

}
