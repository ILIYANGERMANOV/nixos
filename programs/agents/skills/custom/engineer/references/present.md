# Present

The `present` step composes the whole plan as one message, read on a phone,
and writes it to `<notes>/present.md`. It asks nothing: `confirm` sends that
message with the Confirm question as its final text. Back from questions it
writes `<notes>/answers.md` instead (below). The user decides from it
alone, so it carries what they need and nothing else. The Slices and the
file tree carry the most weight: give them the most care.

Write it as "Writing for people" in your instructions says.

## Layout

In this order:

1. **What & Why**: 3 bullets. The change, the problem it solves, the result.
2. **Decisions**: a table of every decision the user made, `| Topic |
   Decision |`, so they can check the plan holds all they asked.
3. **Trade-offs & gaps**: the plan's section as it stands (below), never
   collapsed.
4. **Flow**: a vertical text diagram of how it works, one line per step.
5. **Slices**: one entry per implementer slice, in order. Each shows only its
   most important changes as small snippets: code, or the new prose text for
   a prose change. No boilerplate: no wiring, codecs, test plumbing or
   renames. Prose changes are never skipped.
6. **Files**: a tree of the files the plan adds or changes, a short note per
   file. Mark new files `NEW`.
7. **What the refine passes changed**: the plan's `## Considered options`
   table, cut to its Pass, Finding and Taken? columns, each cell a few words.
   No pass ran: one line saying why.
8. **Collapsed**: `<details>` sections for Tests and Fuel.

## Trade-offs & gaps

plan.md's `## Trade-offs & gaps` section, the source of the message and the
draft PR body. The draft PR body shows it visible, as item 3, never in
`<details>`. R0 adds its trade-offs and gaps to the PR's `Known gaps` and
copies its Out of scope list to the PR's `Out of scope`. Three lists in this
order. Each entry is one line: the item, a hyphen, then its cost or why it is
accepted. An empty list says `None`, so the user sees it was checked.

- **Trade-offs**: what the chosen approach gives up to get what it gets.
- **Known gaps**: what will not work or not be done once merged, as
  `pr-description`'s Known gaps defines it, minus the trade-offs above.
- **Out of scope**: what was asked about or sits nearby that this does not do.

An older issue with only `## Out of scope` fills the Out of scope list, each
line given a why. Fill the other two lists, or write `None`.

```markdown
**Trade-offs**
- <what we give up> - <why it is worth it>

**Known gaps**
- <what still will not work> - <why we accept it>

**Out of scope**
- <what this does not do> - <why, or where it goes instead>
```

## A breakdown (10x)

The plan is a breakdown of tasks: replace items 4 to 6 with one section per
task, in the plan's order: its goal, Fuel, its file tree, its Slices, and any
open choice left to the user, with its options. Then the pre-flight table.
Item 3 holds each task's three lists under its task id. Items 2, 7 and 8
cover the whole breakdown.

## Back from questions

The user chose "Ask questions first". Write `<notes>/answers.md`:

- Each question answered in a line or two.
- Then only the plan lines that changed, or "no change".

Never re-send the whole plan: they still have it.
