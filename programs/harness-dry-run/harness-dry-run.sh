# shellcheck shell=bash disable=SC2154 # claude_bin is set by another fragment
# Runs the checkout's harness on Haiku in a throwaway world under $TMPDIR: its
# own HOME, kernel store, fake gh and bare remote. Only the login in $config
# lasts between runs. The run dir is kept for inspection; the OS cleans /tmp.

usage() {
  cat >&2 <<'EOF'
usage: harness-dry-run <flow> <fuel>   run a flow on the current checkout's harness
       harness-dry-run login           log in once, for every later run
flows: smoke
fuel:  Low | Balanced | Max
EOF
  exit 2
}

# The login and the harness links, shared by every run (XDG Base Directory).
config="${XDG_STATE_HOME:-$HOME/.local/state}/harness-dry-run/config"

# make_world: a fresh run dir, its home's ~/.claude-kategory pointing at
# $config, so link.sh and the relocated prose find the config dir unchanged.
make_world() {
  run=$(mktemp -d)
  mkdir -p "$run/home" "$run/state" "$run/gh"
  ln -s "$config" "$run/home/.claude-kategory"
  # Everything else the caller's environment holds stays out: GH_TOKEN,
  # GITHUB_TOKEN, CLAUDE_CONFIG_DIR and the real HOME above all. PATH stays,
  # since the harness puts its own runtime, with the fake gh, ahead of it.
  world=(
    "PATH=$PATH"
    "TERM=${TERM:-dumb}"
    "HOME=$run/home"
    "XDG_CONFIG_HOME=$run/home/.config"
    "XDG_CACHE_HOME=$run/home/.cache"
    "XDG_DATA_HOME=$run/home/.local/share"
    "XDG_STATE_HOME=$run/state"
    "HARNESS_DRY_RUN_GH_STATE=$run/gh"
  )
}

in_world() {
  env -i "${world[@]}" "$@"
}

# One run at a time: runs share $config. Fails rather than waits, so a second
# run never looks hung.
lock_config() {
  mkdir -p "$config"
  exec 9>"$config/.lock"
  flock -n 9 || {
    echo "harness-dry-run: another run holds $config/.lock" >&2
    exit 1
  }
}

# A repo with one commit on main, tracking a bare origin beside it, under the
# world's own git identity: a push lands in the run dir, never on GitHub. Not
# `git clone` of the empty origin, which warns on stderr even with -q.
make_repo() {
  in_world git init -q --bare --initial-branch=main "$run/origin.git"
  in_world git init -q --initial-branch=main "$run/repo"
  in_world git -C "$run/repo" config user.name harness-dry-run
  in_world git -C "$run/repo" config user.email harness-dry-run@example.invalid
  in_world git -C "$run/repo" commit -q --allow-empty -m base
  in_world git -C "$run/repo" remote add origin "$run/origin.git"
  in_world git -C "$run/repo" push -q -u origin main
}

case "$#:${1-}" in
  1:login)
    lock_config
    make_world
    echo "harness-dry-run: type /login, then /exit. The login is saved in $config" >&2
    cd "$run/home" || exit
    in_world "CLAUDE_CONFIG_DIR=$config" "$claude_bin" 9>&-
    exit
    ;;
  2:smoke)
    prompt="Reply with the single word READY."
    max_turns=3
    ;;
  *) usage ;;
esac

fuel=$2
case "$fuel" in
  Low | Balanced | Max) ;;
  *) usage ;;
esac

if [[ ! -f "$config/.credentials.json" ]]; then
  echo "harness-dry-run: no login in $config. Run \`harness-dry-run login\` once." >&2
  exit 1
fi

toplevel=$(git rev-parse --show-toplevel)
lock_config
harness=$(nix build --no-link --print-out-paths "$toplevel#harness-dry-run-harness")
make_world
make_repo
world+=(
  CLAUDE_CODE_SUBAGENT_MODEL=haiku
  CLAUDE_CODE_SUBAGENT_MODEL_FORCE=1
  CLAUDE_CODE_EFFORT_LEVEL=low
)

echo "harness-dry-run: run dir $run" >&2
cd "$run/repo" || exit
in_world "$harness/bin/claude-kategory" --model haiku -p "Fuel: $fuel"$'\n'"$prompt" \
  --permission-mode auto --max-turns "$max_turns" 9>&-
