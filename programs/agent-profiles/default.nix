# The local profile: what every non-factory Claude Code and OpenCode flavor
# adds. Takes kategory's profile builders, returns the built profile.
{
  mkProfile,
  mkFragment,
  mkInstructions,
}:
mkProfile (import ./local/profile.nix { inherit mkFragment mkInstructions; })
