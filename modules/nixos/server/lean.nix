# Lean 4 with Mathlib for the agent account, and `lean-play` to use it over SSH.
# Off by default: it takes about 11 GB of disk.
{
  config,
  lib,
  root,
  inputs,
  pkgs,
  ...
}:
let
  lean = import "${root}/adapters/lean.nix" { inherit inputs pkgs; };
in
{
  options.myConfig.factory.lean.enable =
    lib.mkEnableOption "Lean 4 with Mathlib, the lean-play session and taps in Neovim";

  config = lib.mkIf config.myConfig.factory.lean.enable {
    users.users.${config.myConfig.user.name}.packages = [
      lean.toolchain
      lean.lean-play
      # tmux refuses to start in a terminal it has no terminfo for, and the
      # desktops connect from Ghostty.
      pkgs.ghostty.terminfo
    ];

    # Taps live behind this gate because lean-play is what a phone opens here.
    home-manager.users.${config.myConfig.user.name}.programs.nixvim.imports = [
      "${root}/programs/nvim/touch.nix"
    ];
  };
}
