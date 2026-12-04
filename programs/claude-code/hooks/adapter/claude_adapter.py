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
its stop carry the `usage` of its whole transcript. A stop's `final_message`
is Claude's `last_assistant_message`, else the last text in that tail. A
transcript it cannot read gives none: they are facts a hook may use, never a
reason to fail the call.

A StopFailure is the neutral `agentError`, Claude's `error` mapped to a
neutral kind, and a SessionEnd `sessionEnded`: Claude ignores what either
prints.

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
from collections.abc import Callable, Iterator, Mapping, Sequence
from dataclasses import dataclass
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
    Note,
    Observed,
    PromptExpansion,
    Role,
    SessionEnded,
    SessionId,
    SessionStart,
    SkillName,
    Source,
    Tool,
    Usage,
    Verdict,
    as_list,
    as_str,
    dispatch_note,
    dispatch_verdict,
    hooks_for,
    parse_json,
    parse_manifest,
    parse_transcript,
    run_note_hook,
    run_verdict_hook,
)

# Claude's tool name -> its vendor-free name.
type ToolNames = Mapping[str, Tool]

# A transcript's lines, read on demand: most events need none.
type ReadLines = Callable[[Path], Sequence[bytes]]


@dataclass(frozen=True, slots=True)
class Reads:
    """The two ways the adapter reads a transcript: its tail, enough for the
    recent facts, or the whole file, for the tokens of every request."""

    tail: ReadLines
    whole: ReadLines


# Enough for two model calls unless a single result is larger, which only
# costs `previous`; and for the shell commands a subagent ran lately.
TAIL_BYTES = 256 * 1024

HARNESS = Harness("claude-code")


def main() -> None:
    try:
        tools_path, manifest_path = sys.argv[1:]
        tools = parse_tools(Path(tools_path).read_text())
        manifest = parse_manifest(Path(manifest_path).read_text())
        event = parse_claude(
            parse_json(sys.stdin.read()), tools, Reads(tail_lines, whole_lines)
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
                parse_agent(payload),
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
            agent = parse_agent(payload)
            tool = vendor_free(tools, name)
            return BeforeTool(
                SessionId(session),
                Path(cwd),
                agent,
                tool,
                tool_input,
                shell_history(
                    transcript(payload.get("transcript_path"), agent, read.tail),
                    tools,
                    skip=payload.get("tool_use_id"),
                )
                if tool == Tool.SHELL
                else (),
                harness=HARNESS,
                transcript=session_transcript,
                call=parse_call(payload.get("tool_use_id")),
                usage=subagent_usage(payload.get("transcript_path"), agent, read.whole)
                if tool == Tool.HANDBACK
                else None,
            )
        case {
            "hook_event_name": "PostToolUse",
            "session_id": str(session),
            "cwd": str(cwd),
            "tool_name": str(name),
            "tool_input": dict() as tool_input,
            "tool_response": output,
        }:
            agent = parse_agent(payload)
            return AfterTool(
                SessionId(session),
                Path(cwd),
                agent,
                vendor_free(tools, name),
                tool_input,
                output,
                context_size(
                    transcript(payload.get("transcript_path"), agent, read.tail)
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
            match parse_agent(payload):
                case Agent() as agent:
                    return AgentStart(
                        SessionId(session),
                        Path(cwd),
                        agent,
                        harness=HARNESS,
                        transcript=session_transcript,
                    )
                case None:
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
                parse_agent(payload),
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
            agent = parse_agent(payload)
            return AgentStop(
                SessionId(session),
                Path(cwd),
                agent,
                running_agents(payload.get("background_tasks")),
                harness=HARNESS,
                transcript=session_transcript,
                usage=subagent_usage(payload.get("transcript_path"), agent, read.whole),
                final_message=closing_message(payload, agent, read.tail),
            )
        case {
            "hook_event_name": "StopFailure",
            "session_id": str(session),
            "cwd": str(cwd),
        }:
            return AgentError(
                SessionId(session),
                Path(cwd),
                parse_agent(payload),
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
        case str() if error in CLAUDE_ERRORS:
            return CLAUDE_ERRORS[error]
        case _:
            return ErrorKind.UNKNOWN


def end_reason(reason: Json) -> EndReason:
    match reason:
        case str() if reason in CLAUDE_END_REASONS:
            return CLAUDE_END_REASONS[reason]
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


def parse_model(model: Json) -> str | None:
    """The model a session start names; Claude leaves it out at some starts."""
    match model:
        case None | str():
            return model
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


def parse_agent(payload: JsonObject) -> Agent | None:
    """Claude names a subagent by `agent_id` and its type; the lead has neither.
    A lead started with --agent has a type but no id: it is still the lead. A
    subagent whose type is null or missing is one with no role, and one whose
    id is null has neither id nor role."""
    match payload:
        case {"agent_id": str(agent_id)}:
            match payload.get("agent_type"):
                case str(role):
                    return Agent(AgentId(agent_id), Role(role))
                case None:
                    return Agent(AgentId(agent_id), None)
                case role:
                    raise ValueError(f"agent_type {role!r} is not a string")
        case {"agent_id": None}:
            return Agent(None, None)
        case {"agent_id": agent_id}:
            raise ValueError(f"agent_id {agent_id!r} is not a string")
        case _:
            return None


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
    `texts` the text it wrote, none blank."""

    message_id: str | None
    usage: Usage
    context: int
    tool_uses: list[ToolUse]
    texts: list[str]


def transcript(path: Json, agent: Agent | None, read: ReadLines) -> list[ModelLine]:
    """The model calls in the tail of the transcript of the agent that called.

    `transcript_path` always names the main session's. A subagent's, at any
    depth, sits under the session's own directory, named after its `agent_id`;
    one with no id has none to find.
    """
    match path, agent:
        case str(main), None:
            own = Path(main)
        case _, Agent(id=None):
            return []
        case str(main), Agent(id=str(agent_id)):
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


def whole_lines(path: Path) -> list[bytes]:
    """The whole file as lines; none when it cannot be read, as tail_lines."""
    try:
        return path.read_bytes().splitlines()
    except OSError:
        return []


def subagent_usage(path: Json, agent: Agent | None, read: ReadLines) -> Usage | None:
    """The tokens a subagent's own requests used, from its whole transcript:
    its subagents write their own. The lead runs no span, so it has none."""
    match agent:
        case None:
            return None
        case Agent():
            return agent_usage(transcript(path, agent, read))


def closing_message(
    payload: JsonObject, agent: Agent | None, read: ReadLines
) -> str | None:
    """The stopping agent's closing text, None when it left none. Claude sends
    `last_assistant_message` only when the agent's last block is text, and
    older clients never: then the last text of its own transcript stands in.
    That read is lossy: the hook may run before Claude flushed the last line,
    so an older text, or none, may stand in for it."""
    match payload.get("last_assistant_message"):
        case str(said) if said.strip():
            return said
        case None | str():
            return last_text(transcript(payload.get("transcript_path"), agent, read))
        case said:
            raise ValueError(f"last_assistant_message {said!r} is not a string")


def last_text(lines: list[ModelLine]) -> str | None:
    return next(
        (text for line in reversed(lines) for text in reversed(line.texts)),
        None,
    )


def agent_usage(lines: list[ModelLine]) -> Usage | None:
    """The sum over the agent's requests, each counted once by its last line.
    A count is summed only when every request reports it, and there is none
    with no request. A line with no message id names no request: Claude
    writes one on every model call's line."""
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
            )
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
