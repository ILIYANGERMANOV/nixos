{
  root,
  inputs,
  pkgs,
  lib,
  config,
  ...
}:
let
  typos = import "${root}/adapters/typos.nix" { inherit inputs pkgs; };
in
{
  home.packages = [ typos.cli ];

  # The global allowlist is intentionally NOT Home Manager managed. It holds words
  # that must not be committed to this public repo, and <leader>ad has to be able
  # to append to it — both rule out a read-only store path. Seed it once when it
  # is missing, then never touch it again. See kategory's programs/typos for the
  # full rationale. 0600: this file is expected to accumulate words from private
  # work.
  home.activation.typosGlobalAllowlist = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    typosAllowlist="${config.home.homeDirectory}/${typos.globalConfigRelPath}"
    if [ ! -e "$typosAllowlist" ]; then
      run mkdir -p "$(dirname "$typosAllowlist")"
      run install -m 0600 ${typos.seed} "$typosAllowlist"
    fi
  '';
}
