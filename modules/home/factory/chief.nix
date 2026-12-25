# ~/chief, chief's working directory: its instructions and its allow rules
# as a Claude Code project. The rules are project-scoped, so no other folder of
# the account gets them.
{
  root,
  inputs,
  pkgs,
  ...
}:
let
  inherit (import "${root}/adapters/software-factory.nix" { inherit inputs pkgs; }) chief;
in
{
  home.file = {
    "chief/CLAUDE.md".source = chief.instructions;
    "chief/.claude/settings.json".source = chief.settings;
  };
}
