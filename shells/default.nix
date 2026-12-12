# What `just check` and the other repo recipes need beyond nix itself, so
# `nix develop -c just check` works in a fresh checkout. CI runs its checks in
# this shell too, so the two cannot drift. Plus every tool the tech checks run,
# see kategory's programs/tech-checks/tools.nix. vale-house is here so prose
# edits get the house lint in the shell. BATS_LIB_PATH lets a bats suite here
# `bats_load_library test_helper.bash`, kategory's shared helper.
{ pkgs, inputs }:
let
  inherit (import ../adapters/kategory.nix { inherit inputs pkgs; }) techTools vale shellCheckDir;
in
pkgs.mkShell {
  packages =
    with pkgs;
    [
      just
      statix
      deadnix
      inputs.deslop.packages.${pkgs.stdenv.hostPlatform.system}.deslop
      vale
    ]
    ++ builtins.attrValues techTools;
  BATS_LIB_PATH = shellCheckDir;
}
