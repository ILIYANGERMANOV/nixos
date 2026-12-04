{
  root,
  pkgs,
  inputs,
}:

let
  claude = import "${root}/adapters/claude-code.nix" { inherit root pkgs inputs; };
in
import "${root}/programs/harness-dry-run" {
  inherit pkgs;
  inherit (claude) kategory;
  claude-code = claude.factory.unwrapped;
}
