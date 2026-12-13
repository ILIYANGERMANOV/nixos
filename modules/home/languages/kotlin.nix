{
  root,
  inputs,
  pkgs,
  ...
}:
let
  kotlin = import "${root}/adapters/kotlin.nix" { inherit inputs pkgs; };
in
{
  home = {
    inherit (kotlin.workstation) packages;
    sessionVariables = kotlin.workstation.env;
  };
}
