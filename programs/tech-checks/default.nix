# Checks grouped by technology: a flat attrset of `<tech>-<kind>` derivations,
# since `checks.<system>.<name>` must be a derivation and cannot nest. The prefix
# is the group `just tech <tech>` builds. None may touch a host, so a group
# evaluates in seconds. See docs/adr/0009-tech-checks.md.
{
  pkgs,
  claude,
  # OpenCode's hook adapter, which python-tests runs end to end.
  opencode,
  # The guards, which python-tests runs end to end.
  guards,
  # The Haskell kernel's dev tooling and checks (programs/haskell).
  kernelDev,
  # The installed `state`, which python-tests builds a real run store with.
  state,
  # The fake GitHub, which python-tests posts reviews to.
  fakeGh,
  # The typos program (adapters/typos.nix), which the nvim modules lua-lint
  # evaluates take.
  typos,
  # programs/software-factory as adapters/software-factory.nix binds it.
  softwareFactory,
}:
import ./shell.nix {
  inherit
    pkgs
    claude
    state
    softwareFactory
    ;
}
// import ./ts.nix { inherit pkgs; }
// import ./python.nix {
  inherit
    pkgs
    claude
    opencode
    guards
    state
    fakeGh
    ;
}
// import ./lua.nix { inherit pkgs typos; }
// import ./haskell.nix { inherit pkgs kernelDev; }
