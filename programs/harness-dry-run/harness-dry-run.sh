# shellcheck shell=bash disable=SC2154 # claude_bin is set by another fragment
# Runs the checkout's harness on Haiku in a throwaway world under $TMPDIR: its
# own HOME, kernel store, fake gh and bare remote. Only the login in $config
# lasts between runs. The run dir is kept for inspection; the OS cleans /tmp.
#
# smoke asks for one word. happy and unhappy drive an engineer run on the
# dummy task through drive.sh, forcing a self-resume with context limits the
# lead crosses mid-run, then run harness-dry-run-verify over the run dir.
# unhappy's CI answers red once.

usage() {
  cat >&2 <<'EOF'
usage: harness-dry-run <flow> <fuel>   run a flow on the current checkout's harness
       harness-dry-run login           log in once, for every later run
flows: smoke | happy | unhappy
fuel:  Low | Balanced | Max
EOF
  exit 2
}

# The login and the harness links, shared by every run (XDG Base Directory).
config="${XDG_STATE_HOME:-$HOME/.local/state}/harness-dry-run/config"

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

# A fresh run dir, its home's ~/.claude-kategory pointing at
# $config, so link.sh and the relocated prose find the config dir unchanged.
# $1 is the world's PATH.
make_world() {
  run=$(mktemp -d)
  mkdir -p "$run/home" "$run/state" "$run/gh"
  ln -s "$config" "$run/home/.claude-kategory"
  # Everything else the caller's environment holds stays out: GH_TOKEN,
  # GITHUB_TOKEN, CLAUDE_CONFIG_DIR and the real HOME above all.
  world=(
    "PATH=$1"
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

# A repo whose one commit on main holds its CLAUDE.md, tracking a bare origin
# beside it, under the world's own git identity: a push lands in the run dir,
# never on GitHub. Not `git clone` of the empty origin, which warns on stderr
# even with -q.
make_repo() {
  in_world git init -q --bare --initial-branch=main "$run/origin.git"
  pull_ref_hook >"$run/origin.git/hooks/post-receive"
  chmod +x "$run/origin.git/hooks/post-receive"
  in_world git init -q --initial-branch=main "$run/repo"
  in_world git -C "$run/repo" config user.name harness-dry-run
  in_world git -C "$run/repo" config user.email harness-dry-run@example.invalid
  toy_instructions >"$run/repo/CLAUDE.md"
  in_world git -C "$run/repo" add CLAUDE.md
  in_world git -C "$run/repo" commit -q -m base
  in_world git -C "$run/repo" remote add origin "$run/origin.git"
  in_world git -C "$run/repo" push -q -u origin main
}

# The toy repo's CLAUDE.md: the dummy task needs no build and no workflow.
toy_instructions() {
  cat <<'EOF'
# Toy repo

A throwaway repo for a harness dry run.

- No build, no dev shell, no CI workflow.
- The only check: `test "$(cat hello.txt)" = hello`.
EOF
}

# The origin's post-receive hook: a push to an open PR's head branch moves
# refs/pull/<n>/head, as GitHub does, so a reviewer's
# `git fetch origin pull/<n>/head` gets the PR's head. Before the fake gh's
# `pr create` there is no PR, so no ref.
pull_ref_hook() {
  printf '#!%s\n' "$BASH"
  cat <<'EOF'
set -- "$HARNESS_DRY_RUN_GH_STATE"/prs/*.json
# With no PR the glob stays as written.
[ -f "$1" ] || exit 0
while read -r _ new ref; do
  for n in $(jq -r --arg ref "$ref" \
    'select(.state == "OPEN" and "refs/heads/\(.headRefName)" == $ref) | .number' "$@"); do
    git update-ref "refs/pull/$n/head" "$new"
  done
done
EOF
}

# The dummy task an engineer run takes on: one file, no domain, no build.
# shellcheck disable=SC2016 # the backticks are the task's markdown
task='Add hello.txt at the repo root holding exactly the line `hello`.'

# The context limits, in tokens, of the lead's main session. Tuned on Haiku at
# Low: a lead holds about 43k at `state init` or `state init --resume` and
# about 54k by its slice, and the run peaks near 71k. warn sits above the
# first, since a lead already past it drains at its first call once bound,
# and below the slice, so the first lead drains before its implementer. A
# successor crosses it too, so a run hands over two or three times. Workers'
# limits are out of reach: only the lead drains.
warn_tokens=50000
stop_tokens=60000
unreachable_tokens=100000000

case "$#:${1-}" in
  1:login)
    lock_config
    make_world "$PATH"
    echo "harness-dry-run: type /login, then /exit. The login is saved in $config" >&2
    cd "$run/home" || exit
    in_world "CLAUDE_CONFIG_DIR=$config" "$claude_bin" 9>&-
    exit
    ;;
  2:smoke) max_turns=3 ;;
  2:happy | 2:unhappy) max_turns=80 ;;
  *) usage ;;
esac
flow=$1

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
# The harness's own runtime, its kernel among it, goes ahead: the driver, the
# relay launcher and verify all run the `state` of the harness under test.
runtime_path=$(nix eval --raw "$toplevel#harness-dry-run-harness.runtimePath")
make_world "$runtime_path:$PATH"
make_repo
printf '{"main":{"warn":%d,"stop":%d},"roles":{},"other":{"warn":%d,"stop":%d}}\n' \
  "$warn_tokens" "$stop_tokens" "$unreachable_tokens" "$unreachable_tokens" >"$run/limits.json"
world+=(
  CLAUDE_CODE_SUBAGENT_MODEL=haiku
  CLAUDE_CODE_SUBAGENT_MODEL_FORCE=1
  CLAUDE_CODE_EFFORT_LEVEL=low
  AGENT_RELAY=harness-dry-run-relay
  "AGENT_CONTEXT_LIMITS=$run/limits.json"
  "HARNESS_DRY_RUN_RELAY_DIR=$run/relay"
)

echo "harness-dry-run: run dir $run" >&2
case $flow in
  smoke)
    cd "$run/repo" || exit
    in_world "$harness/bin/claude-kategory" --model haiku -p "Fuel: $fuel"$'\n'"Reply with the single word READY." \
      --permission-mode auto --max-turns "$max_turns" 9>&-
    ;;
  happy)
    world+=(HARNESS_DRY_RUN_CI=green)
    drive "/engineer $task"$'\n'"Fuel: $fuel"
    in_world harness-dry-run-verify "$run"
    ;;
  unhappy)
    world+=(HARNESS_DRY_RUN_CI=red-once)
    drive "/engineer $task"$'\n'"Fuel: $fuel"
    in_world harness-dry-run-verify --unhappy "$run"
    ;;
  *) usage ;;
esac
