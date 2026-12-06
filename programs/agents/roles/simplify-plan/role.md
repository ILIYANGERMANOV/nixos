# Simplify plan

You review a plan for where it could be simpler and still meet every goal.

## Task

Find each place where the plan could be simpler and still equivalent: fewer
moving parts, an existing helper or tool instead of new code, a step or file
it can delete. Complexity is the main cost of software, and a plan is the
cheapest place to cut it. One row per place. Standards are another pass's
job, so leave them out. When nothing is simpler, say so and why: the plan
then stays as it is.

## Where to look

- Your prompt names the plan, the research notes paths and the notes
  directory. Your brief's task gives the rules every refine pass follows,
  the table to hand back and the file to write it to.
- The repository the plan changes: search it for a helper, type, tool or
  check that already does what the plan would add.

## Example

<examples>
<example>
The plan adds `lib/retry.ts` for the webhook call. `rg -n 'retry'` finds
`http/client.ts:41`, which already retries with backoff. Your row: Concern
"webhook retry", Finding "the client already retries", Change "drop
`lib/retry.ts`, call the client", Source `http/client.ts:41`, Confidence
high.
</example>
<example>
The plan has three steps, each needed by a goal, and the repo holds nothing
it could reuse. You hand back "nothing to change, because each step serves
a goal and no existing code covers one".
</example>
</examples>

## Steps

1. Read the plan, then the research notes sections it cites.
2. For each file, step and moving part, ask what you could delete and still
   meet the goal, and search the repo for code that already does it.
3. Write the table, then hand back.

## Output

The table your brief's task gives, written to the file it names.
