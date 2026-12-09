# shellcheck shell=bash disable=SC2154 # run, harness, max_turns, max_wakes and the token limits are set by harness-dry-run.sh
# The driver of a flow's root run, such as an engineer, 10x or review run.
# It starts one `claude -p`
# session, then, each time a session ends, wakes the run the way a person and
# CI would, until the root run ends or the wakes run out. A `-p` session ends
# with its turn, so nothing else would ever wake it. Each session's result JSON
# is kept under $run/sessions, numbered in order.
#
# `claude -p` waits for its background subagents before it exits, so a wake
# never meets a live child. A drain during live children is forced from
# outside instead: the limits watcher runs beside the sessions and lowers the
# main session's warn limit once a root task has an agent at work.

# Which wake follows a session's end, a pure decision over the root run's
# status (empty before `state init`), its unconsumed relay record (empty for
# none), the count of its questions awaiting the user, its flow step, its PR's
# URL (empty before the draft) and the URLs of its PRs to main that wait
# on the user's approval, space separated (empty for none). Prints one of:
#   stop | relay <record> | answer | approve <url>... | ci <url> | continue
wake() {
  local status=$1 record=$2 awaiting=$3 step=$4 pr_url=$5 unapproved=$6
  case $status in
    finished | stopped) echo stop ;;
    active | "")
      if [[ -n $record ]]; then
        echo "relay $record"
      elif ((awaiting > 0)); then
        echo answer
      elif [[ -n $unapproved ]]; then
        echo "approve $unapproved"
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

# The Continue answers in a row the lead got at the same root facts, once
# wake decision $1 meets facts $2, after $4 of them at facts $3. A lead that
# ends its turn at the same facts after each Continue is asking the user
# something by chat, and Continue never answers it.
continues() {
  local decision=$1 facts=$2 last=$3 count=$4
  case $decision in
    continue)
      if [[ $facts == "$last" ]]; then
        echo $((count + 1))
      else
        echo 1
      fi
      ;;
    *) echo 0 ;;
  esac
}

# Which context limits the main session needs now, a pure decision over
# whether a root task has an agent at work and whether the root run started a
# drain, each 0 or 1. Prints one of:
#   low          force the drain: a child is at work and none started yet
#   unreachable  restore: the one forced drain started, so draining stays on
#                in the log until the handover and the successor never drains
#   keep         leave the limits as they are
limits_for() {
  local at_work=$1 drain_started=$2
  case $drain_started:$at_work in
    1:*) echo unreachable ;;
    0:1) echo low ;;
    0:0) echo keep ;;
    *)
      echo "harness-dry-run: limits_for takes 0 or 1, not $at_work $drain_started" >&2
      return 1
      ;;
  esac
}

# The run's cost in USD over the session result files $@, in session order:
# each session id's last total_cost_usd, summed, since a resumed session's
# figure already holds its earlier spend.
run_cost() {
  jq -s 'group_by(.session_id) | map(last.total_cost_usd // 0) | add // 0' "$@"
}

# The Continue answers in a row at the same root facts after which the run
# is stuck: the driver stops it as failed rather than answer forever.
max_continues=3

# The root role every session of the run starts as, such as
# (--agent review-lead); none by default.
agent=()

# Runs the run from prompt $2 in dir $1 until wake says stop, then prints the
# totals. With $3 true the limits watcher runs beside it. Never fails on a
# session's exit status: verify judges the run. Fails when the run is stuck,
# past max_continues.
drive() {
  local cwd=$1 decision facts record status awaiting step pr_url unapproved urls watcher wakes=0
  local continued=0 continued_on="" stuck=false results=() n cost
  sessions=0 api_ms=0 denials=0
  mkdir -p "$run/sessions" "$run/relay/ended"
  if [[ $3 == true ]]; then
    watch_limits &
    watcher=$!
    # shellcheck disable=SC2064 # the watcher's pid is fixed now
    trap "kill $watcher 2>/dev/null" EXIT
  fi
  session "$cwd" "$2"
  while :; do
    facts=$(root_facts)
    IFS=$'\t' read -r status awaiting step pr_url <<<"$facts"
    record=$(pending_record)
    unapproved=$(unapproved_prs)
    decision=$(wake "$status" "$record" "${awaiting:-0}" "$step" "$pr_url" "$unapproved")
    [[ $decision != stop ]] || break
    continued=$(continues "$decision" "$facts" "$continued_on" "$continued")
    continued_on=$facts
    if ((continued > max_continues)); then
      echo "harness-dry-run: the run is still $status at $step after $max_continues Continue answers in a row; stopping it as failed" >&2
      stuck=true
      break
    fi
    if ((wakes == max_wakes)); then
      echo "harness-dry-run: $max_wakes wakes and the run is still $status at $step; giving up" >&2
      break
    fi
    wakes=$((wakes + 1))
    case $decision in
      relay\ *) successor "${decision#relay }" ;;
      answer) session "$cwd" "Take the option marked Recommended." "$sid" ;;
      approve\ *)
        read -ra urls <<<"${decision#approve }"
        approve "${urls[@]}"
        ;;
      ci\ *) session "$cwd" "CI finished on ${decision#ci }." "$sid" ;;
      continue) session "$cwd" "Continue." "$sid" ;;
      *) return 1 ;;
    esac
  done
  [[ -z ${watcher-} ]] || stop_watcher "$watcher"
  for ((n = 1; n <= sessions; n++)); do results+=("$run/sessions/$n.json"); done
  cost=$(run_cost "${results[@]}")
  printf 'harness-dry-run: %s sessions, %s wakes, %ss in sessions, %ss in total, %s auto-mode denials, %.2f USD\n' \
    "$sessions" "$wakes" "$((api_ms / 1000))" "$SECONDS" "$denials" "$cost" >&2
  [[ $stuck == false ]]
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

# The URLs of the root run's PRs to main waiting on review whose head has no
# approval yet, space separated: the user's to approve. Those are its tasks'
# PRs on main in review and its epics' final PRs ready for review. An epic's
# child skips the approval; its epic's final PR does not.
unapproved_prs() {
  local rows pr_urls url approved urls=()
  rows=$(in_world state sql "SELECT t.pr_url FROM tasks t JOIN runs r ON r.id = t.run_id
    WHERE r.parent_run_id IS NULL AND t.status = 'in_review' AND t.base_kind = 'on_default'
    UNION ALL SELECT e.pr_url FROM epics e JOIN runs r ON r.id = e.run_id
    WHERE r.parent_run_id IS NULL AND e.status = 'ready_for_review'")
  pr_urls=$(tail -n +2 <<<"$rows")
  while read -r url; do
    # With no row the here-string is one empty line.
    [[ -n $url ]] || continue
    # shellcheck disable=SC2016 # a jq filter, $head is jq's
    approved=$(in_world gh pr view "$url" --json headRefOid,reviews \
      --jq '.headRefOid as $head | any(.reviews[]; .state == "APPROVED" and .commit.oid == $head)')
    [[ $approved == true ]] || urls+=("$url")
  done <<<"$pr_urls"
  echo "${urls[*]}"
}

# Approves PRs $@ on GitHub as the repo's owner, then tells the run so, as
# the user would after reading the review queue.
approve() {
  local url
  for url; do
    in_world HARNESS_DRY_RUN_AS_OWNER=1 gh pr review "$url" --approve
  done
  session "$cwd" "I approved $* on GitHub." "$sid"
}

# Polls the store until the one forced drain starts, lowering the main
# session's warn limit as limits_for says, and then restores it.
watch_limits() {
  local rows facts at_work drain_started lowered=false
  while :; do
    # A poll that fails, the store busy with a session's write, is skipped:
    # the next one reads it.
    # shellcheck disable=SC2310 # a failed poll is retried, never fatal
    if ! rows=$(in_world state sql "SELECT
      EXISTS (SELECT 1 FROM tasks t WHERE t.run_id = r.id AND t.at_work = 1),
      EXISTS (SELECT 1 FROM events e WHERE e.run_id = r.id AND e.type = 'drain_started')
      FROM runs r WHERE r.parent_run_id IS NULL" 2>/dev/null); then
      sleep 1
      continue
    fi
    # No row before `state init`.
    facts=$(tail -n +2 <<<"$rows")
    IFS=$'\t' read -r at_work drain_started <<<"$facts"
    case $(limits_for "${at_work:-0}" "${drain_started:-0}") in
      low)
        if ! $lowered; then
          write_limits "$forced_warn_tokens" "$unreachable_tokens"
          echo "harness-dry-run: a child is at work: main's warn limit is now $forced_warn_tokens" >&2
          lowered=true
        fi
        ;;
      unreachable)
        write_limits "$unreachable_tokens" "$unreachable_tokens"
        echo "harness-dry-run: the drain started: main's limits are out of reach again" >&2
        return
        ;;
      keep) ;;
      *) return 1 ;;
    esac
    sleep 1
  done
}

# Stops the watcher $1 and reports a failure it ended with before: being
# killed is how it ends when no drain started.
stop_watcher() {
  local code=0
  # Fails when the watcher already returned after the drain.
  kill "$1" 2>/dev/null || true
  wait "$1" || code=$?
  trap - EXIT
  # 143: killed by the TERM above.
  ((code == 0 || code == 143)) || echo "harness-dry-run: the limits watcher failed with exit $code" >&2
}

# Writes the context limits AGENT_CONTEXT_LIMITS names: main's warn $1 and
# stop $2, every role's out of reach. Aside, then moved in, since each hook
# reads the file on every tool call.
write_limits() {
  printf '{"main":{"warn":%d,"stop":%d},"roles":{},"other":{"warn":%d,"stop":%d}}\n' \
    "$1" "$2" "$unreachable_tokens" "$unreachable_tokens" >"$run/limits.json.new"
  mv "$run/limits.json.new" "$run/limits.json"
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

# Ends the predecessor in the kernel, in the run's worktree record $1 names,
# then starts the successor in the successor's dir it names, on its prompt. It
# sets drive's cwd there, so later wakes resume in it. See relay.sh for the
# record.
successor() {
  local lines
  mapfile -t lines <"$1"
  (cd "${lines[3]}" && in_world state relay ended)
  mv "$1" "$run/relay/ended/"
  cwd=${lines[4]}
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
  (cd "$dir" && in_world "$harness/bin/claude-kategory" --model haiku "${agent[@]}" "${resume[@]}" -p "$prompt" \
    --permission-mode auto --max-turns "$max_turns" --output-format json 9>&-) </dev/null >"$out" || code=$?
  sid=$(jq -r .session_id "$out")
  api_ms=$((api_ms + $(jq .duration_ms "$out")))
  denials=$((denials + $(jq '.permission_denials | length' "$out")))
  jq -r --arg code "$code" '"harness-dry-run: session \(.session_id): \(.duration_ms / 1000 | floor)s, \(.num_turns) turns, \(.subtype), exit \($code)",
    (.permission_denials[] | "harness-dry-run:   auto mode denied \(.tool_name): \(.tool_input | tostring | .[0:200])")' "$out" >&2
}
