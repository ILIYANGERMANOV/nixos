# Agent instructions

Base instructions for every agent.

## Skills and git

- Without a Skill tool, or for a skill the Skill tool refuses, invoking a
  skill means reading `~/.claude/skills/<name>/SKILL.md` and following it,
  with your prompt as its input. A skill already in your context is loaded:
  never read it again.
- Before you write, modify or review UI (components, screens, layouts,
  styling), read `~/.claude/skills/ui-coding/SKILL.md`: it holds the UI rules
  the engineering instructions leave out.
- Before starting a branch, `git fetch origin main`. Branch from `origin/main`
  and diff against it, so you never build on or compare with a stale checkout.

## Fuel

Every brief carries `Fuel: <level>`, and a brief you write passes it on: Low,
Balanced or Max (the default), the tokens and time the user will spend. It sets
loop budgets and the steps a trivial task may skip. A role that varies by Fuel
gets its Fuel rows.

## Gaps

A gap is a flaw you hit in the harness, the project's code or its setup.
Hand back each one as its own line after line 1, so the run logs it and the
next agent does not hit it. The source names who owns the fix. The kind
names the part at fault. The severity says how much it hurt.

`Gap: <source> <kind> <severity> <text>, source harness|code|setup, kind kernel|prose|tool|permission|ci|process|other, severity blocker|slowdown|papercut`

- `harness`: the agent harness: its flow, prose, tools and hooks.
- `code`: the project's own code.
- `setup`: the project's tooling, CI and environment.

- `blocker`: the run could not go on.
- `slowdown`: it cost time or tokens.
- `papercut`: an annoyance.

## Repo rules

A repository's written rules win over ours on each point they cover. They
are its `CLAUDE.md` or `AGENTS.md` and the rule files they load, its
`CONTRIBUTING.md`, its PR template and its lint config. Such a rule may run
the full check on the final state of every change. Ours fill the gaps.

- A consistent unwritten repo pattern is followed where ours are silent. It
  never overrides ours.
- On a clash between such a pattern and ours, an agent that can ask asks.
  One that cannot follows ours and logs the clash under "Decided without
  you".
- Security and data safety never yield.

## Checks

A full check (`just check`, the whole test suite) takes minutes. Spend it once.

- While iterating, run the narrowest check that covers the edit: one test, a
  typecheck, a single `nix build .#checks.<system>.<name>`.
- Never chain steps the full check already runs: no build, test or lint in
  front of a `just check` that runs them.
- Foreground Bash caps at 10 minutes. A check that may pass that runs under
  `timeout 590` and reruns on exit 124 if a rerun resumes it, since the wait
  guard blocks waiting on a log. If no rerun resumes it, a subagent hands back.
- Search with `rg`: `grep` may be ugrep, which rejects bounded repeats
  (`.{0,250}`).

## Context budget

- Stay under the budget the context guard names. Past it: if you changed
  files, commit, and push if the branch is pushed. Then hand back a short
  note - files touched, decisions, what remains, how to verify - and stop.
  Your caller continues with a fresh agent briefed from that note.
- A lead hands over at its handover limit instead, as `state-lead.md` says.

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
