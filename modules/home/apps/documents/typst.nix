{
  config,
  lib,
  pkgs,
  ...
}:
{

  config = lib.mkIf config.my.home.apps.enable {

    home.packages = with pkgs; [

      typst

      # Formatter
      typstyle
      prettypst

      # Packager manager
      utpm

    ];

  };

}
