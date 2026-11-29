---
name: bump-versions
description: Bumps every dependency of this repository in one PR, with no regressions - every flake input, the open dependabot PRs, the dependabot npm files and the GitHub Action pins, each at its latest stable. Reads the whole upstream changelog range and the current docs of each agent harness (Claude Code, then OpenCode), maps every change to our files, then proves the bump with the cache guards, the hook probes and old-vs-new binary probes of every mapped change. On a regression it fixes our backend, else falls back to the npm stable version. Writes the PR body with the probe lines and a change table, and closes the superseded dependabot PRs after the merge. Use when the user asks to update or bump the versions in this repository.
disable-model-invocation: true
argument-hint: "[inputs or PRs to focus on] [tips]"
---

# Bump versions

Bump everything to its latest stable in one PR, and prove nothing regressed.
`$ARGUMENTS` (may be empty): inputs or PRs to focus on, or tips.

Read `.claude/rules/dependency-updates.md` first. It holds the facts this
skill relies on and does not repeat:

- why `nixpkgs` tracks the darwin channel,
- the cache guards and their denylist,
- the dependabot groups,
- the hook probes and the PR-body lines they print.

Keep evidence in one notes directory under `/tmp`. Write each finding with its
source, so the PR body can cite it.

## 1. Take stock

- List the open dependabot PRs: `gh pr list --author app/dependabot`. Note
  what each one bumps and whether its CI is red.
- List every flake input and its locked rev (`flake.lock`). Note pins that
  stay on purpose, such as an input held to a tag.
- For each agent harness, find the old and the new version. `llm-agents`
  pins them: read `packages/<name>/hashes.json` at the locked rev and at
  upstream head (`gh api repos/numtide/llm-agents.nix/contents/...?ref=<rev>`).
- Check the npm dist-tags of Claude Code:
  `curl -s https://registry.npmjs.org/-/package/@anthropic-ai/claude-code/dist-tags`. Note the `stable` version: it is the fallback in step 5.

## 2. Read every change, per harness

Do Claude Code first, then OpenCode.

- Read the whole changelog range from the old to the new version. Every line,
  not a keyword scan: a renamed key hides in a line about something else.
- Read the current docs for the surfaces we use: hooks, settings,
  permissions, skills, managed settings, statusline, Remote Control.
- Map each change to our files with `rg`. Keep a table: change, our file,
  effect (none, improves, breaks), how to prove it.
- Search the upstream issues for regressions in the new versions that touch
  a surface we use.

A change with an effect on us gets a probe in step 4.

## 3. Bump

- `nix flake update`. Keep the inputs that stay on purpose.
- Apply the dependabot npm bumps by hand, then recompute the pnpm hash. The
  rule file says how the workflow does it.
- Pin each GitHub Action to its latest stable release: the full SHA plus a
  `# vX.Y.Z` version comment. Read the release notes for breaking changes.
- Fix what the bumps break, such as a new type error. Each fix is its own
  commit.

## 4. Prove it

- Run both cache guards. Evaluate `macos-work` too: no guard covers it.
- Evaluate every host: the Macs, the factories and the other NixOS hosts.
- Run `just probe-agents-hooks --live`. Run the offline probe too where the
  machine allows it. The rule file says where it does not.
- Probe every change you mapped in step 2 on the old and the new binary, side
  by side. `${CLAUDE_SKILL_DIR}/references/probe-surfaces.md` lists the
  surfaces and how to probe each one.
- Run the OpenCode checks: `nix build --no-link .#checks.x86_64-linux.opencode
  .#checks.x86_64-linux.opencode-headless`.
- Run the full check once, on the final state.

## 5. On a regression

1. Fix our backend: read the docs, probe the new behavior, change our code to
   match it. Prove the fix with the same probe that failed.
2. If that fails, fall back. Pin `llm-agents` to the newest rev whose
   Claude Code is the npm `stable` version from step 1. Say why in the PR.

Never weaken a probe or a check to pass.

## 6. The PR

- One PR for all bumps. It supersedes the dependabot PRs: name each one.
- The body holds:
  - a table of old and new versions,
  - the change table from step 2, with the proof of each row,
  - each probe summary line the rule file asks for, and the live table,
  - the old-vs-new probe results.
- After the merge, close each superseded dependabot PR with a comment naming
  the merged PR.
