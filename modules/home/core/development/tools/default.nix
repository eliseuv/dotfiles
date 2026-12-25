{
  config,
  lib,
  pkgs,
  ...
}:
let
  development = config.my.home.development.enable;
in
{

  home.packages =
    with pkgs;
    [

      # Run command on change
      watchexec

      # Linter
      ast-grep

      # Benchmarking
      hyperfine

    ]
    ++ lib.optionals development [

      # Build systems
      gnumake
      cmake

      # Profiler
      cargo-flamegraph

      # HTTP API client
      posting

      # Reverse engineering
      ghidra-bin

    ];

  programs = {

    # JSON
    jq.enable = true;
    jqp = {
      enable = true;
      settings = {
        theme.name = "catppuccin-${config.my.theme.flavor}";
      };
    };

    # Tabular data and databases
    visidata.enable = true;
    lazysql.enable = true;

  };

}
