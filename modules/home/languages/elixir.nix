{
  root,
  pkgs,
  inputs,
  ...
}:
let
  elixir = import "${root}/adapters/elixir.nix" { inherit root pkgs inputs; };
in
{
  home.packages = elixir.workstation.packages;
}
