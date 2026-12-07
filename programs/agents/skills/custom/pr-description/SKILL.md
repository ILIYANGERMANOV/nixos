---
name: pr-description
description: The pull request body format - what and why with an optional focus visual, and everything else (how, proof, decisions made without the user, known gaps, QA) in collapsed sections, within a visible-line budget a script measures. Simple words, short sentences, no file-by-file walkthrough. Fills the repository's own PR template or written PR format when it has one. Use when writing or editing a PR body, before `gh pr create` or `gh pr edit`.
---

# PR description

A PR description helps the reviewer understand the change at a high level.
The diff already lists the files: the description explains what they cannot
see there. Write it from facts and never claim proof that was not run.

## Gather the facts

Read the diff against the merge-base, not a moving `main`: line 1 of
`ctx diff origin/<base>` is a folder, `<base>` the PR's base branch. Read its
`index`, then each file's range of `diff`. The commits are in its `log`.

## Rule 1: the repository's format wins

The repository's format is its PR template or a PR format its written rules
set. Your instructions' Repo rules list those rules. Look for a PR template:
`.github/pull_request_template.md`, `.github/PULL_REQUEST_TEMPLATE.md`, the
same names at the repository root or in `docs/`, or a
`PULL_REQUEST_TEMPLATE/` directory.

If the repository has a format, fill in its sections in its order and ignore
the default format below. Map our parts into it: the How paragraph and the
focus visual open its "how" section if it has one. The collapsed blocks and
the bottom line close the body. The Style rules and the budget still apply
inside it. A section may ask for secrets, credentials, tokens or what CI
already shows. Leave it as the format has it: the body is public, and CI
shows its own results.

## Otherwise, the default format

Only `## What & Why` and its focus visual are visible. Everything else sits
in a collapsed `<details>` block whose summary says what is inside, or is
dropped.

````markdown
## What & Why

<2-3 short sentences: what it adds and why.> Closes #N

<focus visual: a diagram, code or a table>

<details><summary>How</summary>

<One paragraph: what happens under the hood, in the order it happens.>
1. **<path A>** - <when it acts>
2. **<path B>** - <when it acts>

<other visuals>

```<lang>
// usage: short, made-up content that shows the API's range
```

- <at most 3 bullets for what the visuals cannot show: fallbacks, overrides>

</details>

<details><summary>Proof</summary>

<commands run, output seen, screenshots>

</details>

<details><summary>Acceptance criteria</summary>

<the plan's acceptance criteria as they stand>

</details>

<details><summary>Decided without you</summary>

<each ruling made without asking the user, one why each, IMPORTANT ones first, each in bold>

</details>

<details><summary>Known gaps</summary>

<each known gap, with why it is accepted>

</details>

<details><summary>Out of scope</summary>

<each item the plan leaves out, with why>

</details>

<details><summary>After merge</summary>

<steps to take once it lands>

</details>

<details><summary>Follow-ups</summary>

<each follow-up, with its reason and its issue link if any>

</details>

<details><summary>QA: <verdict> ...</summary>

<written by qa>

</details>

Security-sensitive: <topics>
````

- **What & Why** - one plain sentence per idea, with no comma chains and no
  `Label: a, "x" vs "y"` fragments. Concise beats friendly.
- **Closes #N** - only on a PR to the repository's default branch. A PR to
  another base writes `Part of #N`, because GitHub ignores closing keywords
  there.
- **How** - the numbered paths only when there are several. The snippet only
  when there is an API or a call site to show, with no internal constants the
  reader must look up. Omit How when What & Why already covers it.
- **Proof** - only what was driven and observed that CI cannot show: the
  commands run, their trimmed output, screenshots. Omit when there is none.
- **Acceptance criteria** - the plan's list as it stands, so QA and the
  reviewer check the change against it. Omit when there is no plan.
- **Decided without you** - only the rulings the agent made without asking
  the user, one "why" each. An IMPORTANT ruling (`state rule --important`)
  goes first, its whole line bold: `**IMPORTANT: <answer> - <why>**`. Omit
  when there are none.
- **Known gaps** - what will not work or will not be done once merged, in the
  diff or the feature: an unhandled edge case or unhappy path, a risk, a known
  bug, a trade-off, a shortcut. Each with why it is accepted. Unhappy paths
  are handled by default. Only an edge case whose fix needs complexity, where
  risk, effort and ROI say skip, is left and listed. Omit when there are none.
- **Out of scope** - the plan's Out of scope list as it stands, one line each
  with why. Omit when it is `None`.
- **After merge**, **Follow-ups** (only fixes planned for later, each with its
  reason and its issue link if any: a won't-fix is a known gap), **QA** - only
  when they have content. QA stays last: `qa` writes it. QA on an older head
  says so in its summary: `(on <short sha>, before <change>)`.
- **Bottom line** - `Security-sensitive: <topics>` only when set. Otherwise
  no bottom line.
- **Drop** - rename tables, considered options (they live in the plan), test
  lists, "found in review / QA" lists, internal ids (projects, deployments,
  dashboards), file names.

### Budget

At most 25 non-empty visible lines, each collapsed `<details>` counting as its
summary. Measure it, never guess:
`python3 -I ~/.claude/skills/pr-description/scripts/visible_lines.py <body.md>`.

## Style

The "Writing for people" rules in your instructions apply. On top:

- The visuals carry the explanation; prose only fills the gaps.
- Start with the change itself and stop when it is told: the reader has the
  title, so a preamble or a closing summary only repeats it.
- The user's domain language - the terms in the code and in `GLOSSARY.md` if
  the repository has one - not generic words.
- No proof means say so. An empty claim is worse than an honest "not run".
- Leave out what CI already shows: local `just` runs, "lint passes", "tests
  pass", "it compiles", CI run links. The reviewer sees the checks, and a
  copied result goes stale.
- A PR or issue in another repository is its full URL,
  `https://github.com/<owner>/<repo>/pull/<n>`, since `#<n>` resolves to this
  repository and `owner/repo#<n>` shorthand does not render everywhere.

### Visuals

"Writing for people" in your instructions says which visual to pick. In a PR,
keep each under about 10 nodes, top-down, readable on a phone.

- Mermaid renders on GitHub. Any type fits where it shows the change best,
  such as `flowchart TD`, `sequenceDiagram` or `stateDiagram-v2`.
- UI changes: before/after screenshots, in Proof.

Quote mermaid labels that contain `()[]:;#` - `A["parse(x)"]` - since a syntax
error renders as an error box, not a diagram. A label like `"<Component />"`,
raw or `&lt;`-escaped, renders as an empty node on GitHub: write a plain label
such as `"Slot component"`.

### Collapsed blocks

A `<details>` block needs a blank line after `</summary>` and before
`</details>`. Without them the markdown inside renders raw (CommonMark 0.31.2,
section 4.6).

## Write it

Pass the body through a file so the shell does not mangle it: `gh pr create
--body-file <file>` for a new PR, `gh pr edit <n> --body-file <file>` for an
existing one. Write the file outside the repository, so it is never committed.

Before posting, run `vale-house <file>` to lint it against the house style.
Fix each error. Judge each warning: fix it, or keep the line for a reason.
In a rewrite, fix only the lines you changed. Verbatim text, such as a quoted
log, stays as it is.
Pass the real file: vale lints a missing path as text, so a typo passes
silently.

A rewrite keeps the shape, the budget and the bottom line. It keeps each
visual, except one that repeats another or shows nothing new. The focus
visual stays visible. Every open Follow-up, the Known gaps and the QA block
stay collapsed, never dropped. An old body's visible `## Follow-ups` or
`## QA` moves into its `<details>` block.
