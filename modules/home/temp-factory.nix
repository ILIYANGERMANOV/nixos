{
  root,
  inputs,
  pkgs,
  lib,
  osConfig,
  ...
}:
let
  # Read only on darwin, the one platform that declares the option.
  touchSound = import "${root}/adapters/yubikey-touch-sound.nix" {
    inherit inputs pkgs lib;
    inherit (osConfig.myConfig.yubikey) noTouchSigning;
  };
  tempFactory = import "${root}/adapters/temp-factory.nix" {
    inherit inputs pkgs;
    touchSsh = lib.getExe touchSound.ssh;
  };
in
{
  # macOS only: it needs Apple's caffeinate and pmset.
  home.packages = lib.mkIf pkgs.stdenv.isDarwin [ tempFactory.cli ];
}
