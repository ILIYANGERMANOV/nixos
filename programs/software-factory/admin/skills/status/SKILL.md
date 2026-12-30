---
name: status
description: Show the software factory at a glance - every repository's server (on, off, failed), every live agent, worktrees with local work, the last deploy, rollback or GC, and whether the deploy token is about to expire. Use when the person asks what is running or how the box is doing.
---

# Status

Run `factory-ctl status` and present it for a phone:

- One compact table: repository, state, agents. Mention local work only where
  there is some.
- Then `Live agents: N`, the count of every agent on the box, those in tmux too.
  With `terminate would not end M:`, say that M of them are not ended by the
  terminate-sessions skill, and name their folders.
- `unknown`, with exit 1: the agents could not be listed. Say so, never 0. The
  rest of the report holds.
- `on*` means running but not set to start at boot; `failed` or `activating`
  need attention - say so and offer the restart-repo skill. It cannot restart
  chief: for chief's row, name `just factory-restart-chief <host>`, which the
  person runs on their Mac, with this box's `hostname` as `<host>`.
- Then one line for the last root operation, and the token warning verbatim if
  there is one.

Do not add anything the command did not report.
