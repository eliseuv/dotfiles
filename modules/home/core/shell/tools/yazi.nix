{ lib, pkgs, ... }:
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
        ];
      };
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
    };
  };

}
