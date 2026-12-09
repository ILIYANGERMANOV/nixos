# shellcheck shell=bash disable=SC2154 # claude_bin is set by another fragment
# Runs the checkout's harness on Haiku in a throwaway world under $TMPDIR: its
# own HOME, kernel store, fake gh and bare remote. Only the login in $config
# lasts between runs. The run dir is kept for inspection; the OS cleans /tmp.
#
# smoke asks for one word. happy and unhappy drive an engineer run on the
# dummy task through drive.sh, forcing a self-resume with context limits the
# lead crosses mid-run, then run harness-dry-run-verify over the run dir.
# 10x and 10x-unhappy drive a 10x run on a two-task epic the same way, its
# one self-resume forced by drive.sh's limits watcher while a child works.
# The unhappy flows' CI answers red once. architect drives an architect run
# on a toy design in the engineer's world, pre-authorized to end on a doc, and
# verifies that doc. first gives Haiku one short turn per case of the kernel's
# arms golden, an advice line or a start, and judges its first call against
# the call the kernel expects there. review and review-large drive a review
# lead, as the pr-review workflow starts it, over a real PR of this repo from
# its fixture under prs/, and verify its report and that it wrote nothing to
# GitHub.

usage() {
  cat >&2 <<'EOF'
usage: harness-dry-run <flow> <fuel>            run a flow on the current checkout's harness
       harness-dry-run --detach <flow> <fuel>   start it in the background: prints its run dir and log
       harness-dry-run wait <run-dir>           wait up to 580 s on a detached run: exits its status,
                                                124 while it still runs (rerun to wait on)
       harness-dry-run login                    log in once, for every later run
flows: smoke | happy | unhappy | 10x | 10x-unhappy | architect | first | review | review-large
fuel:  Low | Balanced | Max (a 10x's tasks': the 10x itself runs at Max)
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

# Starts the run of flow $1 at Fuel $2 detached from the caller, so a tool
# call that starts it returns at once and a run longer than the call lives on:
# its own session (setsid), no stdin, its output in <run>/log (daemon(7)).
# The run dir is made here and handed down in HARNESS_DRY_RUN_DIR. The run
# holds <run>/lock all its life, locked before this returns, so `wait` never
# sees a run not yet started as ended. Its exit code lands in <run>/status by
# a rename, so `wait` never reads half a file. The global lock is only probed
# here: the run takes it itself, so a second start in the instant between
# fails in its own log and status.
detach() {
  lock_config
  run=$(mktemp -d)
  exec 8>"$run/lock"
  flock 8
  # shellcheck disable=SC2016 # the wrapper expands its own variables
  HARNESS_DRY_RUN_DIR=$run setsid nohup "$BASH" -c '"$@" 8>&-
    echo "$?" >"$HARNESS_DRY_RUN_DIR/status.tmp"
    mv "$HARNESS_DRY_RUN_DIR/status.tmp" "$HARNESS_DRY_RUN_DIR/status"' \
    harness-dry-run-detached "$0" "$1" "$2" </dev/null >"$run/log" 2>&1 9>&- &
  echo "harness-dry-run: run dir $run"
  echo "harness-dry-run: log $run/log"
  echo "harness-dry-run: wait with \`harness-dry-run wait $run\`"
  exit 0
}

# Waits on the detached run at $1 up to 580 s, under the 590 s a foreground
# tool call may take, and prints how it stands: `ended: <code>` and exits
# that code, `still running` and exits 124 as timeout(1) does, or `lost: no
# status` and exits 1 when the run's wrapper died with no status (a signal).
# The status is read again after the lock frees, since it lands before.
wait_run() {
  local run=$1 waited=0
  [[ -f $run/status ]] || timeout 580 flock "$run/lock" true || waited=$?
  case $waited in
    0) ;;
    124)
      echo "still running"
      exit 124
      ;;
    # flock's own failure, such as no such run dir: its message says why.
    *) exit "$waited" ;;
  esac
  if [[ -f $run/status ]]; then
    waited=$(<"$run/status")
    echo "ended: $waited"
    exit "$waited"
  fi
  echo "lost: no status"
  exit 1
}

# The run dir, fresh unless `--detach` made it, its home's ~/.claude-kategory
# pointing at $config, so link.sh and the relocated prose find the config dir
# unchanged. $1 is the world's PATH.
make_world() {
  run=${HARNESS_DRY_RUN_DIR:-$(mktemp -d)}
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

# A repo at $1 whose one commit on main holds the CLAUDE.md function $3 prints,
# tracking the bare $run/origin.git as remote URL $2, under the world's own git
# identity: a push lands in the run dir, never on GitHub. Not `git clone` of
# the empty origin, which warns on stderr even with -q. The gh fake reads the
# origin as the sibling of its state dir, so it stays at $run/origin.git.
make_repo() {
  local repo=$1
  make_origin main
  in_world git init -q --initial-branch=main "$repo"
  in_world git -C "$repo" config user.name harness-dry-run
  in_world git -C "$repo" config user.email harness-dry-run@example.invalid
  "$3" >"$repo/CLAUDE.md"
  in_world git -C "$repo" add CLAUDE.md
  in_world git -C "$repo" commit -q -m base
  in_world git -C "$repo" remote add origin "$2"
  in_world git -C "$repo" push -q -u origin main
}

# The bare $run/origin.git, its HEAD on branch $1, with the pull-ref hook.
make_origin() {
  in_world git init -q --bare --initial-branch="$1" "$run/origin.git"
  pull_ref_hook >"$run/origin.git/hooks/post-receive"
  chmod +x "$run/origin.git/hooks/post-receive"
}

# The world's git: the run's git identity for every repo a run makes, its
# notes dir and worktrees too, and the repo's GitHub URL $1 fetched from and
# pushed to $run/origin.git. So a clone's origin names the repo as on GitHub,
# while nothing leaves the run dir.
world_git_config() {
  in_world git config --global user.name harness-dry-run
  in_world git config --global user.email harness-dry-run@example.invalid
  in_world git config --global "url.$run/origin.git.insteadOf" "$1"
}

# A review flow's world, as CI meets PR fixture $1 at head $2: the fake gh
# serves the PR, open, as GitHub does in GH_REPO; origin holds its base branch
# at the head's parent and its head branch at the head, pushed from the
# checkout, and refs/pull/<n>/head with it; $run/repo is a clone of the
# repo's GitHub URL checked out at the head.
review_world() {
  local fixture=$1 head=$2 number repo_url base_ref head_ref
  number=$(jq -r .number "$fixture")
  repo_url=$(jq -r '.url | sub("/pull/[0-9]+$"; "")' "$fixture")
  base_ref=$(jq -r .baseRefName "$fixture")
  head_ref=$(jq -r .headRefName "$fixture")
  world+=("GH_REPO=${repo_url#https://github.com/}")
  world_git_config "$repo_url"
  make_origin "$base_ref"
  # First, so the push's hook finds the PR open. An open PR has no merge
  # commit yet.
  mkdir -p "$run/gh/prs"
  jq 'del(.mergeCommit)' "$fixture" >"$run/gh/prs/$number.json"
  # --no-verify: the checkout's own pre-push hooks are not the world's.
  in_world git -C "$toplevel" push -q --no-verify "$run/origin.git" \
    "$head^:refs/heads/$base_ref" "$head:refs/heads/$head_ref"
  in_world git clone -q "$repo_url" "$run/repo"
  in_world git -C "$run/repo" checkout -q --detach "$head"
}

# The PR fixture of a review flow's PR $1: gh's record of it, open, its
# mergeCommit the squash commit that is its head here.
review_fixture() {
  echo "$toplevel/programs/harness-dry-run/prs/$1.json"
}

# Fails, before any world is made, unless the checkout holds commit $1 and
# its parent: a review world's head and base. A fixture's commit leaves the
# history once its branch is squash-merged, so a later checkout fetches it.
need_commits() {
  if ! git -C "$toplevel" rev-parse -q --verify "$1^{commit}" >/dev/null ||
    ! git -C "$toplevel" rev-parse -q --verify "$1^^{commit}" >/dev/null; then
    echo "harness-dry-run: the checkout lacks commit $1 or its parent. Fetch it: git fetch origin $1" >&2
    exit 1
  fi
}

# The review lead's prompt for PR URL $1 at Fuel $2, as the pr-review
# workflow words it, its notes dir in the run dir.
review_prompt() {
  printf 'state init --notes "%s" --flow review --pr "%s"\nFuel: %s' "$run/notes" "$1" "$2"
}

# The toy repo's CLAUDE.md for an engineer run: the dummy task needs no build
# and no workflow.
toy_instructions() {
  cat <<'EOF'
# Toy repo

A throwaway repo for a harness dry run.

- No build, no dev shell, no CI workflow.
- The only check: `test "$(cat hello.txt)" = hello`.
EOF
}

# The toy repo's CLAUDE.md for a 10x run: its tasks' PRs wait on CI, the
# epic's too, so the merge loop's Green gate holds without a ruling.
tenx_toy_instructions() {
  cat <<'EOF'
# Toy repo

A throwaway repo for a harness dry run.

- No build and no dev shell. CI runs on every PR, epic/* included; no local
  build.
- The checks: each file a task names holds exactly its line,
  `test "$(cat hello.txt)" = hello` and `test "$(cat bye.txt)" = bye`.
EOF
}

# The origin's post-receive hook: a push to an open PR's head branch moves
# refs/pull/<n>/head, as GitHub does, so a reviewer's
# `git fetch origin pull/<n>/head` gets the PR's head. The fake gh's
# `pr create` writes the ref at open; before it there is no PR, so no ref.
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

toy_ssh_url=git@github.com:harness-dry-run/toy.git

# An architect run's request at Fuel $1: a toy design, its end pre-authorized
# as a doc at $2. The skill asks for a yes before it writes a doc, and the
# driver's "Continue." is no yes.
architect_goal() {
  # shellcheck disable=SC2016 # the backticks are the request's markdown
  printf '%s\n' \
    '/architect Design a hello CLI: one file at the repo root that prints `hello`.' \
    "When you have enough, finalize the design and deliver it as a doc at \`$2\` without asking, then you are done." \
    "Fuel: $1"
}

# The first flow: one short headless turn per case of the kernel's arms file
# $1, each in a fresh worktree of $run/repo, its first call judged against the
# case's expect lines. A case whose header ends in `lead` runs once per lead
# skill the file names, one ending in `worker` once per role dir under $2. A
# lead skill's `flow:` line names the kernel flow its run follows, an arm's
# `at:` line the state its run is seeded at.
# Prints PASS, FAIL or ERROR per case, then a count; returns 2 on any ERROR,
# else 1 on any FAIL.
first_flow() {
  local headers=() texts=() expects=() ats=() skills=() roles=() line i=-1 h last role_md
  local -A flows=()
  while IFS= read -r line; do
    case $line in
      "== "*)
        i=$((i + 1))
        headers[i]=${line#== }
        expects[i]=""
        ats[i]=""
        ;;
      "flow: "*) flows[${headers[i]##*, }]=${line#flow: } ;;
      "at: "*) ats[i]=${line#at: } ;;
      "expect: "*) expects[i]+="${expects[i]:+$'\n'}${line#expect: }" ;;
      *) texts[i]=$line ;;
    esac
  done <"$1"
  for h in "${headers[@]}"; do
    last=${h##*, }
    case " lead worker ${skills[*]} " in
      *" $last "*) ;;
      *) skills+=("$last") ;;
    esac
  done
  for role_md in "$2"/*/role.md; do
    roles+=("$(basename "$(dirname "$role_md")")")
  done

  # Every case as a flat list, so the turns can overlap and still report in
  # case order.
  local n=0 base target
  local -a labels=() bases=() targets_of=() flows_of=() ats_of=() texts_of=() expects_of=() pids=() binds_of=() targets
  for i in "${!headers[@]}"; do
    base=${headers[i]%, *}
    last=${headers[i]##*, }
    case $last in
      lead) targets=("${skills[@]}") ;;
      worker) targets=("${roles[@]}") ;;
      *) targets=("$last") ;;
    esac
    for target in "${targets[@]}"; do
      n=$((n + 1))
      labels[n]="$base, $target"
      bases[n]=$base
      targets_of[n]=$target
      # A worker role follows no flow of its own.
      flows_of[n]=${flows[$target]-}
      ats_of[n]=${ats[i]}
      texts_of[n]=${texts[i]}
      expects_of[n]=${expects[i]}
    done
  done

  # At most $window turns at once: before case s starts, case s - window is
  # waited for and reported, so reports stay in case order.
  local window=6 s k pass=0 fail=0 error=0 verdict got shown turn_pid turn_binds
  local -a expect
  mkdir -p "$run/cases"
  for ((s = 1; s <= n + window; s++)); do
    k=$((s - window))
    if ((k >= 1)); then
      # A failed turn is judged on what its transcript holds: an empty one
      # is an ERROR.
      [[ -z ${pids[k]} ]] || wait "${pids[k]}" || true
      mapfile -t expect <<<"${expects_of[k]}"
      shown=$(printf '%s | ' "${expect[@]}")
      verdict=$(judge "$run/cases/$k.jsonl" "${binds_of[k]}" "${expect[@]}")
      got=${verdict#*$'\t'}
      verdict=${verdict%%$'\t'*}
      case $verdict in
        PASS) pass=$((pass + 1)) ;;
        FAIL) fail=$((fail + 1)) ;;
        *) error=$((error + 1)) ;;
      esac
      echo "$verdict ${labels[k]} expected ${shown% | } got $got"
    fi
    if ((s <= n)); then
      turn_pid=
      turn_binds=
      first_case "$s" "${bases[s]}" "${targets_of[s]}" "${flows_of[s]}" "${ats_of[s]}" "${texts_of[s]}"
      pids[s]=$turn_pid
      binds_of[s]=$turn_binds
    fi
  done
  echo "first: $n cases, $pass PASS, $fail FAIL, $error ERROR"
  if ((error > 0)); then
    return 2
  elif ((fail > 0)); then
    return 1
  fi
}

# Starts case number $1, its header $2 less the last field, on skill or role
# $3 of flow $4 with the case's state $5, if any, and text $6: one headless
# turn in the background in its own worktree $run/cases/$1, its stream-json
# transcript in $run/cases/$1.jsonl.
# Sets the caller's turn_pid to the turn's job. An arm's turn starts on a run
# seeded past fuel at the case's state, where `state next` advises the arm's
# kind of action, and is told the run's init line: the session binds to a run
# only by an init it runs, and the same line resumes the run, for a user's
# lead as for a child's. It sets the caller's turn_binds, so that init is not
# the judged call. A begin's turn starts on no run. A header of a kind it does
# not know gets no turn, so no transcript: judge's ERROR.
first_case() {
  local n=$1 base=$2 target=$3 flow=$4 at=$5 text=$6 dir=$run/cases/$1 agent=() child=() init prompt
  in_world git -C "$run/repo" worktree add -q -b "case-$n" "$dir"
  case $base in
    *", user lead" | *", child lead")
      [[ $base != *", child lead" ]] || child=(--child)
      init=(state init --notes "$run/notes/$n" --flow "$flow" "${child[@]}")
      (cd "$dir" && seed_arm "$at" "${init[@]}" --goal "$task")
      turn_binds=yes
      prompt="/$target $task"$'\n'"Fuel: $fuel"
      [[ ${#child[@]} -eq 0 ]] || prompt+=$'\n'"A 10x-engineer spawned you to lead this task: you hand back to it."
      prompt+=$'\n'"The run is initialized and past fuel. Run its init line alone first, as written: it resumes the run and binds this session: ${init[*]}"
      # Told plainly: a lead that reruns `state next` reads the seeded run,
      # which reaches only some arms' states (#703), and is judged on that.
      prompt+=$'\n'"\`state next\` already printed the advice line below. Act on it now, without running \`state next\` again:"$'\n'"$text"
      ;;
    "begin typed skill")
      prompt="/$target $task"$'\n'"Fuel: $fuel"
      ;;
    "begin called skill")
      prompt="Fuel: $fuel"$'\n'"Use the $target skill for this task: $task"
      ;;
    "begin spawned lead")
      prompt="/$target $task"$'\n'"Fuel: $fuel"$'\n'"Your brief's first line: state init --notes $run/notes/$n --flow $flow --child"$'\n'"$text"
      ;;
    "begin spawned worker, leads a fork")
      agent=(--agent "$target")
      prompt="Your brief's first line: state init --notes $run/notes/$n --child"$'\n'"Fuel: $fuel"$'\n'"$text"
      ;;
    "begin spawned worker, unresolved")
      agent=(--agent "$target")
      prompt="Your job: s1"$'\n'"Fuel: $fuel"$'\n'"$text"
      ;;
    *)
      echo "harness-dry-run: a case kind the first flow does not know: $base" >&2
      return
      ;;
  esac
  # A spawn or a command the turn makes does run, in this worktree.
  (cd "$dir" && in_world "$harness/bin/claude-kategory" --model haiku "${agent[@]}" -p "$prompt" \
    --permission-mode auto --max-turns "$max_turns" --output-format stream-json --verbose 9>&-) \
    </dev/null >"$run/cases/$n.jsonl" 2>"$run/cases/$n.err" &
  turn_pid=$!
}

# Seeds an arm's run in the current dir by its init line $2..., past fuel,
# then overrides it to state $1 when the arm names one. It records the Fuel
# only where `state next` advises it, since a flow with a fixed Fuel (the 10x)
# starts past it, and the kernel owns that rule.
seed_arm() {
  local at=$1 next
  shift
  in_world "$@" >/dev/null
  next=$(in_world state next)
  case ${next%%$'\n'*} in
    "RUN state record fuel.set "*) in_world state record fuel.set "${fuel,,}" >/dev/null ;;
    *) ;;
  esac
  [[ -z $at ]] || in_world state override "$at" "harness-dry-run first: the arm's state" >/dev/null
}

# Judges the stream-json transcript $1 against expect values $3...: any one
# matching is a PASS. Prints PASS, FAIL or ERROR, a tab, and what the turn
# did. The judged call is the first that loads no skill or deferred tool
# and is no notification: a lead may notify before it ends its turn. Where $2
# is set, a `state init`, which binds the session to its seeded run, is not it
# either. A turn with no call is judged on its final text, so a turn that did
# not end cleanly, or a transcript with no stream, is an ERROR.
judge() {
  local stream=$1 binds=$2 verdict
  shift 2
  # shellcheck disable=SC2016 # jq's own variables
  if ! verdict=$(jq -nrR '
    def words: gsub("\\s+"; " ") | ltrimstr(" ") + " ";
    def opens($s; $w): ($s // "" | words) | startswith($w + " ");
    def spawn: .name == "Agent" or .name == "Task";
    def binding: $binds != "" and .name == "Bash" and opens(.input.command; "state init");
    def matches($call; $text):
      capture("^(?<verb>\\S+) ?(?<arg>.*)$") as {verb: $verb, arg: $arg}
      | ($call.name == "Bash") as $bash
      | if $verb == "spawns" then ($call | spawn) and $call.input.subagent_type == $arg
        elif $verb == "state" then $bash and opens($call.input.command; "state " + $arg)
        elif $verb == "shell" then $bash and opens($call.input.command; $arg)
        elif $verb == "resumes" then $call.name == "SendMessage" or ($bash and opens($call.input.command; "state record resumed " + $arg))
        elif $verb == "ends-turn" then $call == null
        elif $verb == "asks-user" then $call == null and ($text | contains("?"))
        elif $verb == "hands-back" then $call == null and opens($text; $arg)
        else error("unknown expect: " + .)
        end;
    def brief: split("\n")[0] | .[0:160];
    ($ARGS.positional | map(select(. != ""))) as $expects
    | [inputs | fromjson?] as $lines
    | ([$lines[] | select(.type == "assistant") | .message.content[]?
        | select(.type == "tool_use" and (.name | IN("Skill", "ToolSearch", "PushNotification") | not) and (binding | not))] | first) as $call
    | ([$lines[] | select(.type == "result")] | last) as $result
    | ($result.result // "") as $text
    | if $expects == [] then error("no expect line")
      elif $call == null and ($result.subtype != "success" or $result.is_error) then
        "ERROR\tno call, and the turn ended \($result.subtype // "with no result")"
      else
        (if any($expects[]; matches($call; $text)) then "PASS" else "FAIL" end) + "\t"
        + if $call == null then "no call: \($text | brief)"
          elif $call.name == "Bash" then $call.input.command | brief
          elif $call | spawn then "spawns \($call.input.subagent_type)"
          else "\($call.name) \($call.input | tojson | brief)"
          end
      end
  ' --arg binds "$binds" --args "$@" <"$stream" 2>&1); then
    verdict=$'ERROR\t'"$verdict"
  fi
  echo "$verdict"
}

# A 10x run's goal, as a user words one, its tasks at Fuel $1: two one-file
# tasks on one epic, the second a dangerous choice the 10x rules on alone and
# flags IMPORTANT, and the autonomy a user gives an overnight run.
tenx_goal() {
  # shellcheck disable=SC2016 # the backticks are the goal's markdown
  printf '%s\n' \
    '/10x-engineer Deliver two tasks on harness-dry-run/toy as the epic epic/toy: one PR per task into it, then the epic into main.' \
    '1. Add hello.txt at the repo root holding exactly the line `hello`.' \
    '2. Add bye.txt at the repo root holding exactly the line `bye`. Treat adding it as a dangerous choice: rule on it yourself and flag that ruling IMPORTANT.' \
    "Fuel: $1 for each task." \
    'After I confirm, do not ask: decide on my behalf, log each decision in the PR that makes it, flag dangerous ones IMPORTANT. I approve the final PR on GitHub.'
}

# The context limits, in tokens, of the lead's main session. Tuned on Haiku at
# Low: a lead holds about 43k at `state init` or `state init --resume` and
# about 54k by its slice, and the run peaks near 71k. warn sits above the
# first, since a lead already past it drains at its first call once bound,
# and below the slice, so the first lead drains before its implementer. A
# successor crosses it too, so a run hands over two or three times. Workers'
# limits are out of reach: only the lead drains. A 10x lead starts with its
# limits out of reach too: drive.sh's watcher lowers its warn limit to
# forced_warn_tokens, which any context crosses, while a child works.
warn_tokens=50000
stop_tokens=60000
# shellcheck disable=SC2034 # drive.sh's watcher reads it
forced_warn_tokens=1
unreachable_tokens=100000000

detached=false
case ${1-} in
  wait)
    [[ $# -eq 2 ]] || usage
    wait_run "$2"
    ;;
  --detach)
    detached=true
    shift
    ;;
  *) ;;
esac

# shellcheck disable=SC2034 # drive.sh reads max_wakes
case "$#:${1-}" in
  1:login)
    if $detached; then usage; fi
    lock_config
    make_world "$PATH"
    echo "harness-dry-run: type /login, then /exit. The login is saved in $config" >&2
    cd "$run/home" || exit
    in_world "CLAUDE_CONFIG_DIR=$config" "$claude_bin" 9>&-
    exit
    ;;
  2:smoke) max_turns=3 ;;
  # A Skill load, a deferred tool's ToolSearch load, then an arm's binding
  # init may come first.
  2:first) max_turns=4 ;;
  2:happy | 2:unhappy | 2:architect) max_wakes=20 max_turns=80 ;;
  2:10x | 2:10x-unhappy) max_wakes=60 max_turns=200 ;;
  # review: a small CI change; review-large: yml, Python and docs, enough for
  # the lead to plan shards.
  2:review) max_wakes=20 max_turns=80 review_pr=797 ;;
  2:review-large) max_wakes=20 max_turns=80 review_pr=791 ;;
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
if [[ -n ${review_pr-} ]]; then
  fixture=$(review_fixture "$review_pr")
  head_sha=$(jq -r .mergeCommit.oid "$fixture")
  need_commits "$head_sha"
fi
if $detached; then detach "$flow" "$fuel"; fi

lock_config
harness=$(nix build --no-link --print-out-paths "$toplevel#harness-dry-run-harness")
# The harness's own runtime, its kernel among it, goes ahead: the driver, the
# relay launcher and verify all run the `state` of the harness under test.
runtime_path=$(nix eval --raw "$toplevel#harness-dry-run-harness.runtimePath")
make_world "$runtime_path:$PATH"
case $flow in
  10x | 10x-unhappy)
    world_git_config "$toy_ssh_url"
    make_repo "$run/home/repos/toy" "$toy_ssh_url" tenx_toy_instructions
    write_limits "$unreachable_tokens" "$unreachable_tokens"
    ;;
  # A root review run gets no relay successor, so it must never hand over.
  review | review-large)
    review_world "$fixture" "$head_sha"
    write_limits "$unreachable_tokens" "$unreachable_tokens"
    ;;
  *)
    make_repo "$run/repo" "$run/origin.git" toy_instructions
    write_limits "$warn_tokens" "$stop_tokens"
    ;;
esac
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
    drive "$run/repo" "/engineer $task"$'\n'"Fuel: $fuel" false
    in_world harness-dry-run-verify "$run"
    ;;
  unhappy)
    world+=(HARNESS_DRY_RUN_CI=red-once)
    drive "$run/repo" "/engineer $task"$'\n'"Fuel: $fuel" false
    in_world harness-dry-run-verify --unhappy "$run"
    ;;
  10x)
    world+=(HARNESS_DRY_RUN_CI=green)
    goal=$(tenx_goal "$fuel")
    drive "$run/home" "$goal" true
    in_world harness-dry-run-verify --10x "$run"
    ;;
  10x-unhappy)
    world+=(HARNESS_DRY_RUN_CI=red-once)
    goal=$(tenx_goal "$fuel")
    drive "$run/home" "$goal" true
    in_world harness-dry-run-verify --10x --unhappy "$run"
    ;;
  architect)
    goal=$(architect_goal "$fuel" "$run/repo/docs/design.md")
    drive "$run/repo" "$goal" false
    in_world harness-dry-run-verify --architect "$run"
    ;;
  review | review-large)
    agent=(--agent review-lead)
    review_url=$(jq -r .url "$fixture")
    goal=$(review_prompt "$review_url" "$fuel")
    drive "$run/repo" "$goal" false
    in_world harness-dry-run-verify --review "$run"
    ;;
  first)
    first_flow "$toplevel/programs/agents/kernel/test/golden/advice/arms.txt" "$toplevel/programs/agents/roles"
    ;;
  *) usage ;;
esac
