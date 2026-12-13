{
  inputs,
  pkgs,
  lib,
  noTouchSigning,
}:
import ../programs/yubikey-touch-sound/default.nix {
  inherit pkgs lib noTouchSigning;
  inherit (import ./kategory.nix { inherit inputs pkgs; }) shellCheck;
}
