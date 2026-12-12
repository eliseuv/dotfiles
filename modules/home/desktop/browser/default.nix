# Browsers other than Firefox (firefox/), which is the default one.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  # Reads and edits Brave's session files; agents use it through the snss skill.
  snss = pkgs.writers.writePython3Bin "snss" {
    flakeIgnore = [ "E501" ];
  } (builtins.readFile ./snss/snss.py);
in
{

  config = lib.mkIf config.my.desktop.enable {

    home.packages = with pkgs; [
      # PATCH(brave-fullscreen-video-washout): Chromium keeps only the last
      # --disable-features, so this repeats the nixpkgs wrapper's own list
      # (make-brave.nix) — recheck it when that list changes.
      (
        if config.my.desktop.hyprland.enable then
          brave.override {
            commandLineArgs = "--disable-features=OutdatedBuildDetector,UseChromeOSDirectVideoDecoder,WaylandWpColorManagerV1";
          }
        else
          brave
      )
      (import ./_wheatley-dashboard.nix { inherit pkgs; })
      snss
    ];

    my.home.agentSkills.snss = ./snss/skills/snss;

    programs.chromium = {
      enable = true;
      extensions = [
        { id = "ddkjiahejlhfcafbddmgiahcphecmpfh"; } # uBlock Origin Lite
        { id = "pkehgijcmpdhfbdbbnkijodmdjhbjlgp"; } # Privacy Badger
        { id = "mlomiejdfkolichcflejclcbmpeaniij"; } # Ghostery
      ];
      # Chromium's native-Wayland Ozone backend hard-disables Vulkan
      # (ui/ozone/platform/wayland/gpu/wayland_surface_factory.cc), which takes
      # WebGPU down with it. Force X11 (via XWayland) so Vulkan/WebGPU work.
      commandLineArgs = [ "--ozone-platform=x11" ];
    };

    # Default browser
    my.home.defaultApps = lib.genAttrs [
      "x-scheme-handler/http"
      "x-scheme-handler/https"
      "x-scheme-handler/chrome"
      "text/html"
      "application/x-extension-htm"
      "application/x-extension-html"
      "application/x-extension-shtml"
      "application/xhtml+xml"
      "application/x-extension-xhtml"
      "application/x-extension-xht"
    ] (_: [ "firefox.desktop" ]);

  };

}
