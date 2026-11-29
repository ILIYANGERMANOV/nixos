# Design issue

The body of a design issue: the user's confirmed decisions, in a form a person
reads first and `/engineer` or `/10x-engineer` plans from. This file is its only
source; no `.github/ISSUE_TEMPLATE` copies it.

The title says what, in the domain's words; the skill's `## The ticket` says
how it is filed. One issue per deliverable a single PR can close.

## Format

The top is for a person, written as "Writing for people" in your instructions
says. The rest is the contract the engineer plans from.

````markdown
## What & Why

<two or three sentences: what changes for whom, and why it is needed>

```text
<a small diagram, under ~45 characters wide: the flow or
 the shape after the change, new parts marked>
```

## Goal

<one sentence: the outcome, observable when done>

## Decisions

- <a confirmed decision> - <why, or the alternative it beat>

## Trade-offs & gaps

**Trade-offs**
- <what we give up> - <why it is worth it>

**Known gaps**
- <what still will not work> - <why we accept it>

**Out of scope**
- <what this issue does not do> - <why, or where it goes instead>

## Acceptance criteria

- [ ] <an observable check a reviewer can run or see>

## Open questions

- <what the user has not decided yet>, or `None`
````

## Rules

- **Decisions** hold only what the user confirmed in this conversation, never
  an assumption or your recommendation alone. A recommendation the user has not
  confirmed is an Open question.
- **Acceptance criteria** are observable: a behaviour, a command's result, a
  screen. Never "the code is clean".
- **Trade-offs & gaps** follow
  `~/.claude/skills/engineer/references/present.md`'s format.
- No section is dropped. An empty one says `None`.
