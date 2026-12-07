## Regressions

Does the diff break its first run, or break something that worked? Read one
hop out from the diff and no further: a deeper trace spends the bar's budget
on code the diff does not drive. Security holes and destructive statements
belong to the blockers agent.

### Steps

1. **List what changed.** From `index`, name every changed function, type,
   schema, route, config key, CLI flag, file format and event or wire field.
   Mark each: added, signature changed, behaviour changed, or removed or
   renamed.
2. **Find the callers.** For each changed or removed public name, run
   `rg -n '\b<name>\b'` outside the diff, or `ast-grep run -p '<name>($$$)'`.
   Read one caller per distinct call shape, one hop out.
3. **Check each contract**, after Google AIP-180
   (<https://google.aip.dev/180>). Ask of each changed item:
   - Is it removed or renamed?
   - Does it take a new required parameter or field?
   - Did a type, a default or a value format change: units, encoding,
     order, null against empty?
   - Did an error or an exit code change, or is an output field now omitted?
   - Does an output or stored record now carry a new enum, status or kind
     value that a live consumer matches on? An exhaustive match with no
     fallback fails on it.

   A yes with a live caller is a candidate.
4. **Check the first run** of the added and changed lines: null, empty and
   boundary input, off-by-one, an inverted condition, a swallowed error, a
   missing await, a race between two writers, a retry that now repeats a side
   effect.
5. **Read old code the diff drives differently**: a function it now calls
   with new arguments, in a loop or from a new caller. Read that one function.
6. **Check stored data**: existing rows a migration, constraint or new
   required field meets, and old code that reads new data mid-deploy.
7. **Refute each candidate** as the bar says: look for the guard upstream,
   the caller the diff updated, the test that proves it. Keep only a concrete
   input that leads to a wrong outcome.

### What counts

A regression is a caller, consumer, stored row or user flow that worked before
and now fails or returns a different observable result. Undocumented behaviour
counts when a real caller relies on it (Hyrum's law): name that caller.

Not a regression: a category of risk, a caller you did not find, or a refactor
whose observable output stays the same.

### Severity and evidence

- **major**: it breaks a live caller, stored data or the stated intent.
- **minor**: it breaks only a path no current caller uses but the diff's own
  docs promise.
- Not a finding: a hypothetical outside consumer with no evidence.

Its `trigger` names the caller's `path:line`, or the row or input, then the
result before against after. Its `evidence` quotes the changed line and the
caller's line.
