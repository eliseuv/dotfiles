{
  config,
  lib,
  pkgs,
  ...
}:
{

  config = lib.mkIf config.my.home.development.enable {

    home.packages = with pkgs; [

      # godoc, goimports, etc.
      gotools

      # Formatter
      gofumpt

      # Modify struct field tags
      gomodifytags
      # Method stubs for interfaces
      impl

      # Debugger
      delve

    ];

    programs.go = {
      enable = true;
      env = {
        GOPATH = "${config.home.homeDirectory}/.go";
      };
      telemetry.mode = "off";
    };

  };

}
