{ inputs, pkgs, ... }:

{
  # Kategory's own packages, so its lock picks the agent versions. `state` is on
  # PATH in any shell, to explore the kernel DB as agents do.
  home.packages = with inputs.kategory.packages.${pkgs.stdenv.hostPlatform.system}; [
    claude-kategory
    state
  ];
}
