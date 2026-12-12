# The review loop

The Review flow and Ship's CI fix. You drive the loop: a fresh review-lead
per round, fix slices between rounds. Round 1 is a child review run. Never
review the code yourself.

## Requirements

At confirm, record each requirement, your brief's included:
`state requirement add --source plan|decision|security "<text>"`. A child
run whose task its parent marked `--plan parent_decided` (`state task add`
or `state task change`) has no confirm: it records them at draft. They are
the acceptance criteria plus what must hold where you are least sure of the
implementation. Each plan decision is one too, met only when the diff
follows it. A `Security-sensitive:` line adds `security-sensitive: <topics>`.

## Each round

The child review run reviews your requirements, read with `state
requirements`, and records its rows and verdicts.

- **Its own worktree.** `state` gives the child a worktree of its own and
  removes it once the child hands back or stops. Add none yourself.
- **The plan's path** goes in the prompt: its Out of scope and Trade-offs
  & gaps are the child's assumptions. Hand it no requirements file.
- **Your research** reaches the child by `state`. Your gather and derisk
  researchers' hand-backs become its code context and pre-mortem; a loop
  with none leaves the child to research it. Paste no research or derisk
  notes into its prompt.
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
`<sha>` the last return's `Reviewed head`, `<tier>` the first review's:
the child run records it at `review_plan`: read it in `state dump <child run>`. Write `<path>` fresh each pass:
`state requirements`, a line naming the plan's path for assumptions, then a "finding N is fixed: <What and Impact>" line
per fixed row.

A diff that changes a skill gets a dry run in round 1, as your Skill dry run
row says: one fresh `subagent_type: skill-dry-run` agent, given every changed
skill's path and the branch, walks each on a toy task. Spawn it with the
child review, in the same mode. If the child hands back first, record no
pick and end your turn: the dry run's hand-back wakes you. The pick refuses rows the child did not find, so the
dry run's findings ride along. At a `pick.loop` they go in a fix slice's brief. A slice needs one
picked flag, so with no picked problem the pick is `final`, and they go to
the pr-describer with the final rows.

## Picking rows

**The first pick** is the child's judgement, as `state next` says: `--row`
keeps a subset; a differing `--verdict` is refused.

**A later pick**, after a `re_review`, is yours. You answer the questions by
acting on the table yourself. Never reply to the review agent with an
action. Choose the rows worth fixing, and record each live requirement's
verdict, `--verdict R<n>=met|not-met|unverified`, or the pick is refused.

**At every pick**, every surviving house-rule row is fixed, or the reason for
leaving it goes in the PR body. When your Re-reviews row says blockers and Not
met fixed only, the first pick's `--row` keeps only the blockers (security,
irreversible damage, broken code). Final rows says where every other row goes. A Not met
verdict never goes there: `Not met always` below.

At the first pick, a `--row <label>` is the child's finding id from its
hand-back, such as `1.blockers.1`. At a later pick, it is a short slug you
give its finding, such as `null-email`. Give it the same slug when that
finding comes back: the stuck guard compares labels. A recorded `re_review` hand-back is `re_review.rows`
even with no findings. `clean` is only for a re-review you record by hand that found nothing.

A return that starts `NEEDS_DECISION plan wrong` is a question: fix and
record no row, security included. A re-plan's round 1 finds the rows again.

## Fix slices

A `pick.loop` sends the picked problems to fix slices: its Not met
requirements and its `--row` findings. At the first pick only, no `--row`
picks all the child's findings. Add the slices before you record it, one
flag per problem, one flag at least:
`state slice add <id> [--row <label>]... [--unmet R<n>]... "<brief>"`,
such as `--row 1.tests.1 --row 1.tests.2 --unmet R4`. The brief holds each
finding's `path:line`, problem and fix, and each Not met requirement's
text.

- Each picked problem sits in exactly one slice, or `pick.loop` is refused.
- 2 problems or fewer take one slice.
- Problems that edit the same files share a slice. The rest split, so the
  fixers run in parallel.
- `pick.final` is refused while a fix slice is live.

Each slice runs as SKILL.md's Implement says: its own worktree and branch
off the PR branch. Paste `state brief fixer --slice <id>` output into every
fixer's prompt, as for an implementer, never an id line alone. Merge each
done slice into the PR branch and push it. Then run
`state slice merged <id> <sha>`, with the PR branch head's full sha after
the merge. Once all merged, record the PR head, the full sha:
`state record fix.done <sha>`. The kernel records the union of the round's
fixers' `Touches:` lines with it.

## Final rows

The loop's one exit, at every Fuel. At describe, one pr-describer gets R0
and the last review's chosen rows, and nothing reviews it. Of those rows it fixes what is safe and
small. Security rows are always fixed. Under a limited Re-reviews row,
it fixes only what Picking rows keeps. Every other surviving
house-rule or Major row left for later becomes a follow-up issue, linked in `## Follow-ups`. One ruled won't-fix goes in
`Known gaps`, with the reason. The fix's size
decides fix or record, never drop. A row that blocks the feature is a question.

## Not met always

A Not met verdict on a requirement or a plan decision never goes in
`## Follow-ups`, at any Fuel: `pick.loop` fixes it and a `re_review`
checks it. With no Re-review left, the pr-describer fixes it. A Not met it
cannot fix is a question.

## Later rounds and the CI fix

A requirement a `--fixes` review answers "unchanged" keeps its latest verdict.
A `re_review` runs after the last fix slice merged, so its `--fixes`
range holds every fixer's commits. A fix round whose recorded `Touches:` union
names what your Full review of a fix to row names gets a review of the
whole branch: no `--fixes`. So does an implementer's CI fix with no
`Touches:` line. At `re_review`, `state next` prints the round's union and
the review it calls for. A CI fix notifies nobody: the
next notification is on ready.
