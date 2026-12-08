# Deliver

What the talk hands on: a design and a prompt. A design is delivered as an
issue, a doc or notes only. A prompt is for an engineer or a 10x. All share
one layout, the sections of a Google design doc ("Design Docs at
Google", industrialempathy.com). This file is its only source; no
`.github/ISSUE_TEMPLATE` copies it.

## Sections

The top is for a person, written as "Writing for people" in your
instructions says. The rest is the contract `/engineer` plans from.

````markdown
## Context and scope

<two or three sentences: what changes for whom, and why
it is needed; what is in the picture and what is not>

```text
<a small diagram, under ~45 characters wide: the flow
 or the shape after the change, new parts marked>
```

## Goals and non-goals

- Goal: <an outcome, observable when done>
- Non-goal: <what this could do, but deliberately does not>

## Design

<the levels the talk settled, each under its tag:
[Principles] in the principle shape, [Design] objects,
arrows and laws, [Architecture] the views it needs,
[Code] the key signatures. Skip a level not discussed.>

## Alternatives considered

| Option | Why not |
|---|---|

## Cross-cutting concerns

<security, privacy, data that outlives code (old rows,
mid-deploy), observability, cost. `None` if none apply>

## Decisions

- <a confirmed decision> - <why, or the alternative it beat>

## Trade-offs & gaps

<three lists, as `~/.claude/skills/engineer/references/present.md` says>

## Acceptance criteria

- [ ] <an observable check a reviewer can run or see>

## Open questions

- <what the user has not decided yet>, or `None`
````

## Rules

- **Decisions** hold only what the user confirmed in this talk, never an
  assumption or your recommendation alone. A recommendation the user has
  not confirmed is an Open question.
- **Design** carries the talk's levels as `levels.md` says, at the depth the
  talk reached. The labelled notes (`state sql`, as the skill shows) are
  where you find them.
- **Acceptance criteria** are observable: a behaviour, a command's result, a
  screen. Never "the code is clean".
- No section is dropped. An empty one says `None`.

## Issue

The title says what, in the domain's words. One issue per deliverable a
single PR can close. The skill's Finalize says how it is filed.

## Doc

A doc is the same sections, as a markdown file in the repo or the notes
dir, where the user asks. A decision record follows the repo's ADR shape
instead, as `levels.md`'s Decisions says. A section added to an existing
file, such as a README, follows that file's shape.

## Prompt

A prompt is a markdown file, `<notes>/prompt-<topic>.md`.

- **Engineer:** fill in what `state brief engineer` prints. Its `## Plan`
  holds these sections, from Context and scope to Trade-offs & gaps. Its own
  `## Acceptance criteria` takes the criteria. Its `## The user's words`
  quotes the request that started the build, verbatim. A given prompt
  starts with `/engineer`.
- **10x:** `/10x-engineer`, then these sections and the user's words. The
  breakdown into tasks is the 10x's job.

An open question blocks a prompt: settle it in the talk first.
