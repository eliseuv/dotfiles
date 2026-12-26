# Which multiplexer `mux-attach` attaches to. SSH logins never attach on
# their own: whatever opens the connection for a session (the rofi Homelab
# menu, `ssh -t <host> mux-attach`) asks for it. Chosen here rather than per
# host, so declared here and not in the shared layer; a host's home.nix can
# still override it.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  attachCommand = {
    tmux = "${lib.getExe pkgs.tmux} new-session -A -s";
    zellij = "${lib.getExe pkgs.zellij} attach --create";
    herdr = "${lib.getExe config.programs.herdr.package} --session";
  };
in
{

  options.my.home.multiplexer = lib.mkOption {
    type = lib.types.nullOr (
      lib.types.enum [
        "tmux"
        "zellij"
        "herdr"
      ]
    );
    default = "zellij";
    description = "Multiplexer `mux-attach` attaches to; null for none.";
  };

  config = lib.mkIf (config.my.home.multiplexer != null) {
    home.packages = [
      (pkgs.writeShellScriptBin "mux-attach" ''
        session=local
        if [[ -n "$SSH_CONNECTION" ]]; then
          session=ssh
        elif [[ "$1" == --dashboard ]]; then
          session=dashboard
        fi
        exec ${attachCommand.${config.my.home.multiplexer}} "$session"
      '')
    ];
    # The only multiplexer alias: it follows the choice above
    home.shellAliases.t = "mux-attach";
  };

}
