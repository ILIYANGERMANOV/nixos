{
  root,
  pkgs,
  lib ? pkgs.lib,
  # name -> decrypted-file path, for the secrets THIS host provides.
  secrets ? { },
  # false builds the kernel without its test suite (programs/agents/kernel).
  kernelTests ? true,
  # Callers pass `inputs`; no `flake = false` skill source uses it today.
  ...
}:

import "${root}/programs/agents" {
  inherit
    pkgs
    lib
    secrets
    kernelTests
    ;
  inherit (import "${root}/programs/playwright" { inherit pkgs; }) qa;
  haskell = import "${root}/programs/haskell" { inherit pkgs; };
  shellCheck = import "${root}/programs/shell-check" { inherit pkgs; };
}
