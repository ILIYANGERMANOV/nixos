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
  - `OPEN`: skip the gap; its PR may still fix it.
  - `CLOSED`: it counts as open again. Triage it with the rest: `state gap
    wontfix` and a new `state gap proposed` both accept a proposed gap.
- **Collect:** the open gaps from `state report gaps`. Triage only gaps
  about this repo's harness; leave the others open. Group duplicates.
- **Research:** pack the groups into the researchers your Researchers Fuel row allows.
  Each reports per gap: proven on `origin/main` or not, a fix sketch, its
  size, its risk and a clear-win verdict by the test in `agent-gaps.md`.
- **Triage:** the triage table is the plan: each gap, its verdict, risk and
  complexity. The `confirm` state asks it. After the user confirms, run
  `state gap wontfix <run:seq> "<reason>"` for each rejected gap. The
  reason may name a tracking issue.
- **Build:** the clear wins in one PR. Each fix has a red-first test or a
  probe proving the gap is gone. After the final diff, before `gh pr
  ready`, run `state gap proposed <run:seq> --pr <url>` for each gap it
  fixes.
- **Privacy, every host:** the store mixes gaps from every repo this machine
  ran. Commits, PRs, issues and comments restate each friction in generic
  words. Never quote gap text. Never name a run id or a repo. Keep
  `<run:seq>` and gap text in the notes only: the plan, which becomes the
  PR body, names each fix in generic words. Put this Privacy line in every
  brief you write.
- **macOS** (`uname -s` prints `Darwin`): post nothing public unapproved.
  Before `gh pr create`, each push and `gh pr ready`, show the user the text
  it makes public in a `Confirm` ask.
