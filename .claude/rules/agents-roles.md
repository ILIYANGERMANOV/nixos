---
paths:
  - "programs/agents/roles/**"
---

## Agents: roles

`roles/<name>/` is one role: `role.nix`, its record, and `role.md`, its prose.
`shared/` is not a role. The ladder: `agents-frontend.md`;
`shared/building.md` serves `implementer`, `cleaner`, `refactorer` and the five
fixer roles: `fixer`, `ci-fixer`, `pr-describer`, `pr-visualizer`, `pr-simplifier`.
The review texts serve the review-lead and its reviewers, through
`reviewerProse` and `reviewLeadProse` in `flows/steps.nix`: `shared/bar.md`
all of them, `shared/blockers.md` and `shared/data-model.md` the review-lead
and that lane's reviewer, `shared/regressions.md` `regressions-reviewer` and
`requirement-reviewer`.

`shared/common.md` is what every worker needs: asking its caller, the
hand-back, its checks. No step row names it: the base profile lists it in
`forRole`, which `renderRole` gives every role and `renderLead` never reads
(`agents-lib.md`). A rule every agent needs stays in `instructions/agent.md`.

- A `role.nix` is a function of `{ role }` returning the identity only:
  `description`, `instructions` (its own `role.md`), `tier`, `effort` and
  `cache` (`default`, or `long` for a role that waits long on its workers),
  and an optional `family`.
  `roles/default.nix` adds the rest from `lib/derive.nix`: `capabilities`
  (`read edit shell web delegate skill`), `skills`, `operations` and the
  `prose` fragments, each the union over the steps of `flows/steps.nix` the role
  runs. `mkRole` throws on anything else (`agents-lib.md`).
- `family` (optional) names the role whose fan this role joins: a
  `family = "researcher"` role is spawned, awaited and tracked as a
  researcher, while its records keep its own name. It defaults to the role
  itself and names a role that is its own family, one level deep
  (`families` in `lib/role.nix`). A role name holds no `:`. The families
  reach the kernel as `roles.json`, baked into the `state` wrapper
  (`STATE_ROLES`), so `env -i state roles` lists them; the kernel refuses a
  list missing a family it names (`heads` in `State/Table.hs`).
- What a role may do is its steps' rows, never its `role.nix`. `delegate`
  comes from a `spawn:` op: `review-lead` spawns `reviewer`s, `engineer` its
  flow's runners. `skill` is a step's tool, but no step needs it: a step
  reads a skill by path.
  `roles/golden.nix` pins every derived record; changing it is a reviewed
  change to what a role may do.
- Every spawn site in a skill or shared instruction names a role, never
  `general-purpose`: research and probes `researcher`; derisk's pre-mortem
  `skeptic`; the 10x spike
  `spike`; the simplify, generalize, standards and align refine passes
  `simplify-plan`, `generalizer`, `standards-plan` and `align-plan`; slices `implementer`; cleanup
  `cleaner`; `refactor` `refactorer`; a delegated `engineer` `engineer`; review passes,
  a re-review included, `review-lead`; a locked
  review lane its `<lane>-reviewer` and a requirement group
  `requirement-reviewer` (each a `roles/*-reviewer` folder, whose `offFlow`
  row `reviewerRoles` in `flows/steps.nix` derives from it); a large-fixes
  re-review's reviewers `reviewer`; a skill dry run `skill-dry-run`; the 10x
  final audit `tenx-audit`; review rows and requested changes `fixer`; red
  CI and rebases `ci-fixer`; the PR body `pr-describer`, its visuals
  `pr-visualizer` and its shortening `pr-simplifier`; a long check
  `checker`; the QA planner `qa-planner`; the QA executor `qa-runner`; the
  QA evidence check `qa-evidence`.

### The shape of a role.md

Every `role.md` has one shape, so a small model finds each part in the same
place. `checks.agents` fails a role that breaks it.

- `# <Title>`, then one role sentence: what the role is ("You fix what your
  brief names and nothing else.").
- Then the parts, once each and in order. `partsOf` in `lib/role.nix` holds
  the heading list, the one source: Task (what to do and why), Where to look
  (inputs and files), Example, Steps, Output (what the hand-back holds).
- No other `##` heading: put more detail under a `###` inside a part. Lines in
  a code fence or an `<example>` block do not count as headings.
- `## Example` holds at least one `<example>`...`</example>` block, concrete
  and taken from the role's real work. Two or more sit inside one
  `<examples>`, and each shows a different case (Anthropic prompting
  guidance: relevant, diverse, tagged).
- A role that wraps a preloaded skill (`engineer`) gives
  one-line Steps and Output that point at that skill.
- Preloads are never restated in a `role.md`: they are the derived record.
- Optional, last: `## Read when needed`, for files loaded lazily, one level
  deep. One bullet each: "Read `<file>` when <trigger>." A lazy file over 100
  lines opens with a table of contents (written rule, not checked).

### Adding a role

Add `roles/<name>/{role.nix,role.md}`, a row of `flows/steps.nix` it runs
(under `offFlow`, by `role`, outside every flow) and its record in
`roles/golden.nix`; the backends render it.
