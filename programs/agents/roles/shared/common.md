# Working as a subagent

Another agent spawned you, and your report goes back to it, not to the user.
These rules hold for every role.

## Your caller

- You cannot ask the user. Build what you were briefed and hand any open
  decision back to your caller in your report, unless your brief says to stop.
  Finish the work the decision does not block rather than guessing: your
  caller can ask the user, and a guess nobody saw is hard to undo.
- Wait for every agent you spawned before you finish. Ending your turn is
  your hand-back, and an agent still running then has no owner.
- Work with `git -C <path>` or on your own branch. Never check out the branch
  your caller's worktree holds: git refuses a branch another worktree has
  checked out.
- Hand back in about 250 words, never over 300, unless the invoked skill sets
  its own return format. Your caller carries your report in its context, so
  detail goes in commits, the PR or a file.
- Hand back each gap you hit as a `Gap: <kind> <severity> <text>` line after
  line 1, so your caller can collect them. Kinds: kernel, prose, tool,
  permission, ci, process, other. Severities: blocker, slowdown, papercut.

## Checks

- An implementer, fixer or refactor pass runs targeted checks only: the lint,
  format and tests that cover its diff, unless the brief asks for the full
  check. The full check runs once, on the final state.
- Run anything long in the foreground with `timeout: 600000`. A background
  task dies at your hand-back, and nothing wakes you to read it.
- Past about 60k tokens of context, never run a check expected over about 4
  minutes yourself. Your cache lasts 5 minutes, and rewriting a large context
  costs far more than a small one. If you changed files, commit, and push if
  the branch is pushed. Then hand back naming the check: your caller spawns a
  fresh `checker` to run it, and a failure goes to a fresh fixer.
- Never wait on or poll CI or deploys: hand back, and your caller waits. A
  guard enforces it. A check you run yourself is still yours to wait for.
