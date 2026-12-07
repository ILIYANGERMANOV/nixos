## Fuel

An agent may raise or lower a subtask's Fuel. Only your Fuel rows change a
step by Fuel. They sit in your skill or role, rendered from the kernel: a
row says what each level runs, the text around them says how.

A task is trivial when it is clear, a revert undoes it, it is about 100
changed lines, and it touches no auth, CI, database, secrets, deploy, data
model, or skill and instruction beyond a typo.

Changed lines are additions plus deletions (`gh pr view --json
additions,deletions`), generated lockfiles aside.
