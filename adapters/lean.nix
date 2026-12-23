{ inputs, pkgs, ... }:

# Lean comes from nixpkgs-unstable (see flake.nix): cache.nixos.org has no
# Mathlib for the version in 26.05. The only place Lean and Mathlib are picked.
import ../programs/lean/default.nix {
  inherit pkgs;
  inherit (import ./kategory.nix { inherit inputs pkgs; }) shellCheck;
  inherit (inputs.nixpkgs-unstable.legacyPackages.${pkgs.stdenv.hostPlatform.system}) leanPackages;
}
