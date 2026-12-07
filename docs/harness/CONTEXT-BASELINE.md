# Context baseline: first-turn tokens per job

The "before" numbers for issue [#612][i612]: how large each agent's
context is on its first API call, per job. A later change to briefs,
roles or instructions is measured against this table.

- [Static start context, before and after](#static-start-context-before-and-after)
  compares the files each agent loads at start, before and after the
  prose epic.
- [PROSE-GAPS-612.md](PROSE-GAPS-612.md) is the epic's prose gaps
  ledger: what happened to each gap.

## How it was taken

| | |
|---|---|
| Config | main `aaf67e57`, the config this box ran when the report was made |
| Window | session start `2026-11-03` to `2026-12-03` (ISO 8601, UTC) |
| Sessions | 241, with 3057 agents |
| Source | one box's Claude Code transcripts, aggregates only |

- **Unit**: first-turn input tokens, cache read and cache write included.
  `k` is thousands.
- **p50** is the median. **p90** is nearest rank, so it is a value that
  happened.
- **Parts**: instructions, skill listing and remainder are chars / 4 at
  p50. Remainder is tool schemas, base prompt and brief.
- **Job**: a subagent's job is `<role> <step>`, the step being the first
  `## <step>` heading of its brief. A brief with no such heading is its
  role alone. A lead's job is `main /<command>`, the first command typed in
  the session, else `main`.

Caveats:

- The window spans earlier configs too: sessions ran whatever main was
  current then. Compare per job, not the whole table.
- Small n rows are noise.
- A subagent's instruction files show 0 in `instructions` and land in
  `remainder`: the analyzer does not see them yet.
- `unknown` is a subagent with no metadata file; its role is not known.
- One `main` row named after an unrecognized command typed in one session
  was dropped, so its name leaks nothing.

## Regenerate

```sh
python3 programs/agents/analyze/analyze.py \
  --since 2026-11-03 --compare <change date>
```

Copy the `startup` section. `--compare` puts first-call context per job
before and after a date.

## First-turn context per job

| job | n | p50 | p90 | instructions | skill listing | remainder |
|---|--:|--:|--:|--:|--:|--:|
| `reviewer` | 962 | 13k | 13k | 0 | 0 | 13k |
| `researcher research` | 300 | 15k | 16k | 0 | 0 | 15k |
| `implementer implement` | 265 | 14k | 14k | 0 | 0 | 14k |
| `review-lead review` | 159 | 17k | 18k | 0 | 0 | 17k |
| `researcher` | 143 | 15k | 15k | 0 | 0 | 15k |
| `engineer` | 127 | 24k | 25k | 0 | 2k | 22k |
| `fixer fix` | 116 | 14k | 14k | 0 | 0 | 14k |
| `refactorer refactor` | 92 | 16k | 17k | 0 | 0 | 16k |
| `fixer describe` | 84 | 14k | 14k | 0 | 0 | 14k |
| `fixer` | 75 | 13k | 14k | 0 | 0 | 13k |
| `probe-child` | 72 | 5k | 5k | 0 | 0 | 5k |
| `fixer simplify_pr` | 71 | 13k | 13k | 0 | 0 | 13k |
| `main` | 71 | 27k | 63k | 7k | 2k | 20k |
| `researcher simplify_plan` | 61 | 10k | 15k | 0 | 0 | 10k |
| `checker` | 38 | 7k | 7k | 0 | 0 | 7k |
| `main /probe-live` | 36 | 19k | 21k | 0 | 2k | 17k |
| `probe-grandchild` | 35 | 3k | 3k | 0 | 0 | 3k |
| `implementer` | 34 | 14k | 15k | 0 | 0 | 14k |
| `main /stats` | 33 | 64k | 67k | 4k | 3k | 57k |
| `fixer visual` | 31 | 13k | 13k | 0 | 0 | 13k |
| `review-lead` | 28 | 13k | 18k | 0 | 0 | 13k |
| `main /engineer` | 27 | 74k | 77k | 9k | 2k | 64k |
| `main /deploy` | 20 | 64k | 69k | 4k | 3k | 57k |
| `researcher standards_plan` | 18 | 15k | 15k | 0 | 0 | 15k |
| `reviewer align_plan` | 18 | 13k | 13k | 0 | 0 | 13k |
| `general-purpose` | 16 | 13k | 13k | 0 | 2k | 11k |
| `review-lead re_review` | 12 | 18k | 18k | 0 | 0 | 18k |
| `implementer implement_slice` | 11 | 14k | 14k | 0 | 0 | 14k |
| `main /chief` | 11 | 72k | 74k | 5k | 2k | 65k |
| `main /poweroff` | 11 | 67k | 68k | 7k | 3k | 56k |
| `main /10x-engineer` | 10 | 75k | 82k | 7k | 2k | 67k |
| `refactorer` | 8 | 16k | 16k | 0 | 0 | 16k |
| `unknown implement` | 8 | 14k | 14k | 0 | 0 | 14k |
| `fixer fix_pr` | 6 | 13k | 14k | 0 | 0 | 13k |
| `fixer simplify` | 5 | 13k | 13k | 0 | 0 | 13k |
| `main /architect` | 5 | 71k | 77k | 9k | 2k | 61k |
| `main /clear` | 5 | 36k | 83k | 7k | 2k | 27k |
| `claude` | 4 | 48k | 48k | 5k | 2k | 41k |
| `unknown research` | 4 | 15k | 16k | 0 | 0 | 15k |
| `omitter` | 3 | 3k | 3k | 0 | 0 | 3k |
| `main /start-repo` | 2 | 63k | 63k | 4k | 3k | 57k |
| `Explore` | 1 | 38k | 38k | 0 | 2k | 36k |
| `fixer rebase` | 1 | 13k | 13k | 0 | 0 | 13k |
| `main /final-review` | 1 | 67k | 67k | 5k | 2k | 59k |
| `main /probe-lead` | 1 | 20k | 20k | 0 | 2k | 18k |
| `main /usage` | 1 | 65k | 65k | 5k | 2k | 58k |
| `probe-agent` | 1 | 2k | 2k | 0 | 0 | 2k |
| `probe-stopped` | 1 | 3k | 3k | 0 | 0 | 3k |
| `unknown` | 1 | 25k | 25k | 0 | 2k | 23k |
| `web-fetch` | 1 | 4k | 4k | 0 | 0 | 4k |

## Static start context, before and after

The size of the files each agent loads at start, built from the config
at two revs. Measured on `2026-12-07` (ISO 8601).

| | |
|---|---|
| Before | `aaf67e57`, the config m1's table above ran |
| After | epic/prose `288336d6`, the prose epic with every task merged but m2; m2's own edits change no row |
| Source | `.#checks.x86_64-linux.claude-config.report` at each rev, the report `just skill-budget` prints |

- **Unit**: tokens as `ceil(bytes / 4)` of the built files. Bytes / 4
  undercounts Claude's tokenizer, more so on code and tables. Read the
  deltas, not the absolute values.
- **Role**: what one subagent role loads: the instructions every role
  shares, its own role file and the SKILL.md of each skill it preloads.
- **Lead flavor**: a lead's `~/.claude/CLAUDE.md` plus its skill
  listing.
- Left out: tool schemas, the base system prompt, the brief and the
  agent frontmatter (75 tokens or less each). Tool schema cuts, such as
  [t1][p629], do not show here.

Method change in [`639c2c35`][c639]: the report split the instructions
every role shares into its own `shared` line.

- Before, a role's row was shared instructions + role file + preloaded
  skills + the references it reads. Only `reviewer` and `review-lead`
  had reads, so their before rows count more than their after rows.
- After, a role's row is role file + preloaded skills. The table below
  adds `shared` (1905) back.
- So: before `<role>` against after `<role>` + `shared`.

Not comparable with m1's transcript table above. That table is
first-turn tokens from real sessions: it holds what this one leaves
out. The transcript numbers after the epic deploys are
[#757][i757]. A static snapshot checked in CI is [#755][i755].

### Per role

`new` is a role the epic added: it has no before row.

| role | before | after | delta | change |
|---|--:|--:|--:|--:|
| `align-plan` | new | 7527 | | |
| `blockers-reviewer` | new | 10649 | | |
| `checker` | 1658 | 2211 | +553 | +33% |
| `ci-fixer` | new | 7554 | | |
| `data-model-reviewer` | new | 8984 | | |
| `engineer` | 9702 | 11530 | +1828 | +19% |
| `fixer` | 5200 | 7423 | +2223 | +43% |
| `house-rules-reviewer` | new | 8795 | | |
| `implementer` | 5361 | 7585 | +2224 | +41% |
| `pr-describer` | new | 9751 | | |
| `pr-simplifier` | new | 9600 | | |
| `pr-visualizer` | new | 9509 | | |
| `qa-evidence` | new | 7549 | | |
| `qa-planner` | new | 8274 | | |
| `qa-runner` | 4914 | 5523 | +609 | +12% |
| `refactorer` | 7701 | 8679 | +978 | +13% |
| `regressions-reviewer` | new | 9094 | | |
| `requirement-reviewer` | new | 9595 | | |
| `researcher` | 6257 | 7871 | +1614 | +26% |
| `review-lead` | 13150 | 16589 | +3439 | +26% |
| `reviewer` | 8801 | 8628 | -173 | -2% |
| `scream-reviewer` | new | 8622 | | |
| `simplify-plan` | new | 7511 | | |
| `skill-dry-run` | new | 7639 | | |
| `spike` | new | 7724 | | |
| `standards-plan` | new | 8624 | | |
| `tenx-audit` | new | 7535 | | |
| `tests-reviewer` | new | 9460 | | |

The repository's own `CLAUDE.md`, which every agent here loads: 1823
before, 1816 after.

### Per lead flavor

| flavor | before | after | delta | change |
|---|--:|--:|--:|--:|
| `claude` | 8062 | 8754 | +692 | +9% |
| `claude-all` | 8062 | 8754 | +692 | +9% |
| `claude-factory` | 8549 | 9099 | +550 | +6% |
| `claude-ts` | 8062 | 8754 | +692 | +9% |
| `claude-web-ui` | 8062 | 8754 | +692 | +9% |

Parts, before to after:

- Instructions: 6621 to 8021; `claude-factory` 7019 to 8366.
- Skill listing: 1441 to 733; `claude-factory` 1530 to 733.

### Reading it

- Static start context grew for every role that existed before, except
  `reviewer`. Leads grew 6-9%: the skill listing halved, the
  instructions grew more.
- These are files, not sessions. Whether an agent's first turn got
  smaller overall is [#757][i757]'s question.

### Regenerate

```sh
nix build --no-link --print-out-paths \
  "git+file://$PWD?rev=<rev>#checks.x86_64-linux.claude-config.report" |
  xargs cat
```

[i612]: https://github.com/ILIYANGERMANOV/nixos/issues/612
[i755]: https://github.com/ILIYANGERMANOV/nixos/issues/755
[i757]: https://github.com/ILIYANGERMANOV/nixos/issues/757
[p629]: https://github.com/ILIYANGERMANOV/nixos/pull/629
[c639]: https://github.com/ILIYANGERMANOV/nixos/commit/639c2c35
