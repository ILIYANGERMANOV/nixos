# kategory's Claude Code and OpenCode flavors with nixos' own `local` and
# `factory` profiles bound. This is the only call site of kategory's
# lib.claude-code and lib.opencode, so no caller can drop the profiles.
{ inputs, pkgs }:
let
  agents = inputs.kategory.lib.agents { inherit pkgs; };
  profiles = {
    local = [
      (import ../programs/agent-profiles/default.nix {
        inherit (agents) mkProfile mkFragment mkInstructions;
      })
    ];
    factory = [ (import ./software-factory.nix { inherit inputs pkgs; }).profile ];
  };
in
{
  claude-code = args: inputs.kategory.lib.claude-code (args // { inherit profiles; });
  opencode = args: inputs.kategory.lib.opencode (args // { inherit profiles; });
}
