{
  config,
  lib,
  pkgs,
  ...
}:
let
  apps = config.my.home.apps.enable;
in
{

  # Markdown is a core language, so its editing tools are on headless
  # development hosts too; rendering is for the ones with a desktop.
  home.packages =
    with pkgs;
    lib.optionals (apps || config.my.home.development.enable) [

      # LSP
      marksman
      # Linter
      markdownlint-cli2
      # Formatter (`deno fmt`): unlike prettier, it leaves typst-style
      # `$ x_1 $` display math alone instead of escaping `_`
      deno

    ]
    ++ lib.optionals apps [

      # Render
      glow
      # `mmdc`: snacks.nvim shells out to it to render mermaid fences inline
      mermaid-cli

    ];

}
