# The review loop

The Review flow and Ship's CI fix. You drive the loop: a fresh review-lead
per round, a fixer between rounds. Round 1 is a child review run. Each
`pick.loop` spends one of your Fuel row's Re-reviews; the stuck guard ends the loop early. Never load
`pragmatic-review` yourself.

## Requirements

At confirm, record each requirement, your brief's included:
`state requirement add --source plan|decision|security "<text>"`. They are
the acceptance criteria plus what must hold where you are least sure of the
implementation. Each plan decision is one too, met only when the diff
follows it. A `Security-sensitive:` line adds `security-sensitive: <topics>`.
`requirements.md` in the notes directory is `state requirements`, then the
out-of-scope list as assumptions, in your words, so a deliberately skipped
edge case is not raised. A later review through `/chief` gets this file.

## Each round

At `spawn_review`, the review-lead's prompt is `state brief review-lead`,
filled in. Its `state init --parent` line starts a child review run, which
reviews your requirements and records its rows and verdicts. Its hand-back
settles your `review` await. With no hook, the lead's last `state next`
hands it back. If the await still waits once it returned, pipe its return
into `state handback review-lead --child <run>`.

A `re_review` is a worker pass, no run: `state brief review-lead`, then
"invoke `pragmatic-review` with: `--requirements <path> <PR> --fixes <sha>
Fuel: <level>`", `<sha>` the last return's `Reviewed head`. Its
requirements are a copy with a "finding N is fixed: <What and Impact>" line
per fixed row. A diff that
changes a skill gets your Fuel row's Skill dry run in round 1: a fresh
`subagent_type: reviewer` agent walks the skill on a toy task.

## Picking rows

You answer the questions by acting on the table yourself. Never reply to the
review agent with an action. Choose the rows worth fixing. Every surviving
house-rule row is fixed, or the reason for leaving it goes in the PR body.
When your Fuel row fixes only blockers (security, irreversible damage,
broken code), every other row goes in `## Follow-ups`, or in `Known gaps`,
with why, when ruled won't-fix. A Not met verdict
never does: `Not met always` below. `pick.loop` sends the chosen rows to a
fixer, then a `re_review`. `pick.final`, with no row chosen or no Re-review
left, goes on to describe, the final fixer. The first pick takes the child
review's verdicts and rows: `--row` keeps a subset, and a differing `--verdict`
is refused. A later pick records each live requirement's verdict,
`--verdict R<n>=met|not-met|unverified`, or is refused.

A row's `--row <label>` is a short slug you give its finding, such as
`null-email`, the same slug when that finding comes back: the stuck guard
compares labels. A recorded `re_review` hand-back is `re_review.rows`
even with no findings. An Unverified requirement is a verdict, never a
row: with no surviving Major and no Not met, `pick.final` with no `--row`, the Unverified one as `--verdict R<n>=unverified`.
`clean` is only for a re-review you record by hand that found nothing.

A return that starts `NEEDS_DECISION plan wrong` is a question: fix and
record no row, security included. A re-plan's round 1 finds the rows again.

## Final fixer

The loop's one exit, at every Fuel. One fixer gets R0 and the last review's
chosen rows, and nothing reviews it. Of those rows it fixes what is safe and
small. Security rows are always fixed, and blockers only when your Fuel row
says so, as Picking rows says. Every other surviving house-rule row or Major
row you do not fix goes in `## Follow-ups` when planned for later, or in
`Known gaps` when ruled won't-fix, with the reason. The fix's size
decides fix or record, never drop. A row that blocks the feature is a question.

R0 writes the full facts. V0 adds the visuals. S0 owns the shape.

## Not met always

A Not met verdict on a requirement or a plan decision never goes in
`## Follow-ups`, at any Fuel: `pick.loop` fixes it and a `re_review`
checks it. With no Re-review left, the final fixer fixes it. A Not met it
cannot fix is a question.

## Later rounds and the CI fix

A requirement a `--fixes` review answers "unchanged" keeps its latest verdict.
A fixer names what its fix touched on its report's `Touches:` line, which is
recorded with it. One that touches what your Fuel row's Full review of a
fix to names gets a review of the whole branch: no `--fixes`. So does an
implementer's CI fix with no `Touches:` line. A CI fixer also gets R0 when
its fix changes what the body says, in place after S0. A CI fix notifies
nobody: the next notification is on ready.
