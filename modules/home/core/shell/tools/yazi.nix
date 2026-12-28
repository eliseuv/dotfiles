{ lib, pkgs, ... }:
let
  # Formats DuckDB detects from the file extension alone
  datasetExtensions = [
    "csv"
    "tsv"
    "parquet"
  ];
in
{

  programs.yazi = {
    enable = true;
    enableZshIntegration = true;
    shellWrapperName = "y";
    settings = {
      mgr = {
        show_hidden = true;
      };
      plugin = {
        prepend_fetchers = [
          {
            url = "*";
            run = "git";
            group = "git";
          }
          {
            url = "*/";
            run = "git";
            group = "git";
          }
        ];
        prepend_previewers = [
          {
            # Not by mime: libmagic reports Markdown as text/plain
            url = "*.md";
            run = ''piper -- CLICOLOR_FORCE=1 ${lib.getExe pkgs.glow} -w=$w -s=dark "$1"'';
          }
          {
            mime = "application/sqlite3";
            run = ''piper -- ${lib.getExe' pkgs.sqlite "sqlite3"} -readonly "$1" ".schema --indent"'';
          }
        ]
        # DuckDB rather than VisiData: it stops at the limit instead of loading
        # the whole file, so large datasets preview instantly
        ++ map (extension: {
          url = "*.${extension}";
          run = ''piper -- ${lib.getExe pkgs.duckdb} -c ".maxwidth $w" -c ".maxrows 200" -c "from '$1' limit 200"'';
        }) datasetExtensions;
        append_previewers = [
          {
            url = "*";
            run = ''piper -- ${lib.getExe pkgs.hexyl} --border=none --terminal-width=$w "$1"'';
          }
        ];
      };
      opener.visidata = [
        {
          run = "vd %s";
          block = true;
          desc = "VisiData";
        }
      ];
      open.prepend_rules = map (extension: {
        url = "*.${extension}";
        use = [
          "visidata"
          "edit"
        ];
      }) (datasetExtensions ++ [ "xlsx" ]);
    };
    keymap = {
      mgr.prepend_keymap = [
        {
          on = [ "l" ];
          run = "plugin bypass smart-enter";
          desc = "Open the file, or enter the directory, skipping chained single-child directories";
        }
        {
          on = [ "h" ];
          run = "plugin bypass reverse";
          desc = "Leave the directory, skipping chained single-child directories";
        }
        {
          on = [
            "g"
            "i"
          ];
          run = "plugin lazygit";
          desc = "Open lazygit";
        }
        {
          on = [ "R" ];
          run = "plugin rsync";
          desc = "Copy files using rsync";
        }
        {
          on = [ "<C-e>" ];
          run = "seek 5";
          desc = "Seek down 5 units in the preview";
        }
        {
          on = [ "<C-y>" ];
          run = "seek -5";
          desc = "Seek up 5 units in the preview";
        }
        {
          on = [ "T" ];
          run = "plugin toggle-pane max-preview";
          desc = "Maximize or restore the preview pane";
        }
      ];
    };
    plugins = {
      bypass = pkgs.yaziPlugins.bypass;
      git = {
        package = pkgs.yaziPlugins.git;
        setup = true;
      };
      lazygit = pkgs.yaziPlugins.lazygit;
      piper = pkgs.yaziPlugins.piper;
      rsync = pkgs.yaziPlugins.rsync;
      toggle-pane = pkgs.yaziPlugins.toggle-pane;
    };
  };

}
