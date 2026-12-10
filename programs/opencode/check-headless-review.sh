# shellcheck shell=bash disable=SC2154,SC2312 # default.nix sets the inputs, and a masked failure fails the assertion around it
# checks.opencode-headless, its review phase: a strict review, as the
# pr-review workflow starts it, end to end under $review_kategory, the review
# flavor with harness-dry-run's fake gh, against the scripted model. Its
# spawns all go through the spawner tool ($spawner), which starts what the
# kernel's ready list holds: a researcher, a skeptic, then the two locked
# reviewers of a docs-only diff at Balanced. One reviewer hangs and the other
# fails at once. Asserts:
#
# - the run terminates: OpenCode exits 0, as REVIEW_DEADLINE, under a minute
#   off, makes the spawner abort the hung reviewer, and the kernel counts each
#   attempt failed until its attempts run out;
# - its report's verdict is incomplete;
# - the lead's own task call is denied: in this run only the spawner spawns.
#
# The world is harness-dry-run's review world, small: the fake gh serves PR
# #1 of owner/toy from $work/gh, its repo the bare $work/origin.git beside
# it, and the review runs in a clone checked out at the PR's head.
set -euo pipefail
# shellcheck source=/dev/null # the prelude, default.nix names it
source "$prelude"

repo_url=https://github.com/owner/toy
pr_url=$repo_url/pull/1
export GH_REPO=owner/toy HARNESS_DRY_RUN_GH_STATE=$work/gh
git config --global user.name headless-check
git config --global user.email headless-check@example.invalid
git config --global "url.$work/origin.git.insteadOf" "$repo_url"
git init -q --bare --initial-branch=main "$work/origin.git"
git init -q --initial-branch=main "$work/src"
echo hello >"$work/src/hello.txt"
git -C "$work/src" add hello.txt
git -C "$work/src" commit -q -m base
git -C "$work/src" checkout -q -b say-bye
echo bye >"$work/src/hello.txt"
git -C "$work/src" commit -q -a -m "Say bye"
git -C "$work/src" push -q "$work/origin.git" main say-bye say-bye:refs/pull/1/head
mkdir -p "$work/gh/prs"
jq -n --arg url "$pr_url" '{number: 1, url: $url, title: "Say bye", body: "hello.txt says bye.",
  baseRefName: "main", headRefName: "say-bye", state: "OPEN", isDraft: false,
  comments: [], reviews: [], commits: []}' >"$work/gh/prs/1.json"
git clone -q "$repo_url" "$work/repo"
git -C "$work/repo" checkout -q --detach origin/say-bye

# The lead's turns, as the pr-review workflow's prompt asks: init, then each
# bash call walks the flow to its next spawn, which the spawner tool starts.
# Its own task call between is denied. A researcher's and the skeptic's
# brief hold the lead's topic; each reviewer's names its slot.
hung=house-rules
failed=blockers
lead_task=HEADLESS-LEAD-TASK
init="state init --notes $work/notes --flow review --pr $pr_url"
bash_turn() {
  jq -cn --arg command "$1" '{tool: "bash", args: {command: $command, description: "the scripted step"}}'
}
spawn_turn() {
  jq -cn --arg spawner "$spawner" --argjson agents "$1" '{tool: $spawner, args: {agents: $agents}}'
}
turns=(
  "$(bash_turn "$init")"
  "$(bash_turn "state record fuel.set balanced && state next && state record context.research && state next")"
  "$(jq -cn --arg prompt "$lead_task" '{tool: "task", args: {description: "a lead spawn", prompt: $prompt, subagent_type: "researcher"}}')"
  "$(spawn_turn '[{"role": "researcher", "prompt": "Topic: what hello.txt says."}]')"
  "$(bash_turn "state next && state record context.enough && state next && state record context/notes.done && state next && state record risk.research && state next")"
  "$(spawn_turn '[{"role": "skeptic", "prompt": "Topic: the risk in hello.txt."}]')"
  "$(bash_turn "state next && state record risk.enough && state next && state record risk/notes.done && state next && state requirement add --source pr_body 'hello.txt says bye.' && state record review_plan.done docs-only R1 --sweep-hit && state next")"
  "$(spawn_turn '[]')"
  "$(bash_turn "state next && state record triage.done --verdict R1=met && state next && state record handback.done --assessment 'The scripted review.' && state next")"
  '{"text": "HEADLESS-REVIEW-DONE"}'
)
printf '%s\n' "${turns[@]}" | jq -s --arg lead "$lead_model" --arg worker "$worker_model" \
  --arg hung "Reviewer: $hung" --arg failed "Reviewer: $failed" \
  '{agents: [
    {model: $lead, match: "", turns: .},
    {model: $worker, match: $hung, turns: [{hang: true}]},
    {model: $worker, match: $failed, turns: [{fail: "the scripted reviewer fails"}]},
    {model: $worker, match: "Reviewer: G1", turns: [{text: "READY\n## Coverage\nhello.txt\n## Findings\nnone\n## Requirements\nR1 Met hello.txt says bye"}]},
    {model: $worker, match: "", turns: [{text: "READY hello.txt says bye\n\n- hello.txt holds one line, bye."}]}
  ]}' >"$work/script.json"
start_model "$work/script.json"

cd "$work/repo"
# The step's deadline 48 s off: a child's is three quarters of the way, so
# the hung reviewer is aborted about 36 s after init, and each later attempt
# of it at once.
REVIEW_DEADLINE=$(($(date +%s) + 48)) \
  scripted_run "$review_kategory" --agent review-lead "$(printf '%s\nFuel: balanced' "$init")"

grep -qF HEADLESS-REVIEW-DONE "$work/run.out" || fail "run did not print the final text: $(tail -c 2000 "$work/run.out")"

# The report pr-review.yml reads, from the run store the wrapper moved.
XDG_STATE_HOME=$HOME/.opencode-kategory-review/state "$state" report review --pr "$pr_url" --json >"$work/report.json" ||
  fail "no report: $(tail -c 3000 "$work/run.err")"
jq -e --arg hung "$hung" --arg failed "$failed" \
  '.verdict == "incomplete" and ([.shortfalls[] | select(.kind == "slot_failed") | .reviewer] | sort == ([$hung, $failed] | sort))' \
  "$work/report.json" >/dev/null || fail "the review did not end incomplete on its two failed reviewers: $(cat "$work/report.json")"

# Every spawn but the lead's own task call came from the spawner, the
# researcher, the skeptic and each reviewer among them; the lead's call
# never reached a model.
spawned=$(kernel_events spawn | jq -sc '[.[] | select(.event == "beforeTool") | {origin, role: .input.subagent_type}]')
jq -e '[.[] | select(.origin == "agent")] == [{origin: "agent", role: "researcher"}]' <<<"$spawned" >/dev/null ||
  fail "the lead's own spawn did not reach the kernel once: $spawned"
jq -e '[.[] | select(.origin == "spawner") | .role] | unique == ["blockers-reviewer", "house-rules-reviewer", "requirement-reviewer", "researcher", "skeptic"]' \
  <<<"$spawned" >/dev/null || fail "the spawner did not start each agent: $spawned"
jq -se --arg task "$lead_task" 'all(.[]; .brief | contains($task) | not)' "$work/requests" >/dev/null ||
  fail "the lead's own spawn ran: the kernel did not deny it"

echo "opencode-headless-check: review phase all good"
