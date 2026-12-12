{
  inputs,
  pkgs,
  touchSsh,
}:
import ../programs/temp-factory/default.nix {
  inherit pkgs touchSsh;
  inherit (import ./kategory.nix { inherit inputs pkgs; }) shellCheck;
}
