{ inputs, pkgs, ... }:
import ../programs/kotlin/default.nix {
  inherit pkgs;
  inherit (import ./kategory.nix { inherit inputs pkgs; }) shellCheck;
}
