# Prose gaps ledger

Issue [#612][612] set out to fix 63 logged gaps with a prose root. This ledger
says what happened to each one. Gap 21 sits in two groups, so [#612][612]
counts 64 entries; it has one row here.

Taken on `2026-12-07` (ISO 8601) at epic/prose `288336d6`. Sources: each
task PR's body, and the code at that rev where a body was silent.

## Legend

| status | meaning | columns it needs |
|---|---|---|
| `fixed` | the cause is gone: code, kernel output or the contradicting prose changed | task, PR |
| `fixed_in_prose` | the code that showed it is unchanged; the prose now steers agents around it | task, PR, note |
| `partial` | part fixed, part open | task, PR, note (what is open), issue |
| `wont_fix` | left as is on purpose | note (why) |
| `open` | not fixed | note (why), issue |

- **task**: the [#612][612] task that fixed it, or the task that owned it. `before the epic` means
  it was fixed before epic/prose began; such a row may have no PR.
- **group**: the gap's cause, as [#612][612] counts them.

| group | cause |
|---|---|
| A | kernel output text |
| B | text says one thing, code does another |
| C | wrong text injected by a hook |
| D | a brief or spawn prompt misses or gets a fact wrong |
| E | missing context |
| F | jargon |
| G | skill or doc structure |

Totals: 50 `fixed`, 4 `fixed_in_prose`, 1 `partial`, 1 `wont_fix`, 7
`open`. The 7 open gaps, grouped by cause, are [#758][758].

## Gaps

| id | group | gap | status | task | PR | note or why | issue |
|--:|---|---|---|---|---|---|---|
| 21 | A, D | the R0 brief asked for local check results that pr-description drops | `wont_fix` | p8 | [#707][707] | marked wont_fix before the epic; p8 keeps check results out of the PR body by design: CI and review show them | - |
| 55 | A | spawn_delegates advice offers `state brief 10x` to the architect | `fixed` | k3 | [#646][646] | - | - |
| 77 | A | fixer hand-back unrecorded; the fixer brief never names the Touches vocabulary | `partial` | k6 | [#712][712] | fixed: the fixer rule names the Touches line. Open: the "hand-back unrecorded" half has no repro ([#712][712] Known gaps) | none: no repro |
| 1938 | A | architect advice spawns review-lead `background: no` while the task says background | `fixed` | k4 | [#628][628] | - | - |
| 1939 | A | `HANDBACK AWAIT ci` listed under "a step you run" | `fixed` | k3 | [#646][646] | - | - |
| 1940 | A | init refusal names the wrong flow's notes path | `fixed` | k3 | [#646][646] | - | - |
| 1944 | A | 10x-inflight golden says c7 is lost and running | `fixed` | k4 | [#628][628] | - | - |
| 1733 | A | lead's own hand-back after a child refused "pick runs inline" | `fixed` | k6 | [#712][712] | - | - |
| 1734 | A | same as 1733: a misleading refusal as context | `fixed` | k6 | [#712][712] | - | - |
| 534 | A | Unjudged refusal says "the pick" at judge | `fixed` | k3 | [#646][646] | the text is gone; [#745][745] confirms | - |
| 161 | A | retry text "its one retry is spent" hard-coded | `fixed` | P0 | [#682][682], [#698][698] | the text is derived from the count; landed in [#682][682], merged into the epic by [#698][698] | - |
| 1898 | A | same as 161 | `fixed` | P0 | [#682][682], [#698][698] | as 161 | - |
| 196 | A | breakdown advice lacks `state task add` | `fixed` | before the epic | [#625][625] | - | - |
| 19 | A | PreToolUse Write hook denies a resumed lead | `fixed` | before the epic | - | - | - |
| 29 | B | 4 researchers in one message, only the first recorded | `fixed` | before the epic | - | - | - |
| 1723 | B | review.md says pass `--requirements` to review-lead | `fixed` | r2 | [#699][699] | - | - |
| 54 | B | architect and review_code promise background, the kernel says foreground | `fixed` | k4 | [#628][628] | - | - |
| 1907 | B | engineer spawned review-lead in the background, ended its turn, lost it | `fixed` | k4 | [#628][628] | the child-spawn cue was the cause; [#712][712] also says `background: no` for a child run | - |
| 538 | B | await advice says "one message", first-pass.md says stagger | `fixed` | p4 | [#708][708] | first-pass.md drops the stagger | - |
| 535 | B | no `state brief reviewer --reviewer` | `fixed` | k5 | [#635][635] | - | - |
| 1724 | B | the SKILL builds prompts without `--reviewer` | `fixed` | k5 | [#635][635] | - | - |
| 1725 | B | steps.nix leaves out the push before a slice is merged | `fixed` | p13 | [#738][738] | advice only, no kernel check ([#738][738] Known gaps) | - |
| 1327 | B | Fuel table Re-reviews 1/3/5 differs from the code | `fixed` | k8 | [#648][648] | rows rendered from code, checked both ways | - |
| 1914 | B | same as 1327 | `fixed` | k8 | [#648][648] | - | - |
| 92 | B | logic-ladder rule paths name `programs/codex/**`, which does not exist | `open` | p11 | [#630][630] | kept on purpose as a placeholder for the planned Codex backend; keep or drop is the owner's call | [#758][758] |
| 93 | B | same as 92 | `open` | p11 | [#630][630] | as 92 | [#758][758] |
| 88 | B | ARCHITECTURE and COMPARISON say OpenCode has no hooks | `fixed` | p11 | [#630][630] | - | - |
| 90 | B | same as 88 | `fixed` | p11 | [#630][630] | - | - |
| 94 | B | same as 88 | `fixed` | p11 | [#630][630] | - | - |
| 701 | B | hook missed `Simplified:` on line 1 after READY | `fixed_in_prose` | p8 | [#707][707] | the simplify_pr task states the trailer shape, and a hand-back in the wrong shape is refused with a fix line. The parser stays strict by choice | - |
| 1736 | B | hook refused `READY Simplified: <sha>` on line 1 | `fixed_in_prose` | p8 | [#707][707] | as 701 | - |
| 1908 | B | hook did not parse `Simplified:` on line 1 | `fixed_in_prose` | p8 | [#707][707] | as 701 | - |
| 1925 | B | hook refused an S0 hand-back: `Simplified:` not on its own line | `fixed_in_prose` | p8 | [#707][707] | as 701 | - |
| 165 | C | SubagentStart injects the lead's align_plan step into reviewers | `fixed` | k5 | [#635][635] | - | - |
| 364 | C | same as 165 | `fixed` | k5 | [#635][635] | - | - |
| 695 | C | same as 165 | `fixed` | k5 | [#635][635] | - | - |
| 699 | C | same as 165 | `fixed` | k5 | [#635][635] | - | - |
| 1730 | C | same as 165 | `fixed` | k5 | [#635][635] | - | - |
| 1731 | C | same as 165 | `fixed` | k5 | [#635][635] | - | - |
| 1854 | C | same as 165 | `fixed` | k5 | [#635][635] | - | - |
| 1903 | C | same as 165 | `fixed` | k5 | [#635][635] | - | - |
| 166 | D | a brief cited wrong ADR line numbers | `open` | k5 | [#635][635] | a fact the lead wrote; a kernel brief cannot fix it ([#635][635] Known gaps) | [#758][758] |
| 365 | D | a brief cited a ruling no file records | `open` | k5 | [#635][635] | a fact the lead wrote ([#635][635] Known gaps) | [#758][758] |
| 1735 | D | wrong `--fixes` sha in a re_review brief | `open` | k5 | [#635][635] | the lead still types `--fixes <sha>`; the kernel does not render it | [#758][758] |
| 531 | D | a slice brief contradicts the plan | `open` | k5 | [#635][635] | the kernel renders the slice brief verbatim from the lead's `state slice add` text | [#758][758] |
| 700 | D | a brief says run `just check` outside the dev shell | `fixed` | p2 | [#640][640] | CLAUDE.md runs it as `nix develop -c` | - |
| 125 | D | claude-config missing from a brief's check list | `fixed` | p2 | [#640][640] | the 10x brief asks for every repo check of the touched paths | - |
| 1896 | D | same as 125 | `fixed` | p2 | [#640][640] | - | - |
| 1351 | E | `just check` fails outside the dev shell | `fixed` | p11 | [#630][630] | - | - |
| 1909 | E | same as 1351 | `fixed` | p11 | [#630][630] | - | - |
| 1920 | E | same as 1351 | `fixed` | p11 | [#630][630] | - | - |
| 73 | E | kernel-test takes a bare pattern, not `--match` | `fixed` | p11 | [#630][630] | haskell.md says pass the pattern bare | - |
| 74 | E | same as 73 | `fixed` | p11 | [#630][630] | - | - |
| 87 | E | same as 73 | `fixed` | p11 | [#630][630] | - | - |
| 1338 | E | kernel-quick-test takes one pattern | `fixed` | p11 | [#630][630] | documented; kernel-test still takes one pattern ([#630][630] Known gaps) | - |
| 84 | E | no ghc in `nix develop` | `fixed` | p11 | [#630][630] | haskell.md names `nix develop .#kernel` | - |
| 85 | E | same as 84 | `fixed` | p11 | [#630][630] | - | - |
| 1936 | F | "line 1" of a hand-back undefined | `fixed` | p2 | [#640][640] | glossary.md defines line 1 | - |
| 1937 | F | same as 1936 | `fixed` | p2 | [#640][640] | - | - |
| 1350 | G | the hooks paragraph in the engineer SKILL is kernel-rendered | `fixed` | p13 | [#738][738] | moved to the path-scoped editor rule; [#739][739] makes it engineer-only | - |
| 692 | G | research notes miss the title and Index header | `fixed` | p3 | [#709][709] | the researcher Output gives the skeleton in a code fence | - |
| 1344 | G | WALKTHROUGH shows the old `review.rows` | `fixed` | p11 | [#630][630] | WALKTHROUGH flags the retired name | - |
| 350 | G | WALKTHROUGH has no drift check | `open` | p11 | [#630][630] | a check would need an allowlist of the retired names the page flags on purpose | [#758][758] |

## Map of issue 591

[#591][591] asked for a leaner Claude Code. Its body has 4 bullets and 4 asks
in prose. Each maps to merged [#612][612] task PRs.

| item | ask | met by |
|---|---|---|
| bullet 1 | remove built-in skills | skills hidden by `skillOverrides`, before the epic and in P0 [#682][682]; p10 [#641][641] hides optional skills from the listing; a1 [#721][721] deletes self-improve and lists every installed skill |
| bullet 2 | remove built-in tools and MCP the job does not use | t1 [#629][629] (Workflow tool off, about 8.3k tokens, typescript-lsp off); p10 [#641][641] (engineer without web and Skill); rc [#727][727] (Claude Code remote MCP tools denied) |
| bullet 3 | load context on demand | p1 [#634][634] (lazy references); p10 [#641][641] (skills read by path); t3 [#639][639] (ast-grep and vale on PATH); k5 [#635][635] (one brief at SubagentStart); k8 [#648][648] (only the agent's own Fuel rows); L1-L5 [#725][725] [#730][730] [#736][736] [#710][710] [#735][735] (tiered resume packet) |
| bullet 4 | small SKILL changes, fix contradictions | k4 [#628][628]; p2 [#640][640] (one source per rule, glossary); h1 [#734][734]; p12 [#739][739]; p13 [#738][738]; p14 [#740][740]; p15 [#729][729]; d2 [#742][742] |
| ask 1 | the ROI of tools and plugins like LSP | t1 [#629][629]: A/B numbers, LSP had 0 calls |
| ask 2 | no critical info left unloaded | engineering loads for every role since before the epic; a2 [#732][732] checks skill reads; p1 [#634][634] checks preloads |
| ask 3 | deterministic kernel and hooks over prose | k3 [#646][646], k6 [#712][712], k8 [#648][648], k5 [#635][635], p2 [#640][640], L4 [#710][710] |
| ask 4 | measure each lead and role with data | m1 [#631][631] (before numbers); dr [#701][701] and d2 [#742][742] (Haiku dry runs); m2 (static after, [CONTEXT-BASELINE](CONTEXT-BASELINE.md#static-start-context-before-and-after)); transcript after is [#757][757] |
| intent | measure `claude-all` on macOS | the owner's comment on [#591][591]: "I'll just use claude-kategory". Measuring skill use on the Macs stays open in [#731][731] |

[591]: https://github.com/ILIYANGERMANOV/nixos/issues/591
[612]: https://github.com/ILIYANGERMANOV/nixos/issues/612
[625]: https://github.com/ILIYANGERMANOV/nixos/pull/625
[628]: https://github.com/ILIYANGERMANOV/nixos/pull/628
[629]: https://github.com/ILIYANGERMANOV/nixos/pull/629
[630]: https://github.com/ILIYANGERMANOV/nixos/pull/630
[631]: https://github.com/ILIYANGERMANOV/nixos/pull/631
[634]: https://github.com/ILIYANGERMANOV/nixos/pull/634
[635]: https://github.com/ILIYANGERMANOV/nixos/pull/635
[639]: https://github.com/ILIYANGERMANOV/nixos/pull/639
[640]: https://github.com/ILIYANGERMANOV/nixos/pull/640
[641]: https://github.com/ILIYANGERMANOV/nixos/pull/641
[646]: https://github.com/ILIYANGERMANOV/nixos/pull/646
[648]: https://github.com/ILIYANGERMANOV/nixos/pull/648
[682]: https://github.com/ILIYANGERMANOV/nixos/pull/682
[698]: https://github.com/ILIYANGERMANOV/nixos/pull/698
[699]: https://github.com/ILIYANGERMANOV/nixos/pull/699
[701]: https://github.com/ILIYANGERMANOV/nixos/pull/701
[707]: https://github.com/ILIYANGERMANOV/nixos/pull/707
[708]: https://github.com/ILIYANGERMANOV/nixos/pull/708
[709]: https://github.com/ILIYANGERMANOV/nixos/pull/709
[710]: https://github.com/ILIYANGERMANOV/nixos/pull/710
[712]: https://github.com/ILIYANGERMANOV/nixos/pull/712
[721]: https://github.com/ILIYANGERMANOV/nixos/pull/721
[725]: https://github.com/ILIYANGERMANOV/nixos/pull/725
[727]: https://github.com/ILIYANGERMANOV/nixos/pull/727
[729]: https://github.com/ILIYANGERMANOV/nixos/pull/729
[730]: https://github.com/ILIYANGERMANOV/nixos/pull/730
[731]: https://github.com/ILIYANGERMANOV/nixos/issues/731
[732]: https://github.com/ILIYANGERMANOV/nixos/pull/732
[734]: https://github.com/ILIYANGERMANOV/nixos/pull/734
[735]: https://github.com/ILIYANGERMANOV/nixos/pull/735
[736]: https://github.com/ILIYANGERMANOV/nixos/pull/736
[738]: https://github.com/ILIYANGERMANOV/nixos/pull/738
[739]: https://github.com/ILIYANGERMANOV/nixos/pull/739
[740]: https://github.com/ILIYANGERMANOV/nixos/pull/740
[742]: https://github.com/ILIYANGERMANOV/nixos/pull/742
[745]: https://github.com/ILIYANGERMANOV/nixos/pull/745
[757]: https://github.com/ILIYANGERMANOV/nixos/issues/757
[758]: https://github.com/ILIYANGERMANOV/nixos/issues/758
