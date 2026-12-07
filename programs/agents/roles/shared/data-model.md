## Data model

Check every table, column, field, type, enum and piece of state the diff adds
or changes against the bar's **data-model violation**. A stored shape is the
most expensive thing to fix later, so read schemas and migrations first.

### Steps

1. **List the shapes.** Name every table, column, field, type, enum and piece
   of state the diff adds or changes: schemas and migrations first, then
   shared types, then UI state.
2. **Count the states.** Multiply the cases of each shape's fields and compare
   the result with the states the domain really has. More combinations than
   states is a candidate, unless a constraint rules the rest out.
3. **Look for a stored derived value**: `isExpired`, a total the code can
   recompute, or a copy of state another owner holds, such as
   `useState(props.user)`.
4. **Look for a missing constraint**: a uniqueness, reference or required
   field the domain has and the schema does not enforce.
5. **Look for a discarded fact**: an overwrite in place or a dropped column
   loses what nothing can recover.
6. **Check each candidate** against the list below, then refute it as the bar
   says.

### Not a violation

- A copy under a named performance need.
- A value that must survive a rule change.
- An expand step, such as a nullable column for a required field, whose
  contract step is planned in the PR body or an issue.
- A nullable field the domain maps to a SUM type, only when a constraint rules
  out the other combinations. `status`, a nullable `shipped_at` and `tracking`
  with no such constraint admit `pending` with a `shipped_at`: a violation.

### Severity and evidence

A finding needs a written rule the diff plainly contradicts: the engineering
instructions, `ui-coding` or the repo's written rules your instructions'
Repo rules list.
Then it is **major**. Its `trigger` names what a record can now hold or lose.
Its `evidence` quotes the rule verbatim with its file, next to the offending
lines.
