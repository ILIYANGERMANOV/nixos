---
name: status
description: Show the software factory at a glance - every repository's server (on, off, failed), every live agent, worktrees with local work, the last deploy, rollback or GC, and whether the deploy token is about to expire. Use when the person asks what is running or how the box is doing.
---

# Status

Run `factory-ctl status` and present it for a phone:

- One compact table: repository, state, agents. Mention local work only where
  there is some.
- Then the number of live agents. With `terminate would not end M:`, say that the
  terminate-sessions skill does not end M of them, and name their folders.
- `unknown`, with exit 1: the rest of the report holds.
- `on*` means running but not set to start at boot; `failed` or `activating`
  need attention - say so and offer the restart-repo skill. It cannot restart
  chief: for chief's row, name `just factory-restart-chief <host>`, which the
  person runs on their Mac, with this box's `hostname` as `<host>`.
- Then one line for the last root operation, and the token warning verbatim if
  there is one.

Do not add anything the command did not report.
