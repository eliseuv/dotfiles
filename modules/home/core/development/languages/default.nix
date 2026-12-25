# The core languages the system provides: Nix, shell, Markdown, Rust, C/C++,
# Haskell, Python and Julia. Those needing no more than a package or two are
# here, the rest have a module each. Any other language comes from its
# project's flake (templates in ~/Projects/templates).
{
  config,
  lib,
  pkgs,
  ...
}:
{

  config = lib.mkIf config.my.home.development.enable {

    home.packages = with pkgs; [

      # Shell formatter and linter
      shfmt
      shellcheck

      # JSON language server (HTML, CSS and ESLint ones come along)
      vscode-langservers-extracted

    ];

  };

}
