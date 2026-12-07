# The review loop

The Review flow and Ship's CI fix. You drive the loop: a fresh review-lead
per round, a fixer between rounds. Round 1 is a child review run. Each
`pick.loop` spends one of the Re-reviews your Fuel rows allow; the stuck
guard ends the loop early. Never review the code yourself.

## Requirements

At confirm, or at draft in a `--plan parent_decided` child run, which has
no confirm, record each requirement, your brief's included:
`state requirement add --source plan|decision|security "<text>"`. They are
the acceptance criteria plus what must hold where you are least sure of the
implementation. Each plan decision is one too, met only when the diff
follows it. A `Security-sensitive:` line adds `security-sensitive: <topics>`.

## Each round

At `spawn_review`, the review-lead's prompt is `state brief review-lead`,
filled in. Its `state init --parent` line starts a child review run and
records your spawn: record none. The child reviews your requirements,
read with `state requirements`, and records its rows and verdicts.

- **Its own worktree.** The review-lead runs the init line as written,
  from any directory: it starts with `cd <your worktree> &&`. `state`
  gives the child a worktree of its own, prints `cd <path>`, and removes
  it once the child hands back or stops. Add none yourself.
- **The plan's path** goes in the prompt: its Out of scope and Trade-offs
  & gaps are the child's assumptions. Hand it no requirements file.
- **`<dir>`** is a fresh notes dir per child run, never yours or an earlier
  child's: a finished run's dir starts no other run.
  `/tmp/review-<owner>-<repo>-<PR>-<head short sha>/` fits, plus `-2` for a
  second child at the same head.
- **Spawn it** in the background where your `SPAWN` lines say
  `background: yes`, then end your turn as `review` says. As a subagent,
  in the foreground: your background child dies at your hand-back.

Its hand-back settles your `review` await. With no hook, the lead's last
`state next` hands it back. If the await still waits once it returned, pipe
its return into `state handback review-lead --child <run>`. `<run>` is the
child's run id: its `state init` prints it, and its return names it.

A `re_review` is a review-lead with no run: its prompt is "`<PR> --fixes
<sha>`, `Fuel: <level>`, `Tier: <tier>`, requirements file `<path>`",
`<sha>` the last return's `Reviewed head`, `<tier>` the first review's. Write `<path>` fresh each pass:
`state requirements`, a line naming the plan's path for assumptions, then a "finding N is fixed: <What and Impact>" line
per fixed row. A diff that
changes a skill gets a dry run in round 1, as your Skill dry run row says: one fresh
`subagent_type: skill-dry-run` agent, given every changed skill's path and the branch,
walks each on a toy task. The first
pick refuses rows the child did not find: the dry run's go in the fixer's
brief.

## Picking rows

**The first pick** is the child's judgement. Record `pick.loop` or
`pick.final` with no `--row` or `--verdict`: it takes all the child's rows
and verdicts. `--row` keeps a subset; a differing `--verdict` is refused.
A clean child has no rows: `pick.final`, with no Not met (or no Re-review
left).

**A later pick**, after a `re_review`, is yours. You answer the questions by
acting on the table yourself. Never reply to the review agent with an
action. Choose the rows worth fixing, and record each live requirement's
verdict, `--verdict R<n>=met|not-met|unverified`, or the pick is refused.

**At every pick**, every surviving house-rule row is fixed, or the reason for
leaving it goes in the PR body. When your Re-reviews row fixes only blockers
(security, irreversible damage, broken code), the first pick's `--row`
keeps only those. Every other row becomes a follow-up issue, linked in
`## Follow-ups`, or goes in `Known gaps`, with why, when ruled won't-fix. A Not met verdict never does:
`Not met always` below. `pick.loop` sends the chosen rows to a fixer,
then a `re_review`. `pick.final`, with no row chosen and no Not met, or
no Re-review left, goes on to describe: Final rows below.

A row's `--row <label>` is a short slug you give its finding, such as
`null-email`, the same slug when that finding comes back: the stuck guard
compares labels. A recorded `re_review` hand-back is `re_review.rows`
even with no findings. An Unverified requirement is a verdict, never a
row: with no surviving Major and no Not met, `pick.final` with no `--row`, the Unverified one as `--verdict R<n>=unverified`.
`clean` is only for a re-review you record by hand that found nothing.

A return that starts `NEEDS_DECISION plan wrong` is a question: fix and
record no row, security included. A re-plan's round 1 finds the rows again.

## Final rows

The loop's one exit, at every Fuel. At describe, one pr-describer gets R0
and the last review's chosen rows, and nothing reviews it. Of those rows it fixes what is safe and
small. Security rows are always fixed, and blockers only when your Re-reviews row
says so, as Picking rows says. Every other surviving house-rule row or Major
row you do not fix becomes a follow-up issue, linked in `## Follow-ups`,
when planned for later, or goes in `Known gaps` when ruled won't-fix, with
the reason. The fix's size
decides fix or record, never drop. A row that blocks the feature is a question.

R0 writes the full facts. Then a pr-visualizer adds the visuals, row V0,
and a pr-simplifier owns the shape, row S0.

## Not met always

A Not met verdict on a requirement or a plan decision never goes in
`## Follow-ups`, at any Fuel: `pick.loop` fixes it and a `re_review`
checks it. With no Re-review left, the pr-describer fixes it. A Not met it
cannot fix is a question.

## Later rounds and the CI fix

A requirement a `--fixes` review answers "unchanged" keeps its latest verdict.
A fixer names what its fix touched on its report's `Touches:` line, which is
recorded with it: `interface`, `data-model`, `auth` or `none`, never a file. One that touches what your Full review of a fix to
row names gets a review of the whole branch: no `--fixes`. So does an
implementer's CI fix with no `Touches:` line. The ci-fixer edits the body
in place when its fix changes what the body says. A CI fix notifies
nobody: the next notification is on ready.
