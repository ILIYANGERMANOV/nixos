# Flow cost: the proof for #838 (R26a)

Issue [#838][i838] cut review cost and time. This report checks two
things:

- The changed flows are followed: skill dry runs and flow dry runs.
- What a review costs and takes now, against the r04, r12 and r22
  baselines.

There is no metric gate. The user judges quality. Every figure is n=1
unless it says otherwise.

## Headline

| | before | after | change |
|---|--:|--:|--:|
| Dogfood review, wM (DeepSeek) | 10.961 (#826) | 6.538 (#852) | -40% |
| Dogfood review, kernel wall | 25.0 min | 39.4 min | +58% |
| Haiku review Max, wM (Haiku fixture data, #797, n=1) | 0.908 | 0.608 | -33% |
| Haiku review Max, wall (Haiku fixture data, #797, n=1) | 3.2 min | 2.9 min | -9% |
| Scream and cleaner spawns, epic-head dry runs | | 0 | |

- The two dogfood PRs differ in size (247 and 184 lines) and in head.
  The rows show two facts, not a cause.
- review-large stalls at `review_agents` on both the pre-epic base and
  the epic head. It is older than the epic: tracked in [#835][i835].

## How it was taken

| | |
|---|---|
| Epic head | `df801d43` (`epic/flow-cost`) |
| Pre-epic base | `c33e487b` (main) |
| Window | dry runs and dogfood on `2026-12-12` (ISO 8601, UTC) |
| Source | each run's kernel store: `spans`, `step_visits`, `events`; the GitHub jobs API for CI step times |

- **wM**: the repo's Effective unit, in M tokens. Its weights are in
  [`metrics.md:17-19`][metrics]. In OTel terms, uncached input is
  `gen_ai.usage.input_tokens` - cache_read - cache_write.
- wM is a fixed comparison unit, not a price. It uses Claude's list
  ratios, so on DeepSeek it is not a bill.
- **Wall**: the root run's first step visit to its entering `out`, in
  min.
- **Peak concurrency**: the most spans open at any span's start.
- Dry-run wM adds the lead's session usage to the worker spans. The
  dogfood lead has no span: its wM is workers only.

## Skill dry runs

One Haiku `skill-dry-run` agent per changed prose file, 10 agents, Fuel
Max, diff `origin/main...origin/epic/flow-cost` at `df801d43`.

- 40 rows. 4 are real defects, fixed in `c16fc418`. 36 are not
  defects. No row needed a follow-up issue.
- Paths are under `programs/agents/`.

| file | rows | fixed |
|---|--:|---|
| `skills/custom/engineer/SKILL.md` | 4 | |
| `skills/custom/engineer/references/review.md` | 7 | R1 |
| `roles/review-lead/role.md` | 5 | |
| `roles/fixer/role.md` | 5 | |
| `roles/generalizer/role.md` | 3 | G1 |
| `roles/requirement-reviewer/role.md` | 4 | Q1 |
| `roles/skeptic/role.md` | 4 | |
| `roles/shared/bar.md` | 1 | |
| `instructions/topics/engineering.md` | 4 | |
| `instructions/topics/glossary.md` | 3 | Y2 |

### Each row's verdict

| id | kind | at | verdict | why |
|---|---|---|---|---|
| E1 | contradiction | `SKILL.md:53` | no | paste-the-brief prose stays by ruling 8a7061d3:46/71; R25 deferred to [#851][i851] |
| E2 | contradiction | `SKILL.md:136` | no | forked states run in their await: `pick.loop` lands at fixers |
| E3 | missing output | `SKILL.md:174` | no | `state next` prints the fix step's task, and `review.md` names `state record fix.done <sha>` |
| E4 | ambiguity | `SKILL.md:242` | no | the why is plan text, not a `state slice add` argument |
| R1 | ambiguity | `review.md:52` | fixed | the dry run spawns with the child review; a lead the child wakes first records no pick and ends its turn |
| R2 | contradiction | `review.md:94` | no | the specific rule comes first; the kernel accepts either split |
| R3 | ambiguity | `review.md:53` | no | the same section names both flags |
| R4 | ambiguity | `review.md:73` | no | `review.md:75` keeps the slug when a finding comes back |
| R5 | missing output | `review.md:99` | no | it points at the skill's Implement, which names `state slice worktree` |
| R6 | ambiguity | `review.md:97` | no | the kernel refusal names the live fix slices |
| R7 | papercut | `review.md:49` | no | the glossary's Round makes round 1 the first fix round |
| L1 | contradiction | `review-lead/role.md:93` | no | `state next` prints the step's text: skeptic, then researchers |
| L2 | contradiction | `review-lead/role.md:89` | no | "you" covers the run-less mode |
| L3 | missing output | `review-lead/role.md:120` | no | in a child run no skeptic is spawned; `$D` is still written |
| L4 | ambiguity | `review-lead/role.md:420` | no | the kernel computes and prints the group cap |
| L5 | ambiguity | `review-lead/role.md:217` | no | t4e removed the `--after` wave on purpose (R15) |
| F1 | contradiction | `fixer/role.md:25` | no | the same push as the implementer; the factory rule guards tracking main |
| F2 | contradiction | `fixer/role.md:29` | no | an example; the steps say the brief names the worktree |
| F3 | missing output | `fixer/role.md:50` | no | the caller knows the branch and computes the merged sha |
| F4 | ambiguity | `fixer/role.md:13` | no | the role says its caller merges the branch |
| F5 | ambiguity | `fixer/role.md:40` | no | the brief names the slice |
| G1 | contradiction | `generalizer/role.md:20` | fixed | an extension now counts only what it adds to the existing concept, in the rule list and step 5 |
| G2 | ambiguity | `generalizer/role.md:56` | no | the sentence before states the purpose |
| G3 | ambiguity | `generalizer/role.md:93` | no | Source names the reused symbol's `path:line` |
| Q1 | contradiction | `requirement-reviewer/role.md:24` | fixed | now "Read that header and only your lines" |
| Q2 | contradiction | `requirement-reviewer/role.md:78` | no | a prompt override is deliberate for folded lanes |
| Q3 | ambiguity | `requirement-reviewer/role.md:24` | no | the reviewer reads the header when present |
| Q4 | ambiguity | `requirement-reviewer/role.md:21` | no | "it" is the list item's subject, the prompt |
| S1 | contradiction | `skeptic/role.md:47` | no | both lines say a refuted cause is never a C line |
| S2 | ambiguity | `skeptic/role.md:57` | no | verified and unchecked both hold |
| S3 | ambiguity | `skeptic/role.md:59` | no | from C1, likeliest first |
| S4 | papercut | `skeptic/role.md:63` | no | `Cause.hs` reads lines that start `C<n>.`; fence lines are separate |
| B1 | ambiguity | `bar.md:92` | no | the read-once rule moved to `engineering.md:217`, which every reviewer loads |
| N1 | missing output | `engineering.md:217` | no | the note is the agent's own context |
| N2 | ambiguity | `engineering.md:217` | no | any change, its own or another's |
| N3 | ambiguity | `engineering.md:217` | no | a range not read is a new read |
| N4 | contradiction | `engineering.md:217` | no | Before you finish re-reads a diff that has changed since |
| Y1 | ambiguity | `glossary.md:128` | no | "A fix slice is ..." under Slice makes it a kind of slice |
| Y2 | contradiction | `glossary.md:130` | fixed | a fix slice also carries Not met requirements (`--unmet`) |
| Y3 | ambiguity | `glossary.md:156` | no | pick sits between review and fix slices |

## Flow dry runs

`nix run .#harness-dry-run -- <flow> <fuel>`, Haiku, one at a time. A
FAIL was rerun once. Fixture PRs: review #797, review-large #791.

Haiku fixture data, not production. n=1 per row.

| ref | flow | Fuel | run | verdict | step visits | spans | refusals | wM | wall | peak |
|---|---|---|---|---|--:|--:|--:|--:|--:|--:|
| `df801d43` | happy | Low | `a07d09b9` | PASS | 32 | 5 | 3 | 0.711 | 7.0 min | 2 |
| `df801d43` | happy | Max | `067278cb` | PASS | 37 | 12 | 3 | 0.954 | 10.2 min | 3 |
| `df801d43` | review | Low | `89c60e5e` | PASS | 11 | 5 | 1 | 0.352 | 1.7 min | 4 |
| `df801d43` | review | Max | `12e39740` | PASS | 11 | 7 | 2 | 0.608 | 2.9 min | 6 |
| `df801d43` | review-large | Max | `fd5f2242` | stalled at `review_agents` | 10 | 27 | 2 | 3.199 | no `out` | 16 |
| `df801d43` | review-large | Max | `ecbca5f1` | stalled at `review_agents` | 8 | 18 | 1 | 2.672 | no `out` | 17 |
| `df801d43` | 10x | Max | `d3d5815c` | PASS | 88 | 28 | 11 | 1.488 | 14.2 min | 4 |
| `c33e487b` | review | Max | `63910f70` | PASS | 15 | 12 | 5 | 0.908 | 3.2 min | 7 |
| `c33e487b` | review-large | Max | `be0f8fcd` | stalled at `review_agents` | 12 | 38 | 7 | 2.838 | no `out` | 24 |
| `c33e487b` | review-large | Max | `05642c17` | PASS, 2 `slot_failed` shortfalls | 15 | 29 | 5 | 2.997 | 8.3 min | 18 |

Flow followed, on the epic head:

- No `scream-reviewer` and no `cleaner` span in any run. The
  `c33e487b` runs spawned `scream-reviewer` 2, 5 and 4 times.
- No context researcher in review Low or review Max. `c33e487b` review
  Max spawned one.

### Haiku A/B: pre-epic against epic head

| flow | | `c33e487b` | `df801d43` |
|---|---|--:|--:|
| review Max (#797) | wM | 0.908 | 0.608 |
| | wall | 3.2 min | 2.9 min |
| | spans | 12 | 7 |
| | peak concurrency | 7 | 6 |
| review-large Max (#791) | runs that reached `out` | 1 of 2 | 0 of 2 |
| | spans | 38, 29 | 27, 18 |
| | peak concurrency | 24, 18 | 16, 17 |

- A stalled run has no wall and its wM stops early. So review-large wM
  is not compared.

### Defects and papercuts found

- **review-large stall** (a defect, older than the epic). Most hand-backs
  in these runs carry a `Handback.hs` "Unread under" concern: 23 of 30,
  16 of 18, 29 of 34, and 26 of 29 in the PASS run too. Too big for
  this PR. Counts and run ids are on [#835][c835].
- A malformed `Gap: none` line is logged with default fields
  (`Gap.hs:204`).
- The 10x Max run had 7 refused duplicate outcome records (`no_edge`).
- The dry-run fake `gh` lacks `gh repo view`.

## Dogfood: a headless review on CI

`pr-review-dogfood.yml` on `epic/flow-cost`, PR #852, debug off:
[run 48999516935][dog852]. Baseline: PR #826 on the pre-epic harness,
[run 48797637766][dog826]. DeepSeek flash workers on both sides. Worker
spans only.

| | #826 (247 lines, pre-epic) | #852 (184 lines, epic) |
|---|--:|--:|
| Review step (jobs API) | 25.5 min | 40.0 min |
| Kernel wall | 25.0 min | 39.4 min |
| `input_tokens` (cached included) | 55,290,889 | 32,749,703 |
| `cache_read_input_tokens` | 53,600,896 | 31,973,120 |
| `cache_write_input_tokens` | 0 | 0 |
| `output_tokens` | 782,126 | 512,735 |
| uncached input | 1,689,993 | 776,583 |
| wM | 10.961 | 6.538 |
| wM per 1k changed lines | 44.4 | 35.5 |
| spans | 29 | 17 |
| peak concurrency | 24 | 15 |
| step visits | 15 | 11 |
| refusals | 1 | 4 |
| verdict | Mergeable, 3 optional | Mergeable, 3 optional |

- Spawns on #852: no `scream-reviewer`, no context researcher. #826 had
  4 and 1.
- #852 steps: fuel, gather, risk, derisk_research, notes, review_plan,
  review_agents, triage, handback, out.
- Lines are the PR's final additions + deletions.

## Against the baselines

| source | harness | window, n | wM per 1k lines | wM per review | wall | reviewers | peak |
|---|---|---|--:|--:|--:|--:|--:|
| r04 pre-#803 | local Claude | 81 first reviews; r12: 50 with a size | 0.48 | 0.947 mean | 4.9 min mean | 8.6 mean | |
| r04/r12 post-#803 | local Claude | 11 first reviews, 2026-12-09 to 12-10 | 2.10 | 3.981 mean | 11.7 min mean | 35.4 mean | |
| epic child runs | local Claude, pre-epic | 11 first reviews, 2026-12-11 to 12-12 | 3.26 | 3.67 median | 9.5 min median | 37 median | 24 in 8 of 11 |
| r22 | headless DeepSeek | 5 dogfood runs, 2026-12-10 14:35 to 18:21 UTC | | | 24.8-41.8 min | 10-101 spans | 24 cap |
| dogfood #826 | headless DeepSeek, pre-epic | n=1 | 44.4 | 10.961 | 25.0 min | 29 spans | 24 |
| dogfood #852 | headless DeepSeek, epic | n=1 | 35.5 | 6.538 | 39.4 min | 17 spans | 15 |

Formulas:

- wM per 1k lines = sum of wM / sum of changed lines x 1000.
- Wall, per source:
  - Dry runs, dogfood and epic child runs: the kernel wall, the root
    run's first step visit to its entering `out`.
  - r04 and r12: the review run's kernel step visits (`v_steps`).
  - r22: the kernel's first step visit to its last, from each run's
    `kernel-v2.db`. With CI idle added, r22 reads 28.2-46.2 min.
  - The dogfood table's "Review step" row is the jobs API's `Review`
    step, start to end. It is not used in this table.
- r04 and r12 count the lead and the reviewers, from transcripts. The
  dogfood counts workers only.
- r22's worker cost, 5.83 $ to 4.24 $, is a simulation. Read it as a
  prediction, not a baseline.

Reading it:

- Only the dogfood rows compare with each other. Local Claude rows and
  headless DeepSeek rows differ in model, lead cost and CI waits.
- The epic child runs used the pre-epic installed harness: scream and
  cleaner still ran. They are a post-#823 baseline, not proof of the
  epic.

## Not measured

- **R25** (id-line prompts): not taken. Ruling 8a7061d3:46/71 keeps the
  paste-the-brief prose; the saving is deferred to [#851][i851].
- **r18 concurrency** and **d03 implementer peak**: no run measured them.
- **Engineer-flow cost after deploy**: not measured. The user dropped
  R26b.
- **Dogfood lead cost**: the lead has no span.

[i835]: https://github.com/ILIYANGERMANOV/nixos/issues/835
[c835]: https://github.com/ILIYANGERMANOV/nixos/issues/835#issuecomment-7657121173
[i838]: https://github.com/ILIYANGERMANOV/nixos/issues/838
[i851]: https://github.com/ILIYANGERMANOV/nixos/issues/851
[metrics]: ../../programs/agents/analyze/metrics.md
[dog852]: https://github.com/ILIYANGERMANOV/nixos/actions/runs/48999516935
[dog826]: https://github.com/ILIYANGERMANOV/nixos/actions/runs/48797637766
