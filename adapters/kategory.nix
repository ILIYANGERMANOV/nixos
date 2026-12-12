# The one table of kategory's internal paths nixos binds. Kategory exports
# only its four `lib` functions as a flake output; every other helper is
# reached by path, so a rename in kategory is one edit here.
{ inputs, pkgs }:
let
  k = inputs.kategory;
in
{
  shellCheck = import "${k}/programs/shell-check" { inherit pkgs; };
  playwright = import "${k}/programs/playwright" { inherit pkgs; };
  techTools = import "${k}/programs/tech-checks/tools.nix" { inherit pkgs; };
  vale = import "${k}/programs/agents/vale" { inherit pkgs; };
  skillsLink = import "${k}/programs/skills-link" { inherit pkgs; };
  keyedJsonUpdate = import "${k}/programs/keyed-json" { inherit pkgs; };
  typos = import "${k}/programs/typos" { inherit pkgs; };
  deny = import "${k}/programs/claude-code/deny.nix";
  # `builtins.path` copies this one file, as a `./trust.sh` literal would: a
  # plain "${k}/..." string would put all of kategory's source in the closure.
  trustScript = builtins.path {
    name = "trust.sh";
    path = "${k}/programs/claude-code/relay/trust.sh";
  };
}
