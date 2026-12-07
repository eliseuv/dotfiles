{ config, lib, ... }:
{

  config = lib.mkIf config.my.home.notes.enable {

    # NOTES_VAULT is the bootstrap pointer. The vault's own skills resolve all
    # other paths with vaultmeta env so a global default cannot override vault
    # .env. Work in project and learning repos is tracked in aven, through the
    # aven-workflow skills.
    home.sessionVariables =
      let
        notesVault = "${config.home.homeDirectory}/Documents/notes";
      in
      {
        NOTES_VAULT = notesVault;
        VAULT_DIR = notesVault;
        PROJECT_REPOS_DIR = "${config.home.homeDirectory}/Projects/project";
        LEARNING_REPOS_DIR = "${config.home.homeDirectory}/Projects/learning";
      };

  };

}
