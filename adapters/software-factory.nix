{ inputs, pkgs, ... }:
let
  k = import ./kategory.nix { inherit inputs pkgs; };
  agents = inputs.kategory.lib.agents { inherit pkgs; };
in
import ../programs/software-factory/default.nix {
  inherit pkgs;
  inherit (k)
    shellCheck
    trustScript
    deny
    ;
  inherit (agents) mkProfile mkFragment mkInstructions;
  mkSkillsCheck = agents.skills.mkCheck;
}
