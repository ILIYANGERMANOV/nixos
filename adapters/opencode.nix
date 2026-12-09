{
  root,
  pkgs,
  inputs,
  lib ? pkgs.lib,
  # false builds the kernel without its test suite (programs/agents/kernel).
  kernelTests ? true,
}:

import "${root}/programs/opencode" {
  inherit pkgs lib;
  inherit (inputs.llm-agents.packages.${pkgs.stdenv.hostPlatform.system}) opencode;
  agents = import "${root}/adapters/agents.nix" {
    inherit
      root
      pkgs
      inputs
      lib
      kernelTests
      ;
  };
}
