{
  inputs,
  pkgs,
  lib,
  themeConfig,
  secretsConfig,
  ...
}:

let
  claude = inputs.kategory.lib.claude-code {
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
