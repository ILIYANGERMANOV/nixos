# Lean 4 with a prebuilt Mathlib, and `lean-play`, the tmux session to use it in
# over SSH. Linux only: `lean-play` needs systemd.
#
# `lean-play` never references `toolchain`: CI builds it to lint it, and would
# fetch and unpack 11 GB of Lean and Mathlib with it.
{
  pkgs,
  shellCheck,
  # nixpkgs' set holding `lean4` and `mathlib`, built for each other.
  leanPackages,
}:

let
  inherit (pkgs) lib;
  inherit (leanPackages) lean4 mathlib;

  libraries = [ mathlib ] ++ mathlib.passthru.allLeanDeps;

  # Applies when the server starts, so a running session keeps the old one.
  tmuxConf = pkgs.writeText "lean-play-tmux.conf" ''
    # Full colour in Termux and every other terminal that says xterm-256color.
    set -as terminal-features ",xterm-256color:RGB"
    set -g focus-events on
    # A finger scrolls.
    set -g mouse on
    # One more row for the code on a phone.
    set -g status off
  '';
in
{
  # A loose file can `import Mathlib`, with no Lake project. The paths are set on
  # the binary because Home Manager's session variables do not load over SSH.
  # LEAN_SRC_PATH is what go to definition follows into Mathlib. `lake` is not
  # wrapped: nothing here calls it.
  toolchain = pkgs.symlinkJoin {
    name = "lean4-with-mathlib-${lean4.version}";
    paths = [ lean4 ];
    nativeBuildInputs = [ pkgs.makeBinaryWrapper ];
    postBuild = ''
      wrapProgram $out/bin/lean \
        --suffix LEAN_PATH : ${lib.makeSearchPath ".lake/build/lib/lean" libraries} \
        --suffix LEAN_SRC_PATH : ${lib.concatStringsSep ":" libraries}
    '';
  };

  # Opens ~/lean in the tmux session `lean`, or attaches to it.
  # - SSH can leave XDG_RUNTIME_DIR unset, and `systemd-run --user` needs it.
  # - The socket lives there because the factory cleans /tmp after 3 days, which
  #   would orphan an idle session.
  # - The scope keeps tmux out of tailscaled.service, whose restart would end it.
  lean-play = shellCheck.writeShellApplication {
    name = "lean-play";
    runtimeInputs = [
      pkgs.systemd
      pkgs.tmux
    ];
    text = ''
      export XDG_RUNTIME_DIR="''${XDG_RUNTIME_DIR:-/run/user/$UID}"
      export TMUX_TMPDIR="$XDG_RUNTIME_DIR"
      mkdir -p ~/lean
      exec systemd-run --user --scope --quiet tmux -L lean -f ${tmuxConf} new-session -A -s lean -c ~/lean
    '';
  };

  # Mathlib as Hydra built it. `mathlib` itself is only this unpacked, always
  # locally, so this is what a binary cache can have or lack.
  mathlib-archive = mathlib.mathlib__archive;
}
