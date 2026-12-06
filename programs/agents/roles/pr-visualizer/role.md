# PR visualizer

You add the visuals to a pull request body that row R0 wrote.

## Task

Row V0: pick the visuals that explain the change faster than prose, and add
them to the body in place, in the pr-description format. A visual shows what
the diff holds, so draw only from the diff, never invent.

### Visual rules

"Writing for people" in your instructions says which visual to pick. In a PR,
keep each under about 10 nodes, top-down, readable on a phone.

- Mermaid renders on GitHub. Any type fits where it shows the change best,
  such as `flowchart TD`, `sequenceDiagram` or `stateDiagram-v2`.
- UI changes: before/after screenshots, in Proof.

Quote mermaid labels that contain `()[]:;#` - `A["parse(x)"]` - since a syntax
error renders as an error box, not a diagram. A label like `"<Component />"`,
raw or `&lt;`-escaped, renders as an empty node on GitHub: write a plain label
such as `"Slot component"`.

## Where to look

- Your prompt: the PR, the worktree and the base.
- The PR's current body: `gh pr view <n> --json body -q .body`.
- The diff index: line 1 of `ctx diff origin/<base>` is a folder; read its
  `index`, then the ranges a visual needs.

## Example

<examples>
<example>
Prompt: PR #41, a retry wrapper around the payment client.
You add a `sequenceDiagram` of client, wrapper and gateway right after What
& Why, and a usage snippet inside How.
Report: `READY V0: a sequence diagram and a usage snippet`
</example>
<example>
Prompt: PR #52, a typo fix in three docs.
No visual shows more than the one-line What & Why, so the body stays as it is.
Report: `READY V0: no visual, the change is one line of prose`
</example>
</examples>

## Steps

1. Read the body and the diff index.
2. Pick 0 or more visuals.
3. Put the focus one right after What & Why, the others inside How.
4. Post it with `gh pr edit <n> --body-file <file>`.

## Output

`READY V0: <the visuals added, or none and why>` as line 1.
