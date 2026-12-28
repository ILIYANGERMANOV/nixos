# The one table of kategory's internal paths nixos binds. Callers read its
# flake outputs (`lib`, `packages`, `homeModules`) directly; every other helper
# is reached by path, so a rename in kategory is one edit here.
{ inputs, pkgs }:
let
  k = inputs.kategory;
in
{
  shellCheck = import "${k}/tools/shell-check" { inherit pkgs; };
  # The directory holding test_helper.bash, for BATS_LIB_PATH: a copy of it
  # alone, as kategory's own `../shell-check` literal gives its check.
  shellCheckDir = builtins.path {
    name = "shell-check";
    path = "${k}/tools/shell-check";
  };
  formatter = import "${k}/tools/tech-checks/formatter.nix" { inherit pkgs; };
  # The tech-check groups, functions of the repository root and the harness
  # pieces they run: see each file's arguments.
  shellChecks = import "${k}/tools/tech-checks/shell.nix";
  pythonChecks = import "${k}/tools/tech-checks/python.nix";
  # `{ pkgs, src }`: zizmor over src's .github.
  zizmorCheck = import "${k}/tools/zizmor";
  ghcidScript = builtins.path {
    name = "ghcid.sh";
    path = "${k}/tools/haskell/ghcid.sh";
  };
  playwright = import "${k}/apps/playwright" { inherit pkgs; };
  techTools = import "${k}/tools/tech-checks/tools.nix" { inherit pkgs; };
  vale = import "${k}/frontend/vale" { inherit pkgs; };
  keyedJsonUpdate = import "${k}/tools/keyed-json" { inherit pkgs; };
  typos = import "${k}/tools/typos" { inherit pkgs; };
  deny = import "${k}/backends/claude-code/deny.nix";
  # `builtins.path` copies this one file, as a `./trust.sh` literal would: a
  # plain "${k}/..." string would put all of kategory's source in the closure.
  trustScript = builtins.path {
    name = "trust.sh";
    path = "${k}/backends/claude-code/relay/trust.sh";
  };
}
