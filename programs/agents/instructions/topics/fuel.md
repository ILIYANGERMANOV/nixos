## Fuel table

An agent may raise or lower a subtask's Fuel. Only this table changes a step
by Fuel: a skill reads its row for what, its text how.

| Step | Low | Balanced | Max |
|---|---|---|---|
| Researchers | 1 for all, 8 calls, notes past the hand-back limit | up to 10, 15 calls, notes | one per group, 30 calls, notes, top 5 facts re-checked |
| Interview questions | up to 15 | up to 60 | up to 200 |
| Questions | up to 10 | up to 20 | up to 50 |
| Plan rounds | up to 5 | up to 10 | up to 30 |
| Slices per plan | up to 8 | up to 20 | up to 100 |
| Retries per slice | up to 1 | up to 2 | up to 5 |
| Successors per slice | up to 3 | up to 6 | up to 20 |
| Reviewers per plan | up to 5 | up to 8 | up to 100 |
| Retries per reviewer | up to 1 | up to 1 | up to 2 |
| Successors per reviewer | up to 1 | up to 2 | up to 3 |
| Feedback re-entries | up to 2 | up to 5 | up to 20 |
| Requirement groups | up to 1 | up to 4 | all |
| Skippable when trivial | `refine`, `refactor` | none | none |
| Refactor | unless trivial, quick: items 1-3, no `tests.md` | above about 100 changed lines | always |
| Skill dry run | new or rewritten skill | new or rewritten skill | any skill change |
| Review agents | `state reviewers`, or the Low sweep | `state reviewers`, one per group | `state reviewers`, one per group |
| Re-reviews | up to 1, blockers and Not met fixed only | up to 6 | up to 20 |
| Full review of a fix to | data model, auth | data model, auth | interface, data model, auth |
| Large fix widens on | rewritten history | rewritten history | history, size, file count |
| DEEP security | where tier or requirement says | where tier or requirement says | where tier or requirement says |

A task is trivial when it is clear, a revert undoes it, it is about 100
changed lines, and it touches no auth, CI, database, secrets, deploy, data
model, or skill and instruction beyond a typo.

Changed lines are additions plus deletions (`gh pr view --json
additions,deletions`), generated lockfiles aside.
