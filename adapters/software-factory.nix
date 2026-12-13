{ inputs, pkgs, ... }:
let
  k = import ./kategory.nix { inherit inputs pkgs; };
in
import ../programs/software-factory/default.nix {
  inherit pkgs;
  inherit (k)
    shellCheck
    skillsLink
    trustScript
    deny
    ;
  mkSkillsCheck = (inputs.kategory.lib.agents { inherit pkgs; }).skills.mkCheck;
}
