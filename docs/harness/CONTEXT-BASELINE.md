# Context baseline: first-turn tokens per job

The "before" numbers for issue #612: how large each agent's context is
on its first API call, per job. A later change to briefs, roles or
instructions is measured against this table.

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
python3 programs/agents/skills/custom/self-improve/scripts/analyze.py \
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
