{
  root,
  pkgs,
  inputs,
}:

# Expert comes from nixpkgs-unstable (see flake.nix): a second evaluation of
# nixpkgs, used for this one package. The only place Expert is picked.
import "${root}/programs/elixir" {
  inherit (inputs.nixpkgs-unstable.legacyPackages.${pkgs.stdenv.hostPlatform.system}.beamPackages)
    expert
    ;
}
