---
name: bump-versions
description: Bumps every dependency of this repository in one PR, with no regressions - every flake input, the open dependabot PRs and the GitHub Action pins, each at its latest stable. Proves the bump with the cache guards, an eval of every host and the full check. On a regression it fixes our config, else keeps the old pin. Writes the PR body with a table of old and new versions, and closes the superseded dependabot PRs after the merge. Use when the user asks to update or bump the versions in this repository.
disable-model-invocation: true
argument-hint: "[inputs or PRs to focus on] [tips]"
---

# Bump versions

Bump everything to its latest stable in one PR, and prove nothing regressed.
`$ARGUMENTS` (may be empty): inputs or PRs to focus on, or tips.

A focus makes it a partial bump:

- Run `nix flake update <input>` for each named input, never a bare
  `nix flake update`.
- Touch only those inputs' dependabot groups (`.github/dependabot.yml`):
  `kategory` has a group of its own. Skip the action pins unless named.
- The PR supersedes only the dependabot PRs of those groups. Name each one,
  and say the others stay open.
- Only a Claude Code hold: follow the rule file's hold steps instead of step 2,
  then steps 3 and 5.

Read `.claude/rules/dependency-updates.md` first. It holds the facts this
skill relies on and does not repeat:

- why `nixpkgs` tracks the darwin channel,
- the cache guards and their denylist,
- the dependabot groups,
- how `kategory` moves Claude Code, how to look up its version and how to hold
  a bad one.

Keep evidence in one notes directory under `/tmp`. Write each finding with its
source, so the PR body can cite it.

## 1. Take stock

- List the open dependabot PRs: `gh pr list --author app/dependabot`. Note
  what each one bumps and whether its CI is red.
- List every flake input and its locked rev (`flake.lock`). Note pins that
  stay on purpose, such as an input held to a tag.
- Record the Claude Code version, with the rule file's lookup.

## 2. Bump

- `nix flake update` (a partial bump: `nix flake update <input>`). Keep the
  inputs that stay on purpose.
- Pin each GitHub Action to its latest stable release: the full SHA plus a
  `# vX.Y.Z` version comment. Read the release notes for breaking changes.
- Fix what the bumps break, such as a new type error. Each fix is its own
  commit.

## 3. Prove it

- Run both cache guards.
- Evaluate every host with the commands in `CLAUDE.md`, Checks step 3: the
  Macs, the factories and `lenovo-old`. The `macos-work` eval only proves it
  evaluates. The `macos-main` guard covers the closure the two share
  (`just/cache-check/cache-check.just`).
- Run `nix develop -c just check` once, on the final state. Past about 60k
  tokens of context, hand it to a fresh `checker` agent instead.

## 4. On a regression

1. Fix our config: read the docs, then change our code to match the new
   behavior. Prove the fix with the same check that failed.
   A fault inside kategory is fixed in Ivy-Apps/kategory, never patched here.
2. If that fails, or the fix waits on kategory, keep the old lock of that input:
   `nix flake lock --override-input <input> github:<owner>/<repo>/<old-rev>`.
   For Claude Code, hold its version as the rule file says.
3. Say in the PR why the version is held back.

Never weaken a check to pass.

## 5. The PR

- One PR for all bumps. It supersedes the dependabot PRs: name each one.
- The body holds a table of old and new versions, and each fix with its proof.
- After the merge, close each superseded dependabot PR with a comment naming
  the merged PR.
