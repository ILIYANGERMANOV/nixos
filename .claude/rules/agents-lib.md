---
paths:
  - "programs/agents/instructions/**"
  - "programs/agents/lib/**"
---

## Agents: instructions and laws

### Instructions

- `instructions/agent.md` - what every agent gets, subagent roles included.
  What only a subagent needs (asking its caller, hand-back, its checks) is in
  `roles/shared/common.md`, the base profile's `forRole`, so a lead never
  reads it.
  `lead.md`, `topics/fuel.md`, `topics/fuel-lead.md`, `topics/glossary.md`
  and `topics/state-lead.md` are for the agent leading a session, with
  `fuel.md` also in the roles that vary by Fuel: `engineer`, `researcher`,
  `refactorer`, `review-lead`, `reviewer`, and `fuel-lead.md` (the run rules:
  Confirm, skips, `extend`) and `state-lead.md` (the lead's run log: gaps)
  also in `engineer`, which runs a flow. `glossary.md` (the harness's terms)
  is in every role but `checker` and `qa-runner`. Plain committed markdown.
- `topics/engineering.md` - the coding style and engineering principles, in
  the lead and every role that writes, reviews or researches code (all but
  `checker`). Its `@tests@` becomes the store path of
  `topics/engineering/tests.md` through `replaceVars`.
- `topics/fuel.md` holds no rows: each role's Fuel rows are pasted into the
  skill it preloads from `state render fuel --role`, the only place a Fuel
  changes a step. Its trivial rule keeps skill and instruction edits beyond a
  typo out of Low's skips, so a change here never skips a step.

### Laws (`lib/`)

- `instructions.nix` - the instructions monoid. `mkFragment { layer; file; }` is
  one file at a layer: `agent < context < role < topic`; an unknown layer
  throws. `mkInstructions { forAll; forLead; forRole; }` holds three ordered
  sets, `append` concatenates each keeping the first occurrence, `empty` is its
  identity. `renderLead` gives the lead `forAll` and `forLead`, `renderRole` a
  role `forAll`, `forRole` and its own fragments, both sorted stably by layer.
  `default.nix`'s `common` check holds the law: every role's render holds
  `common.md` exactly once, the lead's none of it.
- `profile.nix` - the profile monoid. `mkProfile` throws on an unknown field, or
  a skill or MCP server not in its catalog. `append` unions lists keeping the
  first occurrence, appends instructions, and **throws when one key gets two
  different values**, never last-writer-wins. `empty` is its identity, `fold`
  appends a list.
- `passes/dedup.nix` - a guard, not a transformer: it throws if a folded profile
  still holds a skill twice or one file at two layers, across all three sets.
- `passes/modes.nix` - a guard: it throws if a skill, role or instructions
  file holds a Fuel table row, a `<level>:` branch or a
  self-activation phrase. The six skills that paste Fuel rows may hold the
  rendered header line only.
- `passes/sections.nix` - a guard: a prompt file is read whole, so it throws if
  a role, skill, instruction, profile or `flows/steps.nix` says to read only a
  section of one, or an allowlist entry (`{ file; phrase; task; }`) is stale.
- `passes/skill-reads.nix` - a guard: it throws if a profile's prose reads
  `~/.claude/skills/<name>/` for a skill not in base or that profile. A
  profile's readers are its fragments and its own skills; the shared prose
  (`instructions/`, `roles/`, `flows/`) and base's skills are base's, so they
  read base's skills only.
- `passes/walk.nix` - the file walk over the roots the guards read.
- `passes/owned.nix` - a guard: it throws if a rule's fingerprint phrase
  shows up outside its owner file, a banned phrase (an owner of null) shows
  up anywhere, kernel code included, an allowlist entry's phrase left its
  file, or an owner lost its phrase. Phrases match case-insensitively across
  line breaks. The guard limits are owned phrases built from
  `hooks/guards/limits.nix`, so the prose follows the guards.
- `passes/glossary.nix` - a guard: it throws naming each seed term
  `topics/glossary.md` has no `**Term**:` entry for.
- `passes/budget.nix` - the agnostic size budget (`agents-frontend.md`).
- `role.nix` - `mkRole` throws on any unknown field, capability, operation,
  tier, effort or cache: a backend's format may ignore a misspelled field, and a dropped
  tool list would widen a role. `partsOf` lists how a `role.md` text breaks
  the role shape (`agents-roles.md`); its check runs it over every role.
- `derive.nix` - derived roles, stage A (#351 section 8): a role's
  capabilities, skills, operations and prose are the union of its rows in
  `flows/steps.nix`, its `steps` and `offFlow` work; `engineer` and `review-lead` preload only the prose
  every step needs. Its check holds the laws `derived_role_holds_every_step_need`,
  `derived_role_holds_nothing_else` and `derived_equals_recorded_golden`.
- `merge.nix` - keyed sets as a union where one key holds one value: two
  values a predicate calls unequal throw, naming each conflict.
- `targets.nix` - what a setup places under `$HOME`, target path to store
  path. Backends combine parts with its `fold` only; one target claimed by
  two sources throws.
- `throws.nix` - for a check: whether forcing a value all the way throws.
- `mcp.nix` - MCP without a wire format: `mkLocal`, `mkRemote`, `selectServers`
  (an unknown name throws), `availableServers` (a server whose secret the host
  lacks is dropped silently) and `provided` (the same for secret files).

`default.nix`'s `fold` runs the profile `fold`, the dedup guard, then narrows
to this host's `secrets`: `mcp` and `secretFiles` hold paths.
