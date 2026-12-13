{ inputs, pkgs, ... }:
import ../programs/handy/default.nix {
  inherit pkgs;
  inherit (import ./kategory.nix { inherit inputs pkgs; }) shellCheck keyedJsonUpdate;
}
