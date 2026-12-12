"""The neutral hook contract, the same for every agent, and the dispatcher.

A hook is a program. It reads one event as JSON on stdin and prints one result
as JSON on stdout, or nothing, which allows:

    stdin:  {event, session, cwd, agent: {id, role} | null, lead_role, harness,
             transcript_path, launch_dir, tool, call, input, output, source,
             request_model, provider_name, origin, history, context,
             skill, running, usage, response_model, final_message, error_type,
             detail, reason, context_peak_tokens, waits}
    stdout: beforeTool: {decision: allow | deny, reason, context, updatedInput}
            sessionStart, afterTool, agentStart, promptExpansion: {context}
            agentStop, agentError, sessionEnded: dropped

`agent` is null for the lead; a subagent's `id` is null when its agent gives
none, and its `role` null when its agent names none. `lead_role` is the role
the lead's session was started as (Claude Code's `--agent`, OpenCode's
`run --agent`), OpenTelemetry's `gen_ai.agent.name`: null when it was started
as none, and on every event `agent` names, an agentStart and a sessionEnded.
It is no `agent`: the lead stays the lead. `tool` is `other` for a tool the vocabulary has no name for, which
only a hook declared with no tools sees. A backend fills two facts from what
the agent has done so far, so a hook needs no state of its own:

    history: beforeTool: the agent's recent shell commands, oldest first,
             the call under judgement not among them; [] for any other tool
             or when the backend cannot tell
    context: afterTool: {tokens, previous} | null, the tokens of context the
             newest model call sent, and those of the last earlier call that
             ran a tool (null when there is none); null when unknown

Every event names the harness that runs the session (`harness`, its
backend's own constant: `claude-code`, `opencode`) and, as `null` when its
harness gives none, the session's transcript file (`transcript_path`, an
absolute path) and the directory the session was launched in (`launch_dir`,
an absolute path that stays put when the agent's shell changes directory,
OpenTelemetry's `process.working_directory` of the harness). A sessionStart
also names the model it asked for (`request_model`, `null` when none). A
model is named as OpenTelemetry's GenAI conventions do: `request_model` is the
provider's own id of it (`gen_ai.request.model`), never `provider/model`, and
`provider_name` its provider (`gen_ai.provider.name`), `null` when the harness
does not tell it or names no model. A spawn's beforeTool names its agent's
model as Claude Code's `Agent` call does, `input.model`, and its provider as
`provider_name`; every other beforeTool's `provider_name` is `null`. A wire
that leaves `provider_name` out reads as `null`. A beforeTool names who made
the call (`origin`): `agent`, the agent itself, or `spawner`, the harness's
spawner tool starting a spawn for the lead; a wire that leaves it out or
`null` reads as `agent`.

A beforeTool or afterTool names its tool call (`call`, the harness's own id of
it, OpenTelemetry's `gen_ai.tool.call.id`), `null` when the harness gives none:
a spawn's afterTool shares its beforeTool's. A hand-back's beforeTool and an
agentStop carry the tokens the agent's own requests used, its subagents' aside
(`usage`), `null` when unknown and on every other beforeTool:

    usage: {input_tokens?, output_tokens?, cache_read_input_tokens?,
            cache_write_input_tokens?, context_peak_tokens?} | null

`input_tokens` counts the cached ones too. `context_peak_tokens` is the most
context one of those requests sent, its cached tokens too: how full the
agent's context got. A count the harness does not report is left out, never 0.
Beside it, `response_model` names the model that answered those requests,
the provider's own id of it (`gen_ai.response.model`), the last one when
they name several; `null` when unknown. A wire that leaves it out reads as
`null`.

`agentStart` is a subagent starting, its `agent` never null; `promptExpansion`
is a typed `/skill` expanding into the prompt, `skill` its name. `agentStop`
is an agent stopping, handed back or not, the lead too (`agent` null);
`running` is the ids of the session's background agents still running, which
at a subagent's own stop may still list it, and `waits` the harness's
watchdog waits in the agent's last turn, oldest first, [] when there were
none or the backend cannot tell:

    waits: [{start_time, end_time, attempts, http_response_status_code}]

A wait runs from its first failed attempt (`start_time`) to the reply that
ended it, or its last attempt when none did (`end_time`), both UTC as
`YYYY-MM-DDTHH:MM:SS.mmmZ`. `attempts` counts its failed attempts, at least
1, and `http_response_status_code` is the HTTP status the last one with a
status got. `agentError` is an agent whose
request failed for good, the lead too: no agentStop follows it. Its
`error_type` is one of the vocabulary's `errors`, which a backend maps its
harness's errors to (`unknown` for one it does not know), and `detail` the
harness's error text, "" when it gives none. `sessionEnded` is the session
ending, its `agent` null and its `reason` one of the vocabulary's
`endReasons`, its `context_peak_tokens` that of the session's main agent,
`null` when unknown. None of these has a tool, so none has `tool`, `input` or
`output`.

A sessionStart, afterTool, agentStart or promptExpansion hook only adds
context: the session or subagent has started and the tool has run, so there
is nothing left to deny or rewrite, and a typed skill is the person's own
request, which no hook refuses. Each kind of event has its own result type,
so a deny there cannot even be built. An agentStop, agentError or
sessionEnded hook runs for its effect alone: the agent has stopped, or the
session ended, so the backend hands no context on and what the hook prints is
dropped.

An agent's backend translates its own hook format to an `Event`, hands it to
`dispatch_verdict` or `dispatch_note` with the hooks declared for that event,
and translates the result back. So every backend runs the same hooks in the
same order with the same outcome, whatever its own hooks do with order or
parallelism.

The names an event, tool or source can take are `vocabulary.json`'s, which the
Nix declarations read too; a test holds the enums below to it.
"""

import json
import subprocess
from collections.abc import Callable, Mapping, Sequence
from dataclasses import dataclass, field, replace
from datetime import UTC, datetime
from enum import StrEnum
from functools import reduce
from pathlib import Path
from typing import NewType, cast

# What `json.loads` can return, spelled out because typeshed says Any.
type Json = None | bool | int | float | str | list[Json] | dict[str, Json]
type JsonObject = dict[str, Json]

SessionId = NewType("SessionId", str)
AgentId = NewType("AgentId", str)
Role = NewType("Role", str)
HookName = NewType("HookName", str)
CallId = NewType("CallId", str)
Harness = NewType("Harness", str)
SkillName = NewType("SkillName", str)
ModelId = NewType("ModelId", str)
ProviderName = NewType("ProviderName", str)


class EventName(StrEnum):
    SESSION_START = "sessionStart"
    BEFORE_TOOL = "beforeTool"
    AFTER_TOOL = "afterTool"
    AGENT_START = "agentStart"
    PROMPT_EXPANSION = "promptExpansion"
    AGENT_STOP = "agentStop"
    AGENT_ERROR = "agentError"
    SESSION_ENDED = "sessionEnded"


class Tool(StrEnum):
    SHELL = "shell"
    READ = "read"
    EDIT = "edit"
    WRITE = "write"
    DELEGATE = "delegate"
    HANDBACK = "handback"
    WEB = "web"
    SKILL = "skill"
    STOP_AGENT = "stopAgent"
    OTHER = "other"


class Source(StrEnum):
    """Why a session started: a new one, a resumed one, one just compacted, or
    one a /clear opened in place of the old."""

    STARTUP = "startup"
    RESUME = "resume"
    COMPACT = "compact"
    CLEAR = "clear"


class ErrorKind(StrEnum):
    """Why an agent's request failed, in no harness's words; OpenTelemetry's
    `error.type`."""

    RATE_LIMITED = "rate_limited"
    AUTH_FAILED = "auth_failed"
    ACCOUNT_BLOCKED = "account_blocked"
    INVALID_REQUEST = "invalid_request"
    SERVER_ERROR = "server_error"
    OUTPUT_LIMIT = "output_limit"
    UNKNOWN = "unknown"


class Origin(StrEnum):
    """Who made a tool's call: the agent itself, or the harness's spawner
    tool, which starts a run's spawns for its lead. Only a backend sets it,
    never from the call's input, so no agent can claim the spawner's."""

    AGENT = "agent"
    SPAWNER = "spawner"


class EndReason(StrEnum):
    """Why a session ended: the person cleared it, resumed another, logged out
    or exited, or else."""

    CLEARED = "cleared"
    RESUMED = "resumed"
    LOGGED_OUT = "logged_out"
    EXITED = "exited"
    OTHER = "other"


@dataclass(frozen=True, slots=True)
class Agent:
    """The subagent making the call; the lead is no agent. `id` is None when its
    agent gives none, so such subagents cannot be told apart. `role` is its
    type, None when its agent names none."""

    id: AgentId | None
    role: Role | None


@dataclass(frozen=True, slots=True)
class Root:
    """The lead: the session's own agent, which no agent spawned. `role` is the
    role it was started as (Claude Code's `--agent`, OpenCode's
    `run --agent`), None when it was started as none."""

    role: Role | None


@dataclass(frozen=True, slots=True)
class Spawned:
    """A subagent another agent spawned."""

    agent: Agent


# Who makes an event, the kernel's `Caller = Root | Spawned`. On the wire it
# is two keys: `agent` (null for Root) and `lead_role` (null for Spawned).
type Caller = Root | Spawned


@dataclass(frozen=True, slots=True)
class ContextSize:
    """Tokens of context: what the newest model call sent, and what the last
    earlier call that ran a tool sent, None when there is no such call."""

    tokens: int
    previous: int | None


@dataclass(frozen=True, slots=True)
class Usage:
    """The tokens an agent's own requests used; a count not reported is None,
    never 0. `input` includes the cached tokens; `context_peak` is the most
    context one request sent, its cached tokens too."""

    input: int | None = None
    output: int | None = None
    cache_read: int | None = None
    cache_write: int | None = None
    context_peak: int | None = None


@dataclass(frozen=True, slots=True)
class WatchdogWait:
    """The harness retried a failing request from `start` until a reply came
    at `end`: `attempts` failed, at least 1, the last with HTTP `status`, 100
    to 599. `end` is never before `start`. Build it with `watchdog_wait`."""

    start: datetime
    end: datetime
    attempts: int
    status: int


def watchdog_wait(
    start: datetime, end: datetime, attempts: int, status: int
) -> WatchdogWait | None:
    """A wait, unless it ends before it starts, has no attempt or no HTTP
    status (RFC 9110 s15): the kernel refuses any such one."""
    valid = end >= start and attempts >= 1 and 100 <= status <= 599  # noqa: PLR2004 - the RFC's bounds
    return WatchdogWait(start, end, attempts, status) if valid else None


@dataclass(frozen=True, slots=True)
class Model:
    """A model a request names: `name` is its provider's own id of it, never
    `provider/model`; `provider` is None when the harness does not tell it."""

    name: ModelId
    provider: ProviderName | None


@dataclass(frozen=True, slots=True)
class SessionStart:
    """A session starts. `transcript` and `launch_dir` are absolute; they and
    `model` are None when the harness gives none. Every other event names
    `harness`, `transcript` and `launch_dir` too, and every event of an agent
    its `caller`."""

    session: SessionId
    cwd: Path
    caller: Caller
    source: Source
    harness: Harness
    transcript: Path | None
    model: Model | None
    launch_dir: Path | None = field(default=None, kw_only=True)


@dataclass(frozen=True, slots=True)
class BeforeTool:
    """A tool is about to run. `call` is the harness's id of the call, None
    when it gives none; `usage` is a hand-back's, None for every other tool,
    and `response_model` the model that answered its requests, None when
    unknown and for every other tool. `provider` is a spawn's: that of the
    model its `input.model` names, None when the harness does not tell it,
    and for every other tool. A provider
    with no string `input.model` is no wire's: parsing refuses it."""

    session: SessionId
    cwd: Path
    caller: Caller
    tool: Tool
    input: JsonObject
    history: tuple[str, ...] = ()
    harness: Harness = field(kw_only=True)
    transcript: Path | None = field(default=None, kw_only=True)
    launch_dir: Path | None = field(default=None, kw_only=True)
    call: CallId | None = field(default=None, kw_only=True)
    usage: Usage | None = field(default=None, kw_only=True)
    response_model: ModelId | None = field(default=None, kw_only=True)
    provider: ProviderName | None = field(default=None, kw_only=True)
    origin: Origin = field(default=Origin.AGENT, kw_only=True)


@dataclass(frozen=True, slots=True)
class AfterTool:
    """A tool ran. `call` is the harness's id of the call, None when it gives
    none."""

    session: SessionId
    cwd: Path
    caller: Caller
    tool: Tool
    input: JsonObject
    output: Json
    context: ContextSize | None = None
    harness: Harness = field(kw_only=True)
    transcript: Path | None = field(default=None, kw_only=True)
    launch_dir: Path | None = field(default=None, kw_only=True)
    call: CallId | None = field(default=None, kw_only=True)


@dataclass(frozen=True, slots=True)
class AgentStart:
    """A subagent starts, before its first model call."""

    session: SessionId
    cwd: Path
    agent: Agent
    harness: Harness = field(kw_only=True)
    transcript: Path | None = field(default=None, kw_only=True)
    launch_dir: Path | None = field(default=None, kw_only=True)


@dataclass(frozen=True, slots=True)
class PromptExpansion:
    """A skill the person typed as `/<skill>` expands into the prompt. `args`
    are the words typed after it, verbatim; None when the harness gives none,
    or they are not the person's own (an MCP prompt's)."""

    session: SessionId
    cwd: Path
    caller: Caller
    skill: SkillName
    args: str | None
    harness: Harness = field(kw_only=True)
    transcript: Path | None = field(default=None, kw_only=True)
    launch_dir: Path | None = field(default=None, kw_only=True)


@dataclass(frozen=True, slots=True)
class AgentStop:
    """An agent stops, the lead when `caller` is Root. `running` is the
    session's background agents still running, maybe the stopping one;
    `usage` the tokens its own requests used and `response_model` the model
    that answered them, each None when unknown; `final_message` its closing
    text, None when it left none or the harness gives none; `waits` the
    watchdog's waits in its last turn, oldest first. It is no hand-back: a
    hand-back is a call of its own."""

    session: SessionId
    cwd: Path
    caller: Caller
    running: tuple[AgentId, ...]
    harness: Harness = field(kw_only=True)
    transcript: Path | None = field(default=None, kw_only=True)
    launch_dir: Path | None = field(default=None, kw_only=True)
    usage: Usage | None = field(default=None, kw_only=True)
    response_model: ModelId | None = field(default=None, kw_only=True)
    final_message: str | None = field(default=None, kw_only=True)
    waits: tuple[WatchdogWait, ...] = field(default=(), kw_only=True)


@dataclass(frozen=True, slots=True)
class AgentError:
    """An agent's request failed for good, the lead's when `caller` is Root: it
    stops with no hand-back, and no AgentStop follows. `detail` is the
    harness's error text, "" when it gives none."""

    session: SessionId
    cwd: Path
    caller: Caller
    kind: ErrorKind
    detail: str
    harness: Harness = field(kw_only=True)
    transcript: Path | None = field(default=None, kw_only=True)
    launch_dir: Path | None = field(default=None, kw_only=True)


@dataclass(frozen=True, slots=True)
class SessionEnded:
    """The session ended. It is no agent's: the wire's `agent` is null.
    `context_peak` is the most context one of its main agent's requests sent,
    None when unknown."""

    session: SessionId
    cwd: Path
    reason: EndReason
    harness: Harness = field(kw_only=True)
    transcript: Path | None = field(default=None, kw_only=True)
    launch_dir: Path | None = field(default=None, kw_only=True)
    context_peak: int | None = field(default=None, kw_only=True)


type Event = (
    SessionStart
    | BeforeTool
    | AfterTool
    | AgentStart
    | PromptExpansion
    | AgentStop
    | AgentError
    | SessionEnded
)

# The events a hook cannot deny: it adds context, or at an end nothing.
type Observed = (
    SessionStart
    | AfterTool
    | AgentStart
    | PromptExpansion
    | AgentStop
    | AgentError
    | SessionEnded
)


@dataclass(frozen=True, slots=True)
class Allow:
    """The call goes on, with its input rewritten when `updated_input` is set."""

    context: str | None = None
    updated_input: JsonObject | None = None


@dataclass(frozen=True, slots=True)
class Deny:
    """The call does not happen."""

    reason: str
    context: str | None = None


# A beforeTool hook's result.
type Verdict = Allow | Deny


@dataclass(frozen=True, slots=True)
class Note:
    """A hook's result at an event it only observes: context for the agent."""

    context: str | None = None


# What a hook prints, whatever its event.
type Result = Verdict | Note


@dataclass(frozen=True, slots=True)
class EveryTool:
    """A hook declared with no tools: it sees every tool's calls."""


@dataclass(frozen=True, slots=True)
class Hook:
    name: HookName
    tools: frozenset[Tool] | EveryTool
    command: tuple[str, ...]


# The declared hooks, each event's in the order they run.
type Manifest = Mapping[EventName, tuple[Hook, ...]]

RESULT_FIELDS = frozenset({"decision", "reason", "context", "updatedInput"})
NOTE_FIELDS = frozenset({"context"})


def dispatch_verdict(
    hooks: Sequence[Hook],
    event: BeforeTool,
    run: Callable[[Hook, BeforeTool], Verdict],
) -> Verdict:
    """Runs the hooks that match `event` in order and folds their verdicts.

    Each hook sees the input the hooks before it rewrote. A deny does not stop
    the chain: every hook runs, so the agent learns every reason at once
    rather than one per retry.
    """
    verdict: Verdict = Allow()
    seen = event
    for hook in hooks:
        if not matches(hook, event):
            continue
        result = run(hook, seen)
        verdict = combine_verdicts(verdict, result)
        seen = threaded(seen, result)
    return verdict


def dispatch_note(
    hooks: Sequence[Hook], event: Observed, run: Callable[[Hook, Observed], Note]
) -> Note:
    """Runs the hooks that match `event` in order and joins their notes."""
    notes = (run(hook, event) for hook in hooks if matches(hook, event))
    return reduce(combine_notes, notes, Note())


def combine_verdicts(first: Verdict, second: Verdict) -> Verdict:
    """The verdicts' monoid, `Allow()` its identity: deny wins, contexts and
    reasons join in order, and the later rewrite of the input wins."""
    context = joined(first.context, second.context)
    match first, second:
        case Allow(), Allow():
            updated = (
                second.updated_input
                if second.updated_input is not None
                else first.updated_input
            )
            return Allow(context, updated)
        case (Allow(), Deny(reason=reason)) | (Deny(reason=reason), Allow()):
            return Deny(reason, context)
        case Deny(reason=one), Deny(reason=other):
            return Deny(f"{one}\n{other}", context)


def combine_notes(first: Note, second: Note) -> Note:
    """The notes' monoid, `Note()` its identity: contexts join in order."""
    return Note(joined(first.context, second.context))


def joined(first: str | None, second: str | None) -> str | None:
    match first, second:
        case None, _:
            return second
        case _, None:
            return first
        case _:
            return f"{first}\n\n{second}"


def matches(hook: Hook, event: Event) -> bool:
    match event:
        case (
            SessionStart()
            | AgentStart()
            | PromptExpansion()
            | AgentStop()
            | AgentError()
            | SessionEnded()
        ):
            return True
        case BeforeTool(tool=tool) | AfterTool(tool=tool):
            match hook.tools:
                case EveryTool():
                    return True
                case frozenset() as tools:
                    return tool in tools


def threaded(event: BeforeTool, verdict: Verdict) -> BeforeTool:
    """The event the next hook sees: `event`'s input, as `verdict` rewrote it.
    The provider is that of `input.model`: a rewrite that drops the model
    drops it too."""
    match verdict:
        case Allow(updated_input={"model": str()} as updated):
            return replace(event, input=updated)
        case Allow(updated_input=dict() as updated):
            return replace(event, input=updated, provider=None)
        case Allow() | Deny():
            return event


def run_verdict_hook(hook: Hook, event: BeforeTool) -> Verdict:
    return run_hook(hook, event, parse_verdict, lambda context: Allow(context=context))


def run_note_hook(hook: Hook, event: Observed) -> Note:
    return run_hook(hook, event, parse_note, Note)


def run_hook[R](
    hook: Hook, event: Event, parse: Callable[[str], R], tell: Callable[[str], R]
) -> R:
    """Runs one hook. One that fails, or prints what the contract does not
    allow, never blocks the call: `tell` turns its error into context, so the
    agent learns of it."""
    try:
        done = subprocess.run(
            hook.command,
            input=emit_event(event),
            capture_output=True,
            text=True,
            check=False,
        )
    except OSError as error:
        return tell(told(hook, str(error)))
    if done.returncode != 0:
        lines = done.stderr.strip().splitlines()
        return tell(told(hook, f"exit {done.returncode}: {lines[-1] if lines else ''}"))
    try:
        return parse(done.stdout)
    except ValueError as error:
        return tell(told(hook, f"bad output: {error}"))


def told(hook: Hook, error: str) -> str:
    return f"hook {hook.name}: {error}"


def hooks_for(manifest: Manifest, event: Event) -> tuple[Hook, ...]:
    return manifest.get(event_name(event), ())


def event_name(event: Event) -> EventName:  # noqa: PLR0911 - one return per event
    match event:
        case SessionStart():
            return EventName.SESSION_START
        case BeforeTool():
            return EventName.BEFORE_TOOL
        case AfterTool():
            return EventName.AFTER_TOOL
        case AgentStart():
            return EventName.AGENT_START
        case PromptExpansion():
            return EventName.PROMPT_EXPANSION
        case AgentStop():
            return EventName.AGENT_STOP
        case AgentError():
            return EventName.AGENT_ERROR
        case SessionEnded():
            return EventName.SESSION_ENDED


def parse_manifest(text: str) -> Manifest:
    """The declarations Nix wrote: event -> [{name, tools, command}], in order."""
    match parse_json(text):
        case dict() as events:
            return {
                EventName(name): tuple(parse_hook(hook) for hook in as_list(hooks))
                for name, hooks in events.items()
            }
        case _:
            raise ValueError("the manifest is not a JSON object")


def parse_hook(hook: Json) -> Hook:
    match hook:
        case {"name": str(name), "tools": None, "command": [str(), *_] as command}:
            return Hook(HookName(name), EveryTool(), parse_command(command))
        case {"name": str(name), "tools": [*tools], "command": [str(), *_] as command}:
            return Hook(
                HookName(name),
                frozenset(Tool(as_str(tool)) for tool in tools),
                parse_command(command),
            )
        case _:
            raise ValueError(f"not a hook declaration: {hook!r}")


def parse_command(command: list[Json]) -> tuple[str, ...]:
    return tuple(as_str(arg) for arg in command)


def parse_event(text: str) -> Event:  # noqa: PLR0911 - one return per event
    """What a hook reads on stdin. An unknown event, tool or source is an error."""
    match parse_json(text):
        case {
            "event": "sessionStart",
            "session": str(session),
            "cwd": str(cwd),
            "agent": agent,
            "harness": str(harness),
            "transcript_path": transcript,
            "launch_dir": launch_dir,
            "lead_role": lead_role,
            "source": str(source),
            "request_model": model,
        } as wire:
            return SessionStart(
                SessionId(session),
                Path(cwd),
                parse_caller(agent, lead_role),
                Source(source),
                Harness(harness),
                parse_transcript(transcript),
                parse_model(model, wire.get("provider_name")),
                launch_dir=parse_launch_dir(launch_dir),
            )
        case {
            "event": "beforeTool",
            "session": str(session),
            "cwd": str(cwd),
            "agent": agent,
            "harness": str(harness),
            "transcript_path": transcript,
            "launch_dir": launch_dir,
            "lead_role": lead_role,
            "tool": str(tool),
            "call": None | str() as call,
            "input": dict() as tool_input,
            "history": list() as history,
            "usage": usage,
        } as wire:
            return BeforeTool(
                SessionId(session),
                Path(cwd),
                parse_caller(agent, lead_role),
                Tool(tool),
                tool_input,
                tuple(as_str(command) for command in history),
                harness=Harness(harness),
                transcript=parse_transcript(transcript),
                launch_dir=parse_launch_dir(launch_dir),
                call=None if call is None else CallId(call),
                usage=parse_usage(usage),
                response_model=parse_response_model(wire.get("response_model")),
                provider=parse_spawn_provider(
                    tool_input.get("model"), wire.get("provider_name")
                ),
                origin=parse_origin(wire.get("origin")),
            )
        case {
            "event": "afterTool",
            "session": str(session),
            "cwd": str(cwd),
            "agent": agent,
            "harness": str(harness),
            "transcript_path": transcript,
            "launch_dir": launch_dir,
            "lead_role": lead_role,
            "tool": str(tool),
            "call": None | str() as call,
            "input": dict() as tool_input,
            "output": output,
            "context": context,
        }:
            return AfterTool(
                SessionId(session),
                Path(cwd),
                parse_caller(agent, lead_role),
                Tool(tool),
                tool_input,
                output,
                parse_context_size(context),
                harness=Harness(harness),
                transcript=parse_transcript(transcript),
                launch_dir=parse_launch_dir(launch_dir),
                call=None if call is None else CallId(call),
            )
        case {
            "event": "agentStart",
            "session": str(session),
            "cwd": str(cwd),
            "agent": agent,
            "harness": str(harness),
            "transcript_path": transcript,
            "launch_dir": launch_dir,
            "lead_role": None,
        }:
            return AgentStart(
                SessionId(session),
                Path(cwd),
                parse_subagent(agent),
                harness=Harness(harness),
                transcript=parse_transcript(transcript),
                launch_dir=parse_launch_dir(launch_dir),
            )
        case {
            "event": "promptExpansion",
            "session": str(session),
            "cwd": str(cwd),
            "agent": agent,
            "harness": str(harness),
            "transcript_path": transcript,
            "launch_dir": launch_dir,
            "lead_role": lead_role,
            "skill": str(skill),
            "args": str() | None as args,
        }:
            return PromptExpansion(
                SessionId(session),
                Path(cwd),
                parse_caller(agent, lead_role),
                SkillName(skill),
                args,
                harness=Harness(harness),
                transcript=parse_transcript(transcript),
                launch_dir=parse_launch_dir(launch_dir),
            )
        case {
            "event": "agentStop",
            "session": str(session),
            "cwd": str(cwd),
            "agent": agent,
            "harness": str(harness),
            "transcript_path": transcript,
            "launch_dir": launch_dir,
            "lead_role": lead_role,
            "running": list() as running,
            "usage": usage,
            "final_message": None | str() as final_message,
            "waits": list() as waits,
        } as wire:
            return AgentStop(
                SessionId(session),
                Path(cwd),
                parse_caller(agent, lead_role),
                tuple(AgentId(as_str(agent_id)) for agent_id in running),
                harness=Harness(harness),
                transcript=parse_transcript(transcript),
                launch_dir=parse_launch_dir(launch_dir),
                usage=parse_usage(usage),
                response_model=parse_response_model(wire.get("response_model")),
                final_message=final_message,
                waits=tuple(parse_wait(wait) for wait in waits),
            )
        case {
            "event": "agentError",
            "session": str(session),
            "cwd": str(cwd),
            "agent": agent,
            "harness": str(harness),
            "transcript_path": transcript,
            "launch_dir": launch_dir,
            "lead_role": lead_role,
            "error_type": str(kind),
            "detail": str(detail),
        }:
            return AgentError(
                SessionId(session),
                Path(cwd),
                parse_caller(agent, lead_role),
                ErrorKind(kind),
                detail,
                harness=Harness(harness),
                transcript=parse_transcript(transcript),
                launch_dir=parse_launch_dir(launch_dir),
            )
        case {
            "event": "sessionEnded",
            "session": str(session),
            "cwd": str(cwd),
            "agent": None,
            "harness": str(harness),
            "transcript_path": transcript,
            "launch_dir": launch_dir,
            "lead_role": None,
            "reason": str(reason),
            "context_peak_tokens": peak,
        }:
            return SessionEnded(
                SessionId(session),
                Path(cwd),
                EndReason(reason),
                harness=Harness(harness),
                transcript=parse_transcript(transcript),
                launch_dir=parse_launch_dir(launch_dir),
                context_peak=parse_count(peak),
            )
        case _:
            raise ValueError(
                "not a sessionStart, beforeTool, afterTool, agentStart, promptExpansion, agentStop, agentError or sessionEnded event"
            )


def parse_caller(agent: Json, lead_role: Json) -> Caller:
    """The wire's two keys as one caller: the lead names no agent, a subagent
    no lead role."""
    match agent, lead_role:
        case None, None:
            return Root(None)
        case None, str(role):
            return Root(Role(role))
        case _, None:
            return Spawned(parse_subagent(agent))
        case _:
            raise ValueError(f"lead_role {lead_role!r} is no lead's role")


def parse_subagent(agent: Json) -> Agent:
    match agent:
        case {"id": None | str() as agent_id, "role": None | str() as role}:
            return Agent(
                None if agent_id is None else AgentId(agent_id),
                None if role is None else Role(role),
            )
        case _:
            raise ValueError(f"not an agent: {agent!r}")


def parse_transcript(transcript: Json) -> Path | None:
    """A session's transcript file: an absolute, normalised path, or None when
    there is none. The kernel refuses any other, so it is refused here."""
    return optional_abs_path(transcript, "transcript path")


def parse_launch_dir(launch_dir: Json) -> Path | None:
    """The directory the session was launched in, taken as `parse_transcript`
    takes a path."""
    return optional_abs_path(launch_dir, "launch dir")


def optional_abs_path(path: Json, what: str) -> Path | None:
    match path:
        case None:
            return None
        case str() if absolute_normalised(path):
            return Path(path)
        case _:
            raise ValueError(f"not an absolute normalised {what}: {path!r}")


def absolute_normalised(path: str) -> bool:
    """What the kernel's `absPath` takes: an absolute path equal to Haskell
    filepath's `normalise` of it. That collapses `//` and drops a `.` part,
    but keeps a `..` part and a trailing `/`."""
    match path.split("/"):
        case ["", *inner, last]:
            return all(part not in ("", ".") for part in inner) and last != "."
        case _:
            return False


USAGE_KEYS = (
    "input_tokens",
    "output_tokens",
    "cache_read_input_tokens",
    "cache_write_input_tokens",
    "context_peak_tokens",
)


def parse_model(model: Json, provider: Json) -> Model | None:
    """A provider names no model alone: one with no model is an error."""
    match model, parse_provider(provider):
        case None, None:
            return None
        case str(name), named:
            return Model(ModelId(name), named)
        case _:
            raise ValueError(f"not a model and its provider: {model!r}, {provider!r}")


def parse_origin(origin: Json) -> Origin:
    """Left out or null is the agent's own call."""
    match origin:
        case None:
            return Origin.AGENT
        case str():
            return Origin(origin)
        case _:
            raise ValueError(f"origin {origin!r} is not a string")


def parse_spawn_provider(model: Json, provider: Json) -> ProviderName | None:
    """A spawn's provider is that of its `input.model`: one with no model is
    an error. A tool's `input.model` with no provider stays the tool's own."""
    match model, parse_provider(provider):
        case _, None:
            return None
        case str(), named:
            return named
        case _:
            raise ValueError(f"provider_name {provider!r} names no input.model")


def parse_provider(provider: Json) -> ProviderName | None:
    match provider:
        case None:
            return None
        case str(name):
            return ProviderName(name)
        case _:
            raise ValueError(f"provider_name {provider!r} is not a string")


def parse_usage(usage: Json) -> Usage | None:
    """The tokens an agent used: each count a non-negative integer, or left out."""
    match usage:
        case None:
            return None
        case dict() if set(usage) <= set(USAGE_KEYS):
            return Usage(*(parse_count(usage.get(key)) for key in USAGE_KEYS))
        case _:
            raise ValueError(f"not a usage: {usage!r}")


def parse_response_model(model: Json) -> ModelId | None:
    """The model that answered: a non-empty string, or null when unknown."""
    match model:
        case None:
            return None
        case str() if model:
            return ModelId(model)
        case _:
            raise ValueError(f"not a response model: {model!r}")


def parse_wait(wait: Json) -> WatchdogWait:
    match wait:
        case {
            "start_time": str(start),
            "end_time": str(end),
            "attempts": int(attempts),
            "http_response_status_code": int(status),
        } if (
            not isinstance(attempts, bool)
            and not isinstance(status, bool)
            and (
                parsed := watchdog_wait(
                    parse_time(start), parse_time(end), attempts, status
                )
            )
            is not None
        ):
            return parsed
        case _:
            raise ValueError(f"not a watchdog wait: {wait!r}")


# The one form the kernel reads a time in: UTC to the millisecond.
TIME_FORMAT = "%Y-%m-%dT%H:%M:%S.%fZ"


def parse_time(time: str) -> datetime:
    parsed = datetime.strptime(time, TIME_FORMAT).replace(tzinfo=UTC)
    if emit_time(parsed) != time:
        raise ValueError(f"not a UTC time to the millisecond: {time!r}")
    return parsed


def emit_time(time: datetime) -> str:
    """`time` in UTC, cut to the millisecond."""
    utc = time.astimezone(UTC)
    return f"{utc:%Y-%m-%dT%H:%M:%S}.{utc.microsecond // 1000:03d}Z"


def parse_count(count: Json) -> int | None:
    match count:
        case None:
            return None
        case int() if not isinstance(count, bool) and count >= 0:
            return count
        case _:
            raise ValueError(f"not a token count: {count!r}")


def parse_context_size(context: Json) -> ContextSize | None:
    match context:
        case None:
            return None
        case {"tokens": int(tokens), "previous": None | int() as previous}:
            return ContextSize(tokens, previous)
        case _:
            raise ValueError(f"not a context size: {context!r}")


def emit_event(event: Event) -> str:  # noqa: PLR0911 - one return per event
    common: JsonObject = {
        "event": event_name(event).value,
        "session": event.session,
        "cwd": str(event.cwd),
        **emit_caller(caller(event)),
        "harness": event.harness,
        "transcript_path": None if event.transcript is None else str(event.transcript),
        "launch_dir": None if event.launch_dir is None else str(event.launch_dir),
    }
    match event:
        case AgentStart():
            return json.dumps(common)
        case AgentError(kind=kind, detail=detail):
            return json.dumps(common | {"error_type": kind.value, "detail": detail})
        case SessionEnded(reason=reason, context_peak=peak):
            return json.dumps(
                common | {"reason": reason.value, "context_peak_tokens": peak}
            )
        case PromptExpansion(skill=skill, args=args):
            return json.dumps(common | {"skill": skill, "args": args})
        case AgentStop(
            running=running,
            usage=usage,
            response_model=response_model,
            final_message=final_message,
            waits=waits,
        ):
            return json.dumps(
                common
                | {
                    "running": list(running),
                    "usage": emit_usage(usage),
                    "response_model": response_model,
                    "final_message": final_message,
                    "waits": [emit_wait(wait) for wait in waits],
                }
            )
        case SessionStart(source=source, model=model):
            return json.dumps(common | {"source": source.value} | emit_model(model))
        case BeforeTool(
            tool=tool,
            call=call,
            input=tool_input,
            history=history,
            usage=usage,
            response_model=response_model,
            provider=provider,
            origin=origin,
        ):
            return json.dumps(
                common
                | {
                    "tool": tool.value,
                    "call": call,
                    "input": tool_input,
                    "history": list(history),
                    "usage": emit_usage(usage),
                    "response_model": response_model,
                    "provider_name": provider,
                    "origin": origin.value,
                }
            )
        case AfterTool(
            tool=tool, call=call, input=tool_input, output=output, context=context
        ):
            return json.dumps(
                common
                | {
                    "tool": tool.value,
                    "call": call,
                    "input": tool_input,
                    "output": output,
                    "context": emit_context_size(context),
                }
            )


def caller(event: Event) -> Caller | None:
    """Who an event is of: a session's end is no agent's."""
    match event:
        case SessionEnded():
            return None
        case AgentStart(agent=agent):
            return Spawned(agent)
        case (
            SessionStart()
            | BeforeTool()
            | AfterTool()
            | PromptExpansion()
            | AgentStop()
            | AgentError()
        ):
            return event.caller


def emit_model(model: Model | None) -> JsonObject:
    match model:
        case None:
            return {"request_model": None, "provider_name": None}
        case Model(name=name, provider=provider):
            return {"request_model": name, "provider_name": provider}


def emit_caller(caller: Caller | None) -> JsonObject:
    """The wire's `agent` and `lead_role`; both null for no caller."""
    match caller:
        case None:
            return {"agent": None, "lead_role": None}
        case Root(role=role):
            return {"agent": None, "lead_role": role}
        case Spawned(agent=Agent(id=agent_id, role=role)):
            return {"agent": {"id": agent_id, "role": role}, "lead_role": None}


def emit_usage(usage: Usage | None) -> Json:
    match usage:
        case None:
            return None
        case Usage():
            counts = (
                usage.input,
                usage.output,
                usage.cache_read,
                usage.cache_write,
                usage.context_peak,
            )
            return {
                key: count
                for key, count in zip(USAGE_KEYS, counts, strict=True)
                if count is not None
            }


def emit_wait(wait: WatchdogWait) -> Json:
    return {
        "start_time": emit_time(wait.start),
        "end_time": emit_time(wait.end),
        "attempts": wait.attempts,
        "http_response_status_code": wait.status,
    }


def emit_context_size(context: ContextSize | None) -> Json:
    match context:
        case None:
            return None
        case ContextSize(tokens=tokens, previous=previous):
            return {"tokens": tokens, "previous": previous}


def parse_verdict(text: str) -> Verdict:
    """What a beforeTool hook printed. Empty allows."""
    if not text.strip():
        return Allow()
    fields = result_fields(text)
    context = optional_str(fields, "context")
    match fields.get("decision", "allow"):
        case "deny":
            return parse_deny(fields, context)
        case "allow":
            return parse_allow(fields, context)
        case decision:
            raise ValueError(f"unknown decision {decision!r}")


def parse_note(text: str) -> Note:
    """What a hook printed at an event it only observes. A field only a
    verdict has, such as a deny after the tool ran, is an error rather than
    dropped."""
    if not text.strip():
        return Note()
    fields = result_fields(text)
    match sorted(fields.keys() - NOTE_FIELDS):
        case []:
            return Note(optional_str(fields, "context"))
        case verdict_fields:
            raise ValueError(f"only beforeTool may set {verdict_fields}")


def parse_deny(fields: JsonObject, context: str | None) -> Deny:
    match fields.get("updatedInput"):
        case None:
            return Deny(parse_reason(fields), context)
        case _:
            raise ValueError("a deny rewrites no input")


def parse_allow(fields: JsonObject, context: str | None) -> Allow:
    if "reason" in fields:
        raise ValueError("only a deny has a reason")
    match fields.get("updatedInput"):
        case None:
            return Allow(context)
        case dict() as updated:
            return Allow(context, updated)
        case _:
            raise ValueError("updatedInput is not an object")


def result_fields(text: str) -> JsonObject:
    match parse_json(text):
        case dict() as fields if fields.keys() <= RESULT_FIELDS:
            return fields
        case dict() as fields:
            raise ValueError(
                f"unknown field(s) {sorted(fields.keys() - RESULT_FIELDS)}"
            )
        case _:
            raise ValueError("the result is not a JSON object")


def parse_reason(fields: JsonObject) -> str:
    match fields.get("reason"):
        case str(reason) if reason.strip():
            return reason
        case _:
            raise ValueError("a deny needs a reason")


def emit_result(result: Result) -> str:
    match result:
        case Allow(context=context, updated_input=updated):
            fields: JsonObject = {"decision": "allow"}
            if updated is not None:
                fields["updatedInput"] = updated
        case Deny(reason=reason, context=context):
            fields = {"decision": "deny", "reason": reason}
        case Note(context=context):
            fields = {}
    if context is not None:
        fields["context"] = context
    return json.dumps(fields)


def optional_str(fields: JsonObject, key: str) -> str | None:
    match fields.get(key):
        case None | "":
            return None
        case str(value):
            return value
        case _:
            raise ValueError(f"{key} is not a string")


def as_list(value: Json) -> list[Json]:
    match value:
        case list():
            return value
        case _:
            raise ValueError(f"not a list: {value!r}")


def as_str(value: Json) -> str:
    match value:
        case str():
            return value
        case _:
            raise ValueError(f"not a string: {value!r}")


def parse_json(text: str) -> Json:
    return cast("Json", json.loads(text))
