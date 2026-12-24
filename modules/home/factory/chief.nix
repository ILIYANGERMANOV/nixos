# ~/chief, chief's working directory: its instructions and its one allow rule
# as a Claude Code project. The rule is project-scoped, so no other folder of
# the account gets it.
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
