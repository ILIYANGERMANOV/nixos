---
name: close-gaps
description: Closes the agent gaps recorded in the state store with one incremental, net-positive PR. Reconciles the gaps already proposed, researches each open gap on origin/main, triages them with the user and builds only the clear wins, each with a red-first test or probe. Restates every gap in generic words in public text. Use when the user asks to close, sweep or fix the recorded agent gaps.
disable-model-invocation: true
argument-hint: "[Fuel: low|balanced|max]"
---

# Close gaps

Load the `engineer` skill with the Skill tool and follow it, with this brief.
A typed `/close-gaps` starts no run, so loading `engineer` does.
`$ARGUMENTS` (may be empty) carries the Fuel.

## Brief

- **Goal:** one incremental, net-positive PR per run. Read
  `.claude/rules/agent-gaps.md` and follow it with the kernel's rules. When
  a verdict is not obvious, triage it with the user.
- **Reconcile first:** for each `proposed` gap in `state report gaps`, run
  `gh pr view <url> --json state`.
  - `MERGED`: `state gap fixed <run:seq> --pr <url>`.
  - `CLOSED`: triage the gap again.
- **Collect:** the open gaps from `state report gaps`. Group duplicates.
- **Research:** one researcher per group. It reports: proven on
  `origin/main` or not, a fix sketch, its size, its risk and a clear-win
  verdict by the test in `agent-gaps.md`.
- **Triage:** show the user a table: each gap, its verdict, risk and
  complexity. Not a clear win: `state gap wontfix <run:seq> "<reason>"`. The
  reason may name a tracking issue.
- **Build:** the clear wins in one PR. Each fix has a red-first test or a
  probe proving the gap is gone. Once the PR opens, run
  `state gap proposed <run:seq> --pr <url>` for each gap it fixes.
- **Privacy, every host:** the store mixes gaps from every repo this machine
  ran. Commits, PRs, issues and comments restate each friction in generic
  words. Never quote gap text. Never name a run id or a repo.
- **macOS** (`uname -s` prints `Darwin`): show the user every public text
  first. Post nothing public until they approve it.
