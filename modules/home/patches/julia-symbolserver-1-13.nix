{
  config,
  lib,
  ...
}:
let
  id = "julia-symbolserver-1-13";
in
{

  # The fix is the julia package choice in
  # modules/home/core/development/languages/julia.nix, which that module's
  # scripts and home.packages share.
  config = lib.mkIf config.my.home.development.enable {

    my.patches.${id} = {
      description = ''
        Pins Julia to 1.12 (julia_112-bin) instead of julia-bin (1.13), with
        doInstallCheck disabled: 1.12 is not in the binary cache and its
        installCheckPhase runs Julia's full test suite (30+ minutes).
        SymbolServer 8.0.1, the latest release, which the language server in
        the nvim-lspconfig environment depends on, fails to precompile on 1.13
        (KeyError: key :_apply not found at symbols.jl:553: Core._apply no
        longer exists and the push is unguarded). That made julia-env-update
        fail on every run through Pkg.precompile(strict=true).
      '';
      removeWhen = ''
        SymbolServer.jl has a release newer than v8.0.1 (check: gh api
        repos/julia-vscode/SymbolServer.jl/releases/latest --jq .tag_name) and
        it precompiles on Julia 1.13: with julia_113-bin, `julia
        --project=@nvim-lspconfig -e 'using Pkg; Pkg.update();
        Pkg.precompile(strict=true)'` succeeds. Removing the patch means
        deleting this module and the `julia` binding in julia.nix (back to
        pkgs.julia-bin, which also drops the doInstallCheck override), then
        running a switch and julia-env-update once on 1.13.
      '';
      added = "2026-12-04";
      status = {
        checked = "2026-12-29";
        note = ''
          SymbolServer's latest release is still v8.0.1 and its last commit is
          from 2026-06-18, so precompiling on 1.13 was not retried. Evaluation
          now warns that julia-bin 1.12.7 is marked for removal from nixpkgs.
        '';
      };
      locations = [ "modules/home/core/development/languages/julia.nix" ];
    };

  };

}
