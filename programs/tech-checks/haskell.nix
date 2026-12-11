# The Haskell kernel in programs/agents/kernel, the repo's only Haskell. Its
# checks and runners come from programs/haskell through the agents' entry point.
{
  pkgs,
  kernelDev,
}:
{
  # The hspec suite, in the checkPhase of the one kernel build that runs it:
  # the installed kernel skips it.
  haskell-tests = kernelDev.test;

  # hlint, fourmolu and cabal-fmt, as `nix run .#kernel-lint` runs them. The
  # format half repeats `just format --ci`, so a miss shows in this job too.
  haskell-lint = kernelDev.lint;

  # cabal's offline plan of the kernel, as the cabal runners make it.
  haskell-solver = kernelDev.solver;

  # The runners' shellcheck, which only building them runs.
  haskell-runners = pkgs.linkFarmFromDrvs "haskell-runners" kernelDev.scripts;
}
