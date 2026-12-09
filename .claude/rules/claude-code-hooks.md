---
paths:
  - "programs/claude-code/hooks/**"
  - "programs/claude-code/wake/**"
---

## Claude Code backend: hooks

`hooks/` holds Claude's side of the vendor-free hooks: the `contract` it
relies on and the `adapter` its settings point at. The hooks themselves, the
guards among them, are the frontend's (`agents-frontend.md`).
`checks.python-tests` tests both; its `adapter/test_guards.py` runs every
flavor's settings.json hook commands on Claude payloads shaped as the snapshot
recorded.

### `contract`

The hooks rely on what Claude Code sends and honours: payload keys, tool
names (`SubagentHandback` among them), `SessionStart` sources, cwd, and
`updatedInput`. `just probe-agents-hooks` snapshots that from the real client
against `model.py`, a scripted Messages API on 127.0.0.1, in auto mode, the
one mode that offers `SubagentHandback`. A Claude Code update must run it
(`dependency-updates.md`). A new request kind the mock does not know fails
with a 400 naming it: extend `model.py`, not the snapshot.

`just probe-agents-hooks --live` (`live.py`) runs one real haiku session with
the person's login: a typed skill, a Skill call, a denied Bash call,
subagents at depth 1 and 2, one in the background, and a background one the
lead stops with `TaskStop`. Pure `checks` over the hook
payloads and the transcripts they name assert the events, their linked ids,
and that additionalContext and the deny reason reach the model. A transcript
line counts only through its `message`: the client also logs each hook's raw
output there. `test_live.py` runs them over `fixtures/live-run.json`, one real
run. Managed settings that allow only Anthropic's API refuse the mock, so a
factory runs `--live` and the offline probe prints REFUSED.

### `adapter`

`agent-hook-claude <tools.json> <manifest.json>` is what `codegen/hooks.nix`
registers for a profile's vendor-free hooks (`agents-frontend.md`). It turns
Claude's hook JSON into the neutral event, runs the frontend's dispatcher in
process and prints the folded result as Claude's output. A tool with no
vendor-free name reaches it as `other`, only where a hook names no tools: such
an event's entry has no matcher. It reads the calling agent's own transcript
tail for a shell call's `history` and a result's `context`; an unreadable one
gives none. Input it cannot read exits 1, which Claude shows and lets the call
go on.

| Claude event | Neutral event | Output |
|---|---|---|
| `SessionStart` | `sessionStart` | `additionalContext` |
| `PreToolUse` | `beforeTool` | `permissionDecision: deny` and its reason, or `additionalContext` |
| `PostToolUse` | `afterTool` | `additionalContext` |
| `SubagentStart` (no matcher) | `agentStart`, `agent_type` as the role | `additionalContext` |
| `UserPromptExpansion` (no matcher) | `promptExpansion`, `command_name` as the skill | `additionalContext` |
| `SubagentStop` and `Stop` (no matcher) | `agentStop`, the lead's with no agent; `running`: the `background_tasks` of type `subagent` with status `running` | nothing: any context or decision there keeps the agent going |
| `StopFailure` (no matcher) | `agentError`: `error` mapped to a neutral `error_type` (`CLAUDE_ERRORS`, an unseen one `unknown`), `detail` the `last_assistant_message`, else `error_details`, else "" | nothing: Claude ignores it |
| `SessionEnd` (no matcher, `timeout` 5 s) | `sessionEnded`, no agent; `reason` mapped to a neutral one, an unseen one `other` | nothing: Claude ignores it |

Every event names the session's `transcript_path`, and its `launch_dir`:
`CLAUDE_PROJECT_DIR` from the hook's env, which a `cd` leaves put. Every
event of the lead names its `lead_role`: under `--agent <role>` (or settings'
`agent`) Claude sends that role as `agent_type` with no `agent_id` on each of
the lead's hooks; with none, `lead_role` is null. The lead stays no `agent`. A `PreToolUse` or
`PostToolUse` names its `tool_use_id` as `call`. A `SubagentHandback` call
and a `SubagentStop` carry the subagent's `usage`: the sum over its whole
transcript (`subagents/agent-<id>.jsonl`), each request once by message id,
`input_tokens` with what the cache read and wrote. Not the `Agent` result's
`usage`: per the hooks docs it covers the final request only. A
`SessionStart` appends `export STATE_SESSION=<session_id>`, shell-quoted, to
`$CLAUDE_ENV_FILE`, so the agents' own `state` calls name their session.

A stop's `final_message` is Claude's `last_assistant_message` when it sends
one (only when the agent's last block is text), else the last text of the
agent's own transcript tail, which Claude may not have flushed yet. The
kernel ends a subagent's span on it with no hand-back; a real hand-back
that follows (Claude re-prompts an agent that stopped without one)
replaces that end.

The lead's `Stop` carries the `waits` of Claude's retry watchdog in its last
turn: no hook fires during one. The adapter reads the main transcript back
from its end to the turn's last prompt (a `user` line, not `isMeta`, not a
tool result). Each run of `system`/`api_error` lines is one wait: from the
first, to the next `assistant` line or else the last, its attempts the lines,
its status the last one's. That format is undocumented: a line that does not
match is skipped. The kernel records each as `watchdog_wait` in every run the
session is bound to. A subagent's waits are on no disk: its stop sends none.

A `StopFailure` fires for a subagent too, and no `SubagentStop` follows
it; on the lead it replaces `Stop`. The kernel ends a failed subagent's
span as a stop with no hand-back, and records the error, and a session's
end, in every run the session is bound to.

`TaskStop` is the tool `stopAgent`; its input names the stopped agent as
`task_id`. A background agent its lead stops with it gets no `SubagentStop`,
and at a background agent's own `SubagentStop` it is still listed running.

Only documented hook features, and no field outside Claude's hooks docs.

**No hook rewrites tool input (`updatedInput`): it denies with a reason.**
Auto mode reviews the input the agent wrote and refuses a rewrite, so every
rewritten spawn cost a resend and a cache miss (d3af793b, #343). Use it only
once a probe (`just probe-agents-hooks`) proves the rewrite costs neither.

### State hooks on Claude

The kernel's (`kernel/hooks.nix`, ADR 0016); what Claude gives them:

- **Binding.** `$XDG_STATE_HOME/state/bindings/<session_id>/<agent_id>` (the
  lead's `main`) holds the run id only: the `run <id>` line `state init`
  prints. The run store places the run at its worktree, and no pointer file
  exists. `PostToolUse` on `Bash` binds the caller
  when the command ran `state init`, `state init --resume <run>` too, and
  records `session_started` (trigger `init`) when another session bound the run last; on `Agent`, `tool_response.agentId` binds a spawned worker to
  its spawner's run and links it to the span its spawn's `tool_use_id`
  opened. It fires at launch for a background spawn, after the
  hand-back for a foreground one, so a hand-back seen first is stashed in
  `handback-<agent_id>.json` and recorded at the bind.
- **Resolution.** A hook acts on the caller's bound run; only the lead falls
  back to its `cwd`, the live run the store places at that worktree. A
  subagent's `cwd` is its spawner's. Once the bound
  worktree is removed (its PR merged), the caller's hooks stay quiet. A reply
  about a run starts `run <id>: `, an error too; only an error before any
  run is known names none.
- **Deny.** `PreToolUse` on `Bash`: a `state` call that reads a run (not
  `init`, `init --resume` or help) whose directory, the `cwd` or a `cd <dir>` before it, is in another git
  worktree than the one the store places the bound run at is denied with
  `fix: cd <that worktree> && state ...`. Reading another run, `show`, `pending` or `brief` too, is that run's
  agent's job. A command the simple reader cannot follow passes. Once
  another session's `state init` bound the run (its latest `session_started`
  with trigger `init`), the old session's `state` calls are denied with
  `was taken over by session <s> at seq <n>` and a `fix:` line that says to
  stop, no `cd`.
- **Guard.** Part of `route`, which also runs `PreToolUse` on `Edit`,
  `Write` and `Agent`. A lead bound to no run (a role that leads a flow,
  spawned or the root session's `lead_role` as `claude --agent review-lead`
  starts it, or an agent that began a lead skill, marked by **Begin** in its
  slot's `lead-<agent_id>`) is denied `Edit`, `Write`, `Agent` and a `Bash`
  `git commit`, `git push`, `gh pr create` or `gh pr merge` (any command of a
  compound, `git -C <dir>` too), with its lead skill's `state init` line as
  the fix (`initFixes`); in a worktree whose live run binds no session, a
  `fix: state init --resume <run>` line comes first and the new-run line
  second. A spawned lead's fix is its prompt's `state init` line; a root
  one's is its flow's own `state init` line. An interactive root, started
  as no role, is never gated by role. Reads, research, `state` and a
  command the reader cannot follow pass; other agents are never guarded.
  `NotebookEdit` is not guarded: naming it would grant it to every editing
  role.
- **Self-check.** `PreToolUse` on `SubagentHandback` of a reviewer whose
  span is open parses its report with the attempt's own parser
  (`Attempt.reportError`). A foreground reviewer is not linked yet: its span
  is any open span of its role no other agent holds, and its report fails
  only when it fails for each. One that does not parse is denied with the
  parse error and the `state render review-handback` fix, so the reviewer
  rewrites it. Two denials per agent (`check-<agent id>` in its slot), then the report
  ends the span rejected and the lead's retry follows. It is the hand-back
  call, not `SubagentStop`: the hand-back hook logs the report before the
  stop fires.
- **Begin.** `SubagentStart` tells a lead role, and a review-lead at a
  review fork, its run starts at the `state init` line in its prompt. A
  worker in a run gets one job's brief: the one open span of its role no
  other agent holds, which it binds. With
  none or several, or a reply over the 10,000-unit context cap, it gets one
  line naming `state brief --self`. An agent already bound keeps its job.
  With no run in its cwd, a worker gets nothing: its prompt is its brief.
  `UserPromptExpansion` of a typed lead skill (`/engineer`,
  `/10x-engineer` or `/architect`), and `PreToolUse` on `Skill`
  naming one, tell it to begin with `state` and mark it a lead. The typed
  expansion's `command_args` are stashed as the run's goal, logged when its
  `state init` binds; `resume <run>` never is.

### The lead's sleeper

`wake/` (`claude-wake`) is Claude-only, an `asyncRewake` entry of its own on
`Stop` and `StopFailure`: the vendor-free adapter cannot carry a Claude field,
and OpenCode's plugin would block on it. It runs `state wake arm`, sleeps past
the stall threshold (`kernel/stall.json`), then `state wake check`, whose exit
2 alone wakes the lead.

It sleeps in 10 s polls of `state wake ended`, which exits 0 once a span the
lead spawned ended since the newest arm; the sleeper then exits 0. Claude
Code runs an asyncRewake hook inline in a text `-p "<prompt>"` session, the
turn open until it exits, so the child's notification would wait out the
sleep. Exiting lets it start the lead's next turn, whose `Stop` arms again.
Only a child's end exits early: no other event is sure to start a turn. A
child that ends just before the arm, its notification still in flight, is
not seen: that turn waits the full sleep, as before.

### Secret files

The `Read` deny rules and the shell's `secret-guard` are in
`claude-code-codegen.md` ("Secret file guard").
