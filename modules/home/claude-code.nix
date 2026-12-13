{
  root,
  inputs,
  pkgs,
  lib,
  themeConfig,
  secretsConfig,
  ...
}:

let
  claude = (import "${root}/adapters/agent-flavors.nix" { inherit inputs pkgs; }).claude-code {
    inherit pkgs lib;
    theme = themeConfig;
    secrets = secretsConfig;
  };
in
{
  home = {
    inherit (claude) packages;
    file = claude.agentFiles;

    activation.claudeCodeSettings = lib.hm.dag.entryAfter [
      "writeBoundary"
    ] claude.activationScript;
  };
}
