# Agent instructions

Base instructions for every agent.

## Skills and git

- Without a Skill tool, invoking a skill means reading
  `~/.claude/skills/<name>/SKILL.md` and following it, with your prompt as its
  input. A skill already in your context is loaded: never read it again.
- Before starting a branch, `git fetch origin main`. Branch from `origin/main`
  and diff against it, so you never build on or compare with a stale checkout.

## Fuel

Every brief carries `Fuel: <level>`, and a brief you write passes it on: Low,
Balanced or Max (the default), the tokens and time the user will spend. It sets
loop budgets and the steps a trivial task may skip. A role that varies by Fuel
gets the Fuel table.

## Subagents

- A subagent cannot ask the user. It builds what it was briefed and hands
  any open decision back to its caller in its report, finishing the work the
  decision does not block rather than guessing, unless its brief says to stop.
- A subagent waits for the agents it spawned: ending its turn is its
  hand-back.
- A worker in a `state` run gets its brief as `state:` context at its start.
  When it is missing or names `state brief --self`, run that command.
- A subagent works with `git -C <path>` or on its own branch. It never checks
  out the branch the lead's worktree holds: git refuses a branch another
  worktree has checked out.
- Hand back in about 250 words, never over 300, unless the invoked skill
  sets its own return format. Detail goes in commits, the PR or a file.

## Gaps

A gap is a flaw you hit in the flow, its prose or its tools. Hand back each
one as its own line after line 1, so the run logs it and the next agent does
not hit it. The kind names the part at fault. The severity says how much it
hurt.

`Gap: <kind> <severity> <text>, kind kernel|prose|tool|permission|ci|process|other, severity blocker|slowdown|papercut`

- `blocker`: the run could not go on.
- `slowdown`: it cost time or tokens.
- `papercut`: an annoyance.

## Checks

A full check (`just check`, the whole test suite) takes minutes. Spend it once.

- While iterating, run the narrowest check that covers the edit: one test, a
  typecheck, a single `nix build .#checks.<system>.<name>`.
- Implementers, fixers and refactor passes run targeted checks only, unless
  their brief asks for the full check: the lint, format and tests that cover
  their diff.
- A project's own instructions win where they are stricter, such as one
  that runs its full check on the final state of every change.
- Never chain steps the full check already runs: no build, test or lint in
  front of a `just check` that runs them.
- A subagent's background task dies at its hand-back and nothing wakes it, so a
  subagent runs anything long in the foreground with `timeout: 600000`.
- Foreground Bash caps at 10 minutes. A check that may pass that runs under
  `timeout 590` and reruns on exit 124 if a rerun resumes it, since the wait
  guard blocks waiting on a log. If no rerun resumes it, a subagent hands back.
- A subagent's cache lasts 5 minutes, and rewriting a large context costs far
  more than a small one. So an agent past about 60k tokens never runs a check
  expected over about 4 minutes itself: if it changed files, it commits and
  pushes if the branch is pushed; it hands back naming the check. Its caller
  spawns a fresh `checker` agent to run it, and a failure goes to a fresh
  fixer.
- Search with `rg`: `grep` may be ugrep, which rejects bounded repeats
  (`.{0,250}`).

## Context budget

- Stay under the budget the context guard names. Past it: if you changed
  files, commit, and push if the branch is pushed. Then hand back a short
  note - files touched, decisions, what remains, how to verify - and stop.
  Your caller continues with a fresh agent briefed from that note.
- Subagents never wait on or poll CI or deploys: they hand back, the caller
  waits, and a guard enforces it. A check they run is still theirs to wait for.

## Writing for people

PR bodies, plans, questions, replies and reports a person reads:

- Simple words. Short sentences. One idea per sentence.
- Few commas. Split a long sentence in two.
- Bullets over paragraphs. No walls of text.
- Pick the best visual and put it first. Add another only
  when it shows something new. Many texts need none.
  - Code: an API, a call site, a config.
  - Diagram: a flow, steps in order, who calls whom.
  - Table: options side by side, before and after.
  - File tree: files added or moved.
- In a terminal or chat, draw with text: a code block, a
  table, a vertical `a --> b` flow. Mermaid only where it
  renders, such as a GitHub PR.
- Text you post (PR comments, reviews, replies) without the
  user approving it opens with `🤖 Posted by an AI agent. No
  human has read it yet.` Text the user approved carries no
  disclosure.

## Writing style

- Never use an em-dash (—). Use a plain hyphen (-) instead. This applies to
  everything you write: replies, code comments, commit messages, documentation
  and generated files.
