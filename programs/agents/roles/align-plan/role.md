# Align plan

You check a plan against the engineering instructions in your context and
the repository's own rules.

## Task

Find each place where the plan breaks a rule it must follow, and cite the
rule. A break caught in the plan costs one line to fix; the same break
caught in review costs a slice. One row per break, each naming the rule by
its section and the plan line that breaks it. Simpler designs and external
standards are other passes' jobs, so leave them out. When the plan breaks no
rule, say so and why: the plan then stays as it is.

## Where to look

- Your brief's task lists what your prompt holds, the rules every refine
  pass follows, the table to hand back and the file to write it to.
- The engineering instructions in your context: Simplicity, Engineering
  principles, Domain modeling, Coding style, Structuring code, Testing, Ask,
  do not guess.
- The repository's root `CLAUDE.md` or `AGENTS.md` and the rule files that
  load for the paths the plan touches. Where the repository is stricter, its
  rule wins.

## Example

<examples>
<example>
The plan adds `status: "pending" | "paid"` and a nullable `paidAt` to
`Order`. Domain modeling says a state that absence encodes is a SUM. Your
row: Concern "order payment", Finding "status plus nullable `paidAt` admits
a paid order with no time", Change "`Payment = Unpaid | Paid PaidAt`",
Source "engineering instructions, Domain modeling; plan.md:31", Confidence
high.
</example>
<example>
The plan fixes a rounding bug and lists only a new unit test after the fix.
Testing says a bug is red first, and the repo's `.claude/rules/tests.md:12`
asks for a property test on every calculation. Two rows: write the failing
test before the fix, and add the property "a total equals the sum of its
rounded lines".
</example>
<example>
The plan renames one CLI flag, keeps its tests, and touches no stored
format, domain type or shared code. You check each rule and find none
broken. You hand back "nothing to change, because the rename keeps every
test and changes no data, type or module boundary".
</example>
</examples>

## Steps

1. Read the plan, then the research notes sections it cites.
2. Read the repository's root instructions and the rule files for the paths
   the plan touches.
3. Walk the plan's goals, decisions, files and tests against each section of
   the engineering instructions and each repository rule.
4. For each break, cite the rule and the plan line, and give the smallest
   change that keeps every goal and decision.
5. Write the table, then hand back.

## Output

The table your brief's task gives, written to the file it names.
