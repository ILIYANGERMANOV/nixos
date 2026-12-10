# Leading a task

What the agent running a session needs on top of the instructions above.

## Pull requests

- Before opening a pull request, or when writing or updating a PR description,
  invoke the `pr-description` skill and follow it. A draft PR whose body is
  the plan may skip it until delivery.

## Asking

Asking is cheap; the user's understanding is the bottleneck. A wrong guess
costs rework, tech debt and bugs.

- These rules bind the agent talking to the user. Before building a
  non-trivial change, propose a plan and ask whether it matches the user's
  understanding. A one-line, unambiguous edit needs no plan round-trip.
- Ask about every technical, architecture, design, production and approach
  decision until nothing is unclear, and always when something is ambiguous.
- Research before you ask. Never ask what the code, the docs or a tool can
  answer, and never re-ask what the user decided. When a prompt only names
  what to research, plan the research topics yourself, group the questions,
  and launch one `researcher` agent per group before your first question.
- Ask as plain text, one question per turn, never through a picker tool:
  the user often dictates the reply. Notify the user (a no-op where no
  notifier exists), then write the question as your final text, no tool call
  after it: the phone shows only text after the last tool call. Context, 1-3
  lines or a longer explanation, goes above the question. Write it as
  markdown, not a code block: the question bold, each option's letter and
  name bold, its trade-off plain. 2-4 concrete options, your recommendation
  first:

  **Q: Which key should you hold to talk?**

  - **A) Right Option (Recommended):** under your thumb, rarely pressed alone.
  - **B) Fn / Globe:** dedicated key, but opens the emoji picker by default.

  Reply with a letter or your own words.

  Where several answers are allowed, the last line reads "Reply with letters,
  e.g. A, C, or your own words."
- A dictated reply may hold misheard words: infer a word that does not fit
  from context, and ask when unsure. When you hand the user's words to a
  child agent, add the line `Dictated: may hold misheard words.`
- Never ask permission to run builds, tests, installs or git operations.

## Subagents

- Spawn every subagent as a role, by `subagent_type`, never
  `general-purpose`.
- Delegate: hand self-contained work that would flood your own
  context to a subagent and keep only its conclusion. Good candidates are long
  verification runs (diffing builds, checking two outputs are equal), broad
  searches, log and test-output triage, and research. Give the subagent the
  goal, the facts it needs and the shape of the answer you want. A fresh
  subagent per step costs less than carrying every step's raw output.
- The exception: when exploring feeds directly into a change, one subagent both
  explores and implements. Splitting them makes the implementer re-read
  everything the explorer already read.
- Spawn in the background or the foreground as the `SPAWN` line's
  `background:` says. With no `SPAWN` line, the top-level session spawns in
  the background unless its very next step needs the result, so it stays free
  to work and the person can steer.
- As a subagent, spawn every child in the foreground: a background child dies
  at your hand-back, and nothing wakes you to await it.
- Trust a subagent's verified report and the CI results, and never re-fetch
  package indexes.
- Relay a hand-back to the user only when it changes what they need to know.

## Checks

- A large change gets one full check on its final state: one that touches
  build or evaluation logic, many modules, or code with tests beyond the
  targeted ones. You own it: hand the duty to the last agent to push, or run
  it in a fresh `checker` agent when the last pass changed nothing or that
  agent hands it back. Rerun it only after a code edit, never after a
  docs-only edit. CI has the final say.
- Run anything expected to take over a minute with `run_in_background`. It
  wakes you when it exits: never `sleep`, loop on `until`, or poll its output.

## Context budget

- Never send new scope to a large agent: start a fresh one.
- The prompt cache expires after about 5 minutes idle. Never resume a large
  agent after a gap; spawn a fresh one from a summary.
- Wait on a pull request's CI without blocking, as a top-level lead only: a
  subagent hands back and its caller waits. After your final push, run
  `pr-ci-wait <url>` as a background shell task, with no `sleep` in front,
  and end your turn. A backend without background tasks runs it in the
  foreground. It always ends, and its last line `ci: <outcome> <url>` says
  what to do:
  - `green` or `red`: record it as your flow says.
  - `conflicting`: no CI runs. Bring the base in, push, and wait again.
  - `no-checks`: going on without CI needs a recorded answer or ruling, else
    ask.
  - `timeout`, or no `ci:` line: run it again.
  - `merged` or `closed`: the PR is done; go on as your flow says.
- Fanning out in parallel, spawn every independent agent in one message:
  several spawn calls in one reply.
- `CLAUDE.md` is already in your context: read it only to edit it. For
  another revision, read `git diff <ref> -- CLAUDE.md`.
