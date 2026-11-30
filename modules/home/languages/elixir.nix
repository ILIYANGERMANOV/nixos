{
  root,
  pkgs,
  lib,
  inputs,
  ...
}:
let
  elixir = import "${root}/adapters/elixir.nix" { inherit root pkgs inputs; };
in
{
  # macOS only: Elixir work happens on the Macs, not on lenovo-old or a factory.
  home.packages = lib.mkIf pkgs.stdenv.isDarwin elixir.workstation.packages;
}
