# The one table of kategory's internal paths nixos binds. Kategory exports
# only its four `lib` functions as a flake output; every other helper is
# reached by path, so a rename in kategory is one edit here.
{ inputs, pkgs }:
let
  k = inputs.kategory;
in
{
  shellCheck = import "${k}/programs/shell-check" { inherit pkgs; };
  # The directory holding test_helper.bash, for BATS_LIB_PATH: a copy of it
  # alone, as kategory's own `../shell-check` literal gives its check.
  shellCheckDir = builtins.path {
    name = "shell-check";
    path = "${k}/programs/shell-check";
  };
  formatter = import "${k}/programs/tech-checks/formatter.nix" { inherit pkgs; };
  # The tech-check groups, functions of the repository root and the harness
  # pieces they run: see each file's arguments.
  shellChecks = import "${k}/programs/tech-checks/shell.nix";
  pythonChecks = import "${k}/programs/tech-checks/python.nix";
  # `{ pkgs, src }`: zizmor over src's .github.
  zizmorCheck = import "${k}/programs/zizmor/check.nix";
  ghcidScript = builtins.path {
    name = "ghcid.sh";
    path = "${k}/programs/haskell/ghcid.sh";
  };
  # What `just probe-agents-hooks` diffs the pinned Claude Code against. Needs
  # no `pkgs`, so the recipe evaluates it without one.
  hookSnapshot = "${k}/programs/claude-code/hooks/contract/snapshot.json";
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
