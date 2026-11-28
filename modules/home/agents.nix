{
  root,
  inputs,
  pkgs,
  lib,
  ...
}:

let
  agents = import "${root}/adapters/agents.nix" {
    inherit
      root
      pkgs
      inputs
      lib
      ;
  };
in
{
  # `state` on PATH in any shell, to explore the kernel DB as agents do. It
  # takes no secrets, so it is the same store path as the agents' runtime one.
  home.packages = [ agents.state ];
}
