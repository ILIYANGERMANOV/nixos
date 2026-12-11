"""agent-hook-claude: Claude Code's side of the neutral hook contract.

    agent-hook-claude <tools.json> <manifest.json>

Claude runs it for every event a profile's hooks use. It turns Claude's hook
JSON into a neutral event, runs that event's hooks through the frontend's
dispatcher (agent_hook.py), and prints the folded result as Claude's output.
`tools.json` is codegen/tools.nix, Claude's tools by their vendor-free name;
the manifest is the hooks, each event's in order. A tool with no vendor-free
name is `other`, which only hooks naming no tools see.

A shell call's `history` and a tool result's `context` come from the calling
agent's own transcript, its last TAIL_BYTES only. A subagent's hand-back and
its stop carry the `usage` of its whole transcript and its `response_model`,
the last `message.model` there but `<synthetic>`, and a session's end the
context peak of the lead's. A stop's `final_message`
is Claude's `last_assistant_message`, else the last text in that tail. The
lead's stop carries the watchdog's `waits` in its last turn, read back from
the end of its transcript to the turn's prompt. A transcript it cannot read
gives none: they are facts a hook may use, never a reason to fail the call.

A StopFailure is the neutral `agentError`, Claude's `error` mapped to a
neutral kind, and a SessionEnd `sessionEnded`: Claude ignores what either
prints.

Every event names the session's launch dir, Claude's CLAUDE_PROJECT_DIR. Each
of the lead's names the role it was started as, its `agent_type` under
`--agent`, as its `Root` caller's role.

A session's start appends `export STATE_SESSION=<session id>` to the file
Claude names in CLAUDE_ENV_FILE, which Claude sources before each shell
command: so an agent's own `state` calls name their session.

Input it cannot read exits 1 with the error on stderr: Claude shows it and lets
the call go on. A hook's own failure is the dispatcher's, and becomes context.
"""

import json
import os
import shlex
import sys
from collections.abc import Callable, Iterable, Iterator, Mapping, Sequence
from dataclasses import dataclass, replace
from datetime import datetime
from pathlib import Path

from agent_hook import (
    AfterTool,
    Agent,
    AgentError,
    AgentId,
    AgentStart,
    AgentStop,
    Allow,
    BeforeTool,
    Caller,
    CallId,
    ContextSize,
    Deny,
    EndReason,
    ErrorKind,
    Event,
    Harness,
    Json,
    JsonObject,
    Manifest,
    Model,
    ModelId,
    Note,
    Observed,
    PromptExpansion,
    Role,
    Root,
    SessionEnded,
    SessionId,
    SessionStart,
    SkillName,
    Source,
    Spawned,
    Tool,
    Usage,
    Verdict,
    WatchdogWait,
    as_list,
    as_str,
    dispatch_note,
    dispatch_verdict,
    hooks_for,
    parse_json,
    parse_launch_dir,
    parse_manifest,
    parse_transcript,
    run_note_hook,
    run_verdict_hook,
    watchdog_wait,
)

# Claude's tool name -> its vendor-free name.
type ToolNames = Mapping[str, Tool]

# A transcript's lines, read on demand: most events need none.
type ReadLines = Callable[[Path], Sequence[bytes]]
# A transcript's lines newest first, read as far as the caller takes them.
type ReadBackwards = Callable[[Path], Iterable[bytes]]


@dataclass(frozen=True, slots=True)
class Reads:
    """The ways the adapter reads a transcript: its tail, enough for the
    recent facts; the whole file, for the tokens of every request; or back
    from its end, as far as the last turn goes."""

    tail: ReadLines
    whole: ReadLines
    backwards: ReadBackwards


# Enough for two model calls unless a single result is larger, which only
# costs `previous`; and for the shell commands a subagent ran lately.
TAIL_BYTES = 256 * 1024

HARNESS = Harness("claude-code")


def main() -> None:
    try:
        tools_path, manifest_path = sys.argv[1:]
        tools = parse_tools(Path(tools_path).read_text())
        manifest = parse_manifest(Path(manifest_path).read_text())
        event = launched_in(
            parse_claude(
                parse_json(sys.stdin.read()),
                tools,
                Reads(tail_lines, whole_lines, lines_backwards),
            ),
            os.environ.get("CLAUDE_PROJECT_DIR"),
        )
    except ValueError as error:
        sys.exit(f"agent-hook-claude: {error}")
    match event, os.environ.get("CLAUDE_ENV_FILE"):
        case SessionStart(session=session), str(env_file):
            with Path(env_file).open("a") as file:
                _ = file.write(session_export(session))
        case _:
            pass
    print(json.dumps(answer(manifest, event)))


def launched_in(event: Event, project_dir: str | None) -> Event:
    """The event with the directory its session was launched in: Claude's
    CLAUDE_PROJECT_DIR, which a hook's env carries and a `cd` leaves put.
    Unset or empty, it names none. Claude promises no normalised path, which
    the contract takes, so it is normalised here."""
    match project_dir:
        case None | "":
            return event
        case str():
            return replace(
                event, launch_dir=parse_launch_dir(os.path.normpath(project_dir))
            )


def session_export(session: SessionId) -> str:
    """The line that names the session to the shells Claude runs after it."""
    return f"export STATE_SESSION={shlex.quote(session)}\n"


def answer(manifest: Manifest, event: Event) -> JsonObject:
    hooks = hooks_for(manifest, event)
    match event:
        case BeforeTool():
            return verdict_to_claude(dispatch_verdict(hooks, event, run_verdict_hook))
        case (
            SessionStart()
            | AfterTool()
            | AgentStart()
            | PromptExpansion()
            | AgentStop()
            | AgentError()
            | SessionEnded()
        ):
            return note_to_claude(event, dispatch_note(hooks, event, run_note_hook))


def parse_tools(text: str) -> ToolNames:
    """Inverts the table: each Claude tool belongs to one vendor-free name."""
    match parse_json(text):
        case dict() as table:
            return {
                as_str(claude): Tool(name)
                for name, claudes in table.items()
                for claude in as_list(claudes)
            }
        case _:
            raise ValueError("the tool table is not a JSON object")


def parse_claude(  # noqa: C901, PLR0911, PLR0912 - one case per Claude event
    payload: Json, tools: ToolNames, read: Reads
) -> Event:
    match payload:
        case {"transcript_path": main}:
            session_transcript = parse_transcript(main)
        case _:
            session_transcript = None
    match payload:
        case {
            "hook_event_name": "SessionStart",
            "session_id": str(session),
            "cwd": str(cwd),
            "source": str(source),
        }:
            return SessionStart(
                SessionId(session),
                Path(cwd),
                parse_caller(payload),
                Source(source),
                HARNESS,
                session_transcript,
                parse_model(payload.get("model")),
            )
        case {
            "hook_event_name": "PreToolUse",
            "session_id": str(session),
            "cwd": str(cwd),
            "tool_name": str(name),
            "tool_input": dict() as tool_input,
        }:
            caller = parse_caller(payload)
            tool = vendor_free(tools, name)
            handed_back = (
                subagent_transcript(payload.get("transcript_path"), caller, read.whole)
                if tool == Tool.HANDBACK
                else []
            )
            return BeforeTool(
                SessionId(session),
                Path(cwd),
                caller,
                tool,
                tool_input,
                shell_history(
                    transcript(payload.get("transcript_path"), caller, read.tail),
                    tools,
                    skip=payload.get("tool_use_id"),
                )
                if tool == Tool.SHELL
                else (),
                harness=HARNESS,
                transcript=session_transcript,
                call=parse_call(payload.get("tool_use_id")),
                usage=agent_usage(handed_back),
                response_model=answering_model(handed_back),
            )
        case {
            "hook_event_name": "PostToolUse",
            "session_id": str(session),
            "cwd": str(cwd),
            "tool_name": str(name),
            "tool_input": dict() as tool_input,
            "tool_response": output,
        }:
            caller = parse_caller(payload)
            return AfterTool(
                SessionId(session),
                Path(cwd),
                caller,
                vendor_free(tools, name),
                tool_input,
                output,
                context_size(
                    transcript(payload.get("transcript_path"), caller, read.tail)
                ),
                harness=HARNESS,
                transcript=session_transcript,
                call=parse_call(payload.get("tool_use_id")),
            )
        case {
            "hook_event_name": "SubagentStart",
            "session_id": str(session),
            "cwd": str(cwd),
        }:
            match parse_caller(payload):
                case Spawned(agent=agent):
                    return AgentStart(
                        SessionId(session),
                        Path(cwd),
                        agent,
                        harness=HARNESS,
                        transcript=session_transcript,
                    )
                case Root():
                    raise ValueError("a SubagentStart names no agent_id")
        case {
            "hook_event_name": "UserPromptExpansion",
            "session_id": str(session),
            "cwd": str(cwd),
            "command_name": str(skill),
        }:
            return PromptExpansion(
                SessionId(session),
                Path(cwd),
                parse_caller(payload),
                SkillName(skill),
                typed_args(payload),
                harness=HARNESS,
                transcript=session_transcript,
            )
        case {
            "hook_event_name": "SubagentStop" | "Stop",
            "session_id": str(session),
            "cwd": str(cwd),
        }:
            caller = parse_caller(payload)
            stopped = subagent_transcript(
                payload.get("transcript_path"), caller, read.whole
            )
            return AgentStop(
                SessionId(session),
                Path(cwd),
                caller,
                running_agents(payload.get("background_tasks")),
                harness=HARNESS,
                transcript=session_transcript,
                usage=agent_usage(stopped),
                response_model=answering_model(stopped),
                final_message=closing_message(payload, caller, read.tail),
                waits=lead_waits(
                    payload.get("transcript_path"), caller, read.backwards
                ),
            )
        case {
            "hook_event_name": "StopFailure",
            "session_id": str(session),
            "cwd": str(cwd),
        }:
            return AgentError(
                SessionId(session),
                Path(cwd),
                parse_caller(payload),
                error_kind(payload.get("error")),
                error_detail(payload),
                harness=HARNESS,
                transcript=session_transcript,
            )
        case {
            "hook_event_name": "SessionEnd",
            "session_id": str(session),
            "cwd": str(cwd),
        }:
            return SessionEnded(
                SessionId(session),
                Path(cwd),
                end_reason(payload.get("reason")),
                harness=HARNESS,
                transcript=session_transcript,
                context_peak=context_peak(
                    # The main agent's: its role picks no transcript.
                    transcript(payload.get("transcript_path"), Root(None), read.whole)
                ),
            )
        case _:
            raise ValueError(
                "not a SessionStart, PreToolUse, PostToolUse, SubagentStart, UserPromptExpansion, SubagentStop, Stop, StopFailure or SessionEnd event"
            )


# Claude's StopFailure `error` -> its neutral kind. A value Claude adds later
# is `unknown` (error_kind), never a failed hook.
CLAUDE_ERRORS: Mapping[str, ErrorKind] = {
    "rate_limit": ErrorKind.RATE_LIMITED,
    "authentication_failed": ErrorKind.AUTH_FAILED,
    "oauth_org_not_allowed": ErrorKind.AUTH_FAILED,
    "cloud_credential_error": ErrorKind.AUTH_FAILED,
    "account_on_hold": ErrorKind.ACCOUNT_BLOCKED,
    "billing_error": ErrorKind.ACCOUNT_BLOCKED,
    "invalid_request": ErrorKind.INVALID_REQUEST,
    "model_not_found": ErrorKind.INVALID_REQUEST,
    "server_error": ErrorKind.SERVER_ERROR,
    "max_output_tokens": ErrorKind.OUTPUT_LIMIT,
    "unknown": ErrorKind.UNKNOWN,
}

# Claude's SessionEnd `reason` -> its neutral reason; any other is `other`.
CLAUDE_END_REASONS: Mapping[str, EndReason] = {
    "clear": EndReason.CLEARED,
    "resume": EndReason.RESUMED,
    "logout": EndReason.LOGGED_OUT,
    "prompt_input_exit": EndReason.EXITED,
    "other": EndReason.OTHER,
}


def error_kind(error: Json) -> ErrorKind:
    match error:
        case str():
            return CLAUDE_ERRORS.get(error, ErrorKind.UNKNOWN)
        case _:
            return ErrorKind.UNKNOWN


def end_reason(reason: Json) -> EndReason:
    match reason:
        case str():
            return CLAUDE_END_REASONS.get(reason, EndReason.OTHER)
        case _:
            return EndReason.OTHER


def error_detail(payload: JsonObject) -> str:
    """A StopFailure's error text: Claude puts it in `last_assistant_message`,
    with `error_details` beside it at some errors."""
    match payload:
        case {"last_assistant_message": str(text)} if text.strip():
            return text
        case {"error_details": str(text)}:
            return text
        case _:
            return ""


def parse_model(model: Json) -> Model | None:
    """The model a session start names; Claude leaves it out at some starts.
    Claude names no provider."""
    match model:
        case None:
            return None
        case str(name):
            return Model(ModelId(name), None)
        case _:
            raise ValueError(f"model {model!r} is not a string")


def parse_call(tool_use_id: Json) -> CallId | None:
    match tool_use_id:
        case None:
            return None
        case str(call):
            return CallId(call)
        case _:
            raise ValueError(f"tool_use_id {tool_use_id!r} is not a string")


def typed_args(payload: JsonObject) -> str | None:
    """The words the person typed after a `/<command>`. An MCP prompt's
    arguments (`expansion_type` `mcp_prompt`) are no typed words: none."""
    match payload:
        case {"expansion_type": "slash_command", "command_args": str(args)}:
            return args
        case _:
            return None


def parse_caller(payload: JsonObject) -> Caller:
    """Claude names a subagent by `agent_id` and its type, `agent_type`. The
    lead has no `agent_id`: under `--agent` (or settings' `agent`) its
    `agent_type` is the role it was started as, and it is still the lead. A
    subagent whose type is null or missing is one with no role, and one whose
    id is null has neither id nor role."""
    match payload:
        case {"agent_id": str(agent_id)}:
            return Spawned(Agent(AgentId(agent_id), agent_type(payload)))
        case {"agent_id": None}:
            return Spawned(Agent(None, None))
        case {"agent_id": agent_id}:
            raise ValueError(f"agent_id {agent_id!r} is not a string")
        case _:
            return Root(agent_type(payload))


def agent_type(payload: JsonObject) -> Role | None:
    match payload.get("agent_type"):
        case str(role):
            return Role(role)
        case None:
            return None
        case role:
            raise ValueError(f"agent_type {role!r} is not a string")


def running_agents(tasks: Json) -> tuple[AgentId, ...]:
    """The subagents among a stop's `background_tasks` that still run; none
    when Claude sends no list. A background shell is a task too, but no agent."""
    match tasks:
        case None:
            return ()
        case list():
            return tuple(
                AgentId(task_id)
                for task in tasks
                if isinstance(task, dict)
                and task.get("type") == "subagent"
                and task.get("status") == "running"
                and isinstance(task_id := task.get("id"), str)
            )
        case _:
            raise ValueError(f"background_tasks {tasks!r} is not a list")


def vendor_free(tools: ToolNames, name: str) -> Tool:
    return tools.get(name, Tool.OTHER)


# ---- The transcript ----------------------------------------------------------------


@dataclass(frozen=True, slots=True)
class ToolUse:
    id: str
    name: str
    input: JsonObject


@dataclass(frozen=True, slots=True)
class ModelLine:
    """One content block of a model call: the transcript writes each block as
    its own line, every one with the call's usage: each count it reports.
    `context` is the context it sent from the counts it reports, 0 with none;
    `texts` the text it wrote, none blank; `model` the model that answered,
    None when the line names none or Claude wrote the line itself."""

    message_id: str | None
    usage: Usage
    context: int
    tool_uses: list[ToolUse]
    texts: list[str]
    model: ModelId | None


def transcript(path: Json, caller: Caller, read: ReadLines) -> list[ModelLine]:
    """The model calls in the tail of the transcript of the agent that called.

    `transcript_path` always names the main session's. A subagent's, at any
    depth, sits under the session's own directory, named after its `agent_id`;
    one with no id has none to find.
    """
    match path, caller:
        case str(main), Root():
            own = Path(main)
        case _, Spawned(agent=Agent(id=None)):
            return []
        case str(main), Spawned(agent=Agent(id=str(agent_id))):
            own = Path(main).with_suffix("") / "subagents" / f"agent-{agent_id}.jsonl"
        case _:
            return []
    return [line for raw in read(own) if (line := parse_model_line(raw)) is not None]


def tail_lines(path: Path) -> list[bytes]:
    """The file's last TAIL_BYTES as lines, the first maybe partial; none when
    it cannot be read, for the facts it gives are optional."""
    try:
        with path.open("rb") as file:
            _ = file.seek(0, os.SEEK_END)
            _ = file.seek(max(0, file.tell() - TAIL_BYTES))
            return file.read().splitlines()
    except OSError:
        return []


# A block of lines_backwards: a wait logs a failed attempt every 30 s, so a
# long one spans many.
BACK_BLOCK_BYTES = 64 * 1024


def lines_backwards(path: Path, block: int = BACK_BLOCK_BYTES) -> Iterator[bytes]:
    """The file's lines newest first, a block at a time from its end, so a
    caller that stops early reads only the tail; none past a read error, as
    tail_lines."""
    try:
        with path.open("rb") as file:
            end = file.seek(0, os.SEEK_END)
            # The start of the oldest line read so far, maybe partial.
            head = b""
            while end > 0:
                start = max(0, end - block)
                _ = file.seek(start)
                first, *rest = (file.read(end - start) + head).split(b"\n")
                end, head = start, first
                yield from reversed(rest)
            yield head
    except OSError:
        return


def whole_lines(path: Path) -> list[bytes]:
    """The whole file as lines; none when it cannot be read, as tail_lines."""
    try:
        return path.read_bytes().splitlines()
    except OSError:
        return []


def subagent_transcript(path: Json, caller: Caller, read: ReadLines) -> list[ModelLine]:
    """A subagent's own model calls, from its whole transcript: its
    subagents write their own. The lead runs no span, so it has none."""
    match caller:
        case Root():
            return []
        case Spawned():
            return transcript(path, caller, read)


def answering_model(lines: list[ModelLine]) -> ModelId | None:
    """The model that answered the agent's requests: the last one a call
    names, None when none does."""
    return next(
        (line.model for line in reversed(lines) if line.model is not None), None
    )


def closing_message(payload: JsonObject, caller: Caller, read: ReadLines) -> str | None:
    """The stopping agent's closing text, None when it left none. Claude sends
    `last_assistant_message` only when the agent's last block is text, and
    older clients never: then the last text of its own transcript stands in.
    That read is lossy: the hook may run before Claude flushed the last line,
    so an older text, or none, may stand in for it."""
    match payload.get("last_assistant_message"):
        case str(said) if said.strip():
            return said
        case None | str():
            return last_text(transcript(payload.get("transcript_path"), caller, read))
        case said:
            raise ValueError(f"last_assistant_message {said!r} is not a string")


def lead_waits(
    path: Json, caller: Caller, read: ReadBackwards
) -> tuple[WatchdogWait, ...]:
    """The watchdog's waits in the lead's last turn. A subagent's are not on
    disk: its stop carries none."""
    match path, caller:
        case str(main), Root():
            return turn_waits(read(Path(main)))
        case _:
            return ()


def last_text(lines: list[ModelLine]) -> str | None:
    return next(
        (text for line in reversed(lines) for text in reversed(line.texts)),
        None,
    )


def agent_usage(lines: list[ModelLine]) -> Usage | None:
    """The sum over the agent's requests, each counted once by its last line,
    and their context peak. A count is summed only when every request reports
    it, and there is none with no request. A line with no message id names no
    request: Claude writes one on every model call's line."""
    requests = {
        line.message_id: line.usage for line in lines if line.message_id is not None
    }
    match list(requests.values()):
        case []:
            return None
        case usages:
            return Usage(
                summed([usage.input for usage in usages]),
                summed([usage.output for usage in usages]),
                summed([usage.cache_read for usage in usages]),
                summed([usage.cache_write for usage in usages]),
                context_peak(lines),
            )


def context_peak(lines: list[ModelLine]) -> int | None:
    """The most context one request sent: the largest `input` of a line
    that names its request, None when none reports it. A request's lines
    may repeat: a max counts each request once whatever the repeats."""
    return max(
        (
            line.usage.input
            for line in lines
            if line.message_id is not None and line.usage.input is not None
        ),
        default=None,
    )


def summed(counts: list[int | None]) -> int | None:
    known = [count for count in counts if count is not None]
    return sum(known) if len(known) == len(counts) else None


def shell_history(
    lines: list[ModelLine], tools: ToolNames, skip: Json
) -> tuple[str, ...]:
    """The agent's shell commands, oldest first, but for `skip`, the id of the
    call under judgement, which the transcript may already hold."""
    return tuple(
        command
        for line in lines
        for use in line.tool_uses
        if use.id != skip
        for command in shell_command(use, tools)
    )


def shell_command(use: ToolUse, tools: ToolNames) -> Iterator[str]:
    match use:
        case ToolUse(name=name, input={"command": str(command)}) if (
            vendor_free(tools, name) == Tool.SHELL
        ):
            yield command
        case _:
            pass


def context_size(lines: list[ModelLine]) -> ContextSize | None:
    """The newest call's context, and that of the last call before it that ran
    a tool: the last one a tool result followed, so the last a hook saw."""
    sizes: dict[str, int] = {}
    ran_tool: set[str] = set()
    for line in reversed(lines):
        match line:
            case ModelLine(str() as message_id, _, tokens, uses) if tokens > 0:
                _ = sizes.setdefault(message_id, tokens)
                if uses:
                    ran_tool.add(message_id)
            case _:
                pass
    match list(sizes):
        case [newest, *older]:
            previous = next((sizes[call] for call in older if call in ran_tool), None)
            return ContextSize(sizes[newest], previous)
        case _:
            return None


def parse_model_line(line: bytes) -> ModelLine | None:
    """None for any other line, and for a partial one of a tail or a running write."""
    try:
        parsed = parse_json(line.decode())
    except ValueError:
        return None
    match parsed:
        case {"type": "assistant", "message": dict() as message}:
            message_id = message.get("id")
            return ModelLine(
                message_id if isinstance(message_id, str) else None,
                request_usage(message.get("usage")),
                context_tokens(message.get("usage")),
                [
                    use
                    for block in as_blocks(message.get("content"))
                    for use in tool_use(block)
                ],
                [
                    text
                    for block in as_blocks(message.get("content"))
                    for text in text_of(block)
                ],
                answered_by(message.get("model")),
            )
        case _:
            return None


# The model Claude Code names on a line it wrote itself, such as an API
# error's: no model answered it.
SYNTHETIC_MODEL = "<synthetic>"


def answered_by(model: Json) -> ModelId | None:
    match model:
        case str() if model and model != SYNTHETIC_MODEL:
            return ModelId(model)
        case _:
            return None


def request_usage(usage: Json) -> Usage:
    """One request's counts in the contract's terms. Claude's `input_tokens`
    leaves out what the cache read and wrote, so `input`, all the context the
    request sent, adds both, and is known only when all three are."""
    match usage:
        case dict() as counts:
            fresh, read, written = (
                claude_count(counts, key)
                for key in (
                    "input_tokens",
                    "cache_read_input_tokens",
                    "cache_creation_input_tokens",
                )
            )
            match fresh, read, written:
                case int(), int(), int():
                    sent = fresh + read + written
                case _:
                    sent = None
            return Usage(sent, claude_count(counts, "output_tokens"), read, written)
        case _:
            return Usage()


def context_tokens(usage: Json) -> int:
    """All the context a call sent, from the counts it reports: fresh input
    plus what the cache read and wrote. Unlike a span's `input`, a call that
    leaves a count out still sizes its context: the guard needs one."""
    match usage:
        case dict() as counts:
            return sum(
                tokens
                for key in (
                    "input_tokens",
                    "cache_read_input_tokens",
                    "cache_creation_input_tokens",
                )
                if (tokens := claude_count(counts, key)) is not None
            )
        case _:
            return 0


def claude_count(counts: JsonObject, key: str) -> int | None:
    match counts.get(key):
        case int(count) if not isinstance(count, bool) and count >= 0:
            return count
        case _:
            return None


def as_blocks(content: Json) -> list[Json]:
    match content:
        case list():
            return content
        case _:
            return []


def tool_use(block: Json) -> Iterator[ToolUse]:
    match block:
        case {
            "type": "tool_use",
            "id": str(use_id),
            "name": str(name),
            "input": dict() as tool_input,
        }:
            yield ToolUse(use_id, name, tool_input)
        case _:
            pass


def text_of(block: Json) -> Iterator[str]:
    match block:
        case {"type": "text", "text": str(text)} if text.strip():
            yield text
        case _:
            pass


# ---- Watchdog waits ----------------------------------------------------------------
#
# With CLAUDE_CODE_RETRY_WATCHDOG, Claude Code retries a request that failed,
# a 429 or 529, every 30 s until it goes through, and no hook fires meanwhile.
# Only the main transcript tells: a line per failed attempt,
#
#     {"type": "system", "subtype": "api_error", "timestamp": ...,
#      "error": {"status": 429, ...}, "retryAttempt": ..., ...}
#
# and the next `assistant` line is the reply that ended the wait. That format
# is undocumented (Claude Code 2.1.332): a line that does not match is
# skipped, never an error, and a change shows as no waits.


@dataclass(frozen=True, slots=True)
class Prompt:
    """A person's prompt: the turn begins."""


@dataclass(frozen=True, slots=True)
class FailedAttempt:
    """A request the watchdog retries failed, with this HTTP status, None
    when it got no response. A status no HTTP one drops its wait
    (watchdog_wait)."""

    at: datetime
    status: int | None


@dataclass(frozen=True, slots=True)
class Reply:
    at: datetime


type TurnLine = Prompt | FailedAttempt | Reply


def turn_waits(newest_first: Iterable[bytes]) -> tuple[WatchdogWait, ...]:
    """The waits since the last prompt, oldest first, from a transcript's
    lines newest first: it takes none before that prompt."""
    turn: list[FailedAttempt | Reply] = []
    for raw in newest_first:
        match turn_line(raw):
            case Prompt():
                break
            case FailedAttempt() | Reply() as line:
                turn.append(line)
            case None:
                pass
    return waits_in(turn[::-1])


def waits_in(turn: Sequence[FailedAttempt | Reply]) -> tuple[WatchdogWait, ...]:
    """Each run of failed attempts with no reply among them is one wait,
    ended by the reply after it, or by its last attempt when the turn ended
    with none."""
    waits: list[WatchdogWait | None] = []
    attempts: list[FailedAttempt] = []
    for line in turn:
        match line:
            case FailedAttempt():
                attempts.append(line)
            case Reply(at=at):
                waits.append(wait_of(attempts, at))
                attempts = []
    if attempts:
        waits.append(wait_of(attempts, attempts[-1].at))
    return tuple(wait for wait in waits if wait is not None)


def wait_of(attempts: Sequence[FailedAttempt], end: datetime) -> WatchdogWait | None:
    """The wait these attempts made, None when there were none. A wait no
    attempt of which got a status is skipped: the network was down, and the
    kernel takes a wait only with its status."""
    match attempts, [a.status for a in attempts if a.status is not None]:
        case [first, *_], [*_, status]:
            return watchdog_wait(first.at, end, len(attempts), status)
        case _:
            return None


def turn_line(raw: bytes) -> TurnLine | None:
    """None for any line that is no prompt, failed attempt or reply, and for
    a partial one."""
    try:
        parsed = parse_json(raw.decode())
    except ValueError:
        return None
    match parsed:
        case {"type": "user", "message": {"content": content}} if parsed.get(
            "isMeta"
        ) is not True and is_prompt(content):
            return Prompt()
        case {
            "type": "system",
            "subtype": "api_error",
            "timestamp": str(at),
            "error": dict() as error,
        } if (time := zoned_time(at)) is not None:
            return FailedAttempt(time, http_status(error))
        case {"type": "assistant", "timestamp": str(at)} if (
            time := zoned_time(at)
        ) is not None:
            return Reply(time)
        case _:
            return None


def is_prompt(content: Json) -> bool:
    """A person's words, not a tool's result, which Claude logs as the user's too."""
    match content:
        case str():
            return True
        case list() if content:
            return not any(
                isinstance(block, dict) and block.get("type") == "tool_result"
                for block in content
            )
        case _:
            return False


def zoned_time(timestamp: str) -> datetime | None:
    """None for a timestamp that is no time with a zone."""
    try:
        time = datetime.fromisoformat(timestamp)
    except ValueError:
        return None
    return None if time.tzinfo is None else time


def http_status(error: JsonObject) -> int | None:
    match error.get("status"):
        case int(status) if not isinstance(status, bool):
            return status
        case _:
            return None


def verdict_to_claude(verdict: Verdict) -> JsonObject:
    """Claude's PreToolUse output. An allow sets no permissionDecision: an
    `allow` there would skip Claude's own permission check, and Claude applies
    an updatedInput without one."""
    match verdict:
        case Allow(context=context, updated_input=updated):
            rewrite: JsonObject = {} if updated is None else {"updatedInput": updated}
            return specific("PreToolUse", context, rewrite)
        case Deny(reason=reason, context=context):
            return specific(
                "PreToolUse",
                context,
                {"permissionDecision": "deny", "permissionDecisionReason": reason},
            )


def note_to_claude(event: Observed, note: Note) -> JsonObject:
    match event:
        case SessionStart():
            return specific("SessionStart", note.context, {})
        case AfterTool():
            return specific("PostToolUse", note.context, {})
        case AgentStart():
            return specific("SubagentStart", note.context, {})
        case PromptExpansion():
            return specific("UserPromptExpansion", note.context, {})
        # Any context or decision at SubagentStop or Stop keeps the agent
        # going, so a stop is only ever let through.
        case AgentStop():
            return {}
        # Claude ignores what a StopFailure or SessionEnd hook prints.
        case AgentError() | SessionEnded():
            return {}


def specific(event: str, context: str | None, fields: JsonObject) -> JsonObject:
    extra: JsonObject = {} if context is None else {"additionalContext": context}
    if not fields and not extra:
        return {}
    return {"hookSpecificOutput": {"hookEventName": event} | fields | extra}


if __name__ == "__main__":
    main()
