# shellcheck shell=bash disable=SC2154 # run, harness and max_turns are set by harness-dry-run.sh
# The driver of a flow's engineer run. It starts one `claude -p` session, then,
# each time a session ends, wakes the run the way a person and CI would, until
# the root run ends or the wakes run out. A `-p` session ends with its turn, so
# nothing else would ever wake it. Each session's result JSON is kept under
# $run/sessions, numbered in order.

max_wakes=20

# Which wake follows a session's end, a pure decision over the root run's
# status (empty before `state init`), its unconsumed relay record (empty for
# none), the count of its questions awaiting the user, its flow step and its
# PR's URL (empty before the draft). Prints one of:
#   stop | relay <record> | answer | ci <url> | continue
wake() {
  local status=$1 record=$2 awaiting=$3 step=$4 pr_url=$5
  case $status in
    finished | stopped) echo stop ;;
    active | "")
      if [[ -n $record ]]; then
        echo "relay $record"
      elif ((awaiting > 0)); then
        echo answer
      elif [[ $step == *await_ci && -n $pr_url ]]; then
        echo "ci $pr_url"
      else
        echo continue
      fi
      ;;
    *)
      echo "harness-dry-run: unknown run status $status" >&2
      return 1
      ;;
  esac
}

# Runs the run from prompt $1 in the repo until wake says stop, then prints the
# totals. Never fails on a session's exit status: verify judges the run.
drive() {
  local cwd=$run/repo decision facts record status awaiting step pr_url wakes=0
  sessions=0 api_ms=0 denials=0
  mkdir -p "$run/sessions" "$run/relay/ended"
  session "$cwd" "$1"
  while :; do
    facts=$(root_facts)
    IFS=$'\t' read -r status awaiting step pr_url <<<"$facts"
    record=$(pending_record)
    decision=$(wake "$status" "$record" "${awaiting:-0}" "$step" "$pr_url")
    [[ $decision != stop ]] || break
    if ((wakes == max_wakes)); then
      echo "harness-dry-run: $max_wakes wakes and the run is still $status at $step; giving up" >&2
      break
    fi
    wakes=$((wakes + 1))
    case $decision in
      relay\ *) successor "${decision#relay }" ;;
      answer) session "$cwd" "Take the option marked Recommended." "$sid" ;;
      ci\ *) session "$cwd" "CI finished on ${decision#ci }." "$sid" ;;
      continue) session "$cwd" "Continue." "$sid" ;;
      *) return 1 ;;
    esac
  done
  echo "harness-dry-run: $sessions sessions, $wakes wakes, $((api_ms / 1000))s in sessions, ${SECONDS}s in total, $denials auto-mode denials" >&2
}

# The root run's status, questions awaiting the user, step and PR URL, tab
# separated, the URL last since it alone may be empty. Nothing before
# `state init`. The confirm step counts as a question: the lead asks it in its
# final text, with no `state ask`.
root_facts() {
  local rows
  rows=$(in_world state sql "SELECT s.status, (SELECT count(*) FROM questions q
    WHERE q.run_id = r.id AND q.status = 'awaiting_answer') + (s.step = 'confirm'),
    s.step, coalesce(s.pr_url, '')
    FROM runs r JOIN run_states s ON s.run_id = r.id WHERE r.parent_run_id IS NULL")
  tail -n +2 <<<"$rows"
}

# The relay record harness-dry-run-relay wrote and no successor has taken yet.
pending_record() {
  local record
  for record in "$run/relay"/*; do
    if [[ -f $record ]]; then
      echo "$record"
      return
    fi
  done
}

# Ends the predecessor in the kernel, then starts the successor, both in the
# worktree record $1 names, on its prompt. It sets drive's cwd there, so later
# wakes resume in it. See relay.sh for the record.
successor() {
  local lines
  mapfile -t lines <"$1"
  (cd "${lines[3]}" && in_world state relay ended)
  mv "$1" "$run/relay/ended/"
  cwd=${lines[3]}
  session "$cwd" "${lines[2]}"
}

# Runs one session in dir $1 on prompt $2: a new one, or with $3 a resume of
# that session. Prints what it took and what auto mode denied, and sets sid.
session() {
  local dir=$1 prompt=$2 resume=() out code=0
  [[ -z ${3-} ]] || resume=(--resume "$3")
  sessions=$((sessions + 1))
  out="$run/sessions/$sessions.json"
  echo "harness-dry-run: session $sessions in $dir: $prompt" >&2
  # shellcheck disable=SC2310 # a failed session is reported, never fatal: verify judges the run
  (cd "$dir" && in_world "$harness/bin/claude-kategory" --model haiku "${resume[@]}" -p "$prompt" \
    --permission-mode auto --max-turns "$max_turns" --output-format json 9>&-) </dev/null >"$out" || code=$?
  sid=$(jq -r .session_id "$out")
  api_ms=$((api_ms + $(jq .duration_ms "$out")))
  denials=$((denials + $(jq '.permission_denials | length' "$out")))
  jq -r --arg code "$code" '"harness-dry-run: session \(.session_id): \(.duration_ms / 1000 | floor)s, \(.num_turns) turns, \(.subtype), exit \($code)",
    (.permission_denials[] | "harness-dry-run:   auto mode denied \(.tool_name): \(.tool_input | tostring | .[0:200])")' "$out" >&2
}
