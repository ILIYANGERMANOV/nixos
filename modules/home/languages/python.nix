{ pkgs, ... }:
{
  home.packages = with pkgs; [
    # The nixpkgs default, 3.13. The session analyzer, kategory's
    # backends/claude-code/analyze/analyze.py, needs 3.13 and macOS ships 3.9.
    python3
    ruff
    basedpyright
  ];
}
