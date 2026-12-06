# Questions and blockers

A worker is an implementer, refactorer, fixer, ci-fixer, pr-* role or
review-lead you spawn. A worker never asks and never researches past the
repo: it stops and hands the question back. Only you spawn researchers.

## The stop rule

The brief `state` gives every implementer, refactorer, fixer, ci-fixer and
pr-* role holds this paragraph:

> A question that blocks your work and that the repo, this brief and the plan
> do not settle, or choosing differently from a decision the plan states:
> stop at once. Commit and push the work you have, if any, as a
> normal commit with no WIP marker and `Remaining: <what is left>` in its
> body and as a line of your hand-back, plus `(does not build yet)` when
> it does not build.
> Start your hand-back with `NEEDS_DECISION <question>`, then that commit, what
> you tried and the evidence paths. Spawn no researcher.

A review-lead brief, the Low sweep's included, gets this line instead, and
passes nothing of it to its reviewers:

> The plan is wrong when a finding shows a wrong approach, a requirement that
> cannot be met, scope the plan does not hold, or a data-model or auth
> redesign. Do not stop early: finish the review, then make
> `NEEDS_DECISION plan wrong: <finding>` the first line of your return, before
> the usual report. Every other finding, security included, goes in the table
> as usual.

A question that does not block stays in the hand-back's prose; it gets a kind
all the same. A refactorer's proposals are not blockers: Build asks about them.

## Who answers

Every question has a kind; the kind and the role decide who answers. Your row
is `engineer`. `Security` is above every other kind: raise a question to it
(`state rule` or `state forward` with `--raise security`), never lower one.

| Kind | worker | engineer | 10x | user |
|---|---|---|---|---|
| Fact | forwards | answers | answers | never asked |
| Pick | forwards | answers | answers | answers |
| Design | forwards | forwards | answers if it passes the rule test | answers |
| Scope | forwards | forwards | answers if it passes the rule test | answers |
| Confirm | forwards | forwards | answers if the task plan fits the confirmed breakdown | answers |
| Security | forwards | forwards | answers if the user already answered it, or it is obvious | answers |
| Stuck | forwards | forwards | answers if no retry was spent on it yet | answers |

Once your plan is confirmed, a question bound for the user is yours: `state
ask` prints `ANSWER yourself` and a forward to the user is refused
(`confirmed_rules`). Decide it with `state rule`, its why and its cost. A
Security ruling still takes `--basis`: the confirm event's id or
`obvious:<why>`. Add `--important` to a dangerous one: an irreversible data
or stored-format change, auth, secrets or deploy. The PR body lists it first, in
bold (pr-description). It never blocks a merge. A question for a parent run or your caller still goes up.

## Answers

| You have | Run |
|---|---|
| A question your row forwards | `state ask --kind <K> --to user "<q>"`: asks and forwards in one; refused where your row answers the kind |
| The user's pick | `state answer <qid> <answer>`; on a question still in triage it forwards and answers in one |
| A reply no option covers, or a new request | `state answer <qid> --other <text>` |
| No answer yet, on purpose | `state answer <qid> --park <why>`: the question stays open, the asker's `state next` prints `PARKED`, a later `state answer` closes it |

`ASK user` is one question as your final text, as the Asking rules say. A
parent answers, parks or rules a child run's qid from its own run; only that
child resumes.

## Triage

A worker's `NEEDS_DECISION` with no kind is recorded as `triage:`, with
`fix: state ask --kind <kind> --from <role> <question>`. Read the question and
its evidence, give it one kind, run that line, then the Ask rule:

| You find | Kind | Then |
|---|---|---|
| The plan, the notes or an answer already settle it | its own | `state rule`, the source as `--why`, then resume |
| A fact nobody has looked up | `Fact` | the fact path |
| Work the plan does not hold | `Scope` | in this PR is a re-plan; a follow-up is a `gh issue create` issue (`--label harness` where the repo has it), linked in the PR body's Follow-ups; either of the last two resumes without it |
| A choice the plan does not settle | `Design`, `Confirm` or `Security` | the answer that changes the plan is a re-plan; else resume |
| The same row or check 2 rounds in a row | `Stuck` | as for `Design`; a dropped row too |

Before `ready`, or a `READY` hand-back, `state pending` is empty: no question
goes on as prose in the PR body or a hand-back.

**Resume.** A worker that handed back is gone. Spawn a fresh worker of the
same role with its brief, the answer, the delta plan when there is one, and
"continue from commit `<sha>`: its body says what remains; when it says it
does not build, make it build first". A slice's successor works on the
slice's branch. The kernel reads `Remaining:` from the hand-back, not the
commit: a `READY` without it counts the slice done. Commits are never
reverted unless the user asks. The same question back in 2 rounds in a row, whatever the commit,
trips the stuck guard.

**Fact path.** One researcher per fact gap, its prompt holding what the
research step's task lists, with the question in it; it does not count against
Gather's. Write a delta plan: what the facts change. Run the refine passes
on it as Propose does, unless Low skips them. Record the fact and the delta in
the PR body, `state rule` the question, then resume. A fact that changes a
goal, a decision or an interface, or opens a choice someone else owns, is a
new question of that kind.

**Re-plan.** An answer that changes a goal, a decision or an interface, or a
review-lead's `plan wrong:` line you agree with: `state stop replan <why>`,
then do what it prints. On `STOP replan`, or sent on with the answer after
its `HANDBACK NEEDS_DECISION plan wrong`, start a new run in a fresh notes
directory, `state init --notes <dir>-replan-<n>`, `<dir>` your first notes
directory without its trailing `/`, plus the `--parent` and `--task`, or the
`--child`, of your first `state init` when it had them. The stopped run stays
stopped. Under a parent the new run is the task's next child, so it counts as
a try. Work on the same branch and PR, at the same Fuel: Gather for the
open question only, never re-asking what was just answered, then Propose and
confirm. Until the new run's plan is confirmed, its questions follow the
table again. The
new plan goes into the PR body; its `Considered options` stay in the plan.
Existing commits stay and the new plan adds commits on top; its review
starts again at round 1, so the re-review cap and the stuck guard reset.

## Stops

`state stop <reason> <why>` ends the run; `state next` then prints `STOP
<reason>`, or under a parent the `HANDBACK` line to send instead.

- `rounds`: a budget that stops ran out - Plan rounds or a 10x's Rounds
  (each a Fuel row), CI fixes 5. Tell the
  user what is left.
- `blocked` or `failed`: tell the user why, with the head SHA and what remains.
- `replan`: the Re-plan above.
