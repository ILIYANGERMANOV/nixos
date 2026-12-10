"""agent-hook-opencode: OpenCode's side of the neutral hook contract.

    agent-hook-opencode <tools.json> <manifest.json>

The harness plugin (plugin/kategory.js) runs it at each OpenCode hook with one
envelope on stdin. It turns the envelope into neutral events, runs their hooks
through the frontend's dispatcher (agent_hook.py), and prints what the plugin
does with the result. `tools.json` is codegen/tools.nix, OpenCode's tools by
their vendor-free name; the manifest is the hooks, each event's in order.

The envelope, one JSON object. Ids are OpenCode's session ids:

    hook       before | after | message | command | idle
    sessionID  the session that called
    rootID     its root session, the lead's: sessionID itself for the lead
    agent      the calling session's agent name, null when not yet known; the
               lead's is the one its first message ran as, the lead's
               `lead_role` on every event of the lead
    directory  OpenCode's instance directory
    before:    tool, args, callID      tool.execute.before's
               origin                  "spawner" on an envelope the plugin's
                                       spawner tool sends for a child it starts,
                                       left out on the agent's own call
               history                 the session's earlier bash commands, oldest first
               model                   the {providerID, modelID} of the session's
                                       newest model call, null when none yet
               agentModels             {agent name: provider/model}, each agent's
                                       configured model, as the config hook saw them
    after:     tool, args, callID      tool.execute.after's
               output                  its {title, output, metadata}
               tokens                  the `tokens` of the session's last model
                                       calls, oldest first, as OpenCode reports them
               running                 the background children still running
               spent                   {sessionID: tokens}, each child session's
                                       own model calls' `tokens` summed, its
                                       children's aside
    message:   first                   whether it is the session's first
                                       chat.message this OpenCode process saw
               created                 whether this process saw session.created
               parts                   chat.message's parts
               model                   the {providerID, modelID} the message asks
                                       for, its `message.model`; null when none
               agents                  {sessionID: agent name}, every session seen
               running
               spent
    command:   command                 command.execute.before's
    idle:      running                 session.idle: the session went idle

It prints, for the plugin:

    before:    {deny: str}             the tool fails with that message
             | {args?, context?}       args: the rewritten args, to set in place;
                                       context: for the tool's output
    others:    {context?}

OpenCode has no hand-back tool: a subagent's last reply is its hand-back. A
task's `<task state="completed">` result, which the parent sees as the tool's
output or, from a background task, as a synthetic part of a chat.message,
becomes the child's `handback` call and its `agentStop`, as Claude Code sends
them, with the tokens the child spent; the hand-back names no call, as no
tool call made it. Its `agentStop` names no `final_message`: the last reply
is the hand-back already. The session is the root's, so a child's bindings sit beside its lead's;
the child is the agent, named by its own session id.

A lead's sessionStart names the model its first message asks for. A spawn's
beforeTool names the model its child runs on as `input.model`, as Claude
Code's `Agent` call does, with its provider: the agent's configured model,
else the spawner's own, as the task tool picks it. That model is the
adapter's, never the agent's argument: a rewrite hands it back to no one.

Input it cannot read exits 1 with the error on stderr: the plugin lets the call
go on. A hook's own failure is the dispatcher's, and becomes context.
"""

import json
import re
import sys
from collections.abc import Iterator, Mapping
from dataclasses import dataclass, replace
from functools import reduce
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
    Event,
    Harness,
    Json,
    JsonObject,
    Manifest,
    Model,
    ModelId,
    Note,
    PromptExpansion,
    ProviderName,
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
    as_list,
    as_str,
    combine_notes,
    dispatch_note,
    dispatch_verdict,
    hooks_for,
    parse_json,
    parse_manifest,
    parse_origin,
    run_note_hook,
    run_verdict_hook,
)

# OpenCode's tool id -> its vendor-free name.
type ToolNames = Mapping[str, Tool]

# What an envelope asks: a tool call to judge, or events the hooks only
# observe. A synthesized hand-back is among the latter: its child has stopped,
# so its verdict comes too late to deny anything.
type Asked = BeforeTool | tuple[Event, ...]

# OpenCode's argument names -> the neutral input's, which are Claude Code's:
# the kernel and the guards read `file_path`, `skill`, `run_in_background`.
# Keyed by vendor-free tool, as OpenCode has one tool per renamed name.
NEUTRAL_KEYS: Mapping[Tool, Mapping[str, str]] = {
    Tool.READ: {"filePath": "file_path"},
    Tool.EDIT: {
        "filePath": "file_path",
        "oldString": "old_string",
        "newString": "new_string",
        "replaceAll": "replace_all",
    },
    Tool.WRITE: {"filePath": "file_path"},
    Tool.SKILL: {"name": "skill"},
    Tool.DELEGATE: {"background": "run_in_background"},
}

# The keys the adapter adds to a tool's neutral input, which OpenCode's tool
# takes no argument for: a hook's rewrite hands them back to no one.
ADDED_KEYS: Mapping[Tool, frozenset[str]] = {Tool.DELEGATE: frozenset({"model"})}

HARNESS = Harness("opencode")

# A header of apply_patch's patch (OpenCode 1.19.5, patch/index.ts parsePatch):
# the file it adds, updates, deletes or moves one to. Every other line of a
# hunk starts with a space, +, - or @@, so none is a header.
PATCH_FILE = re.compile(
    r"^\*\*\* (?:Add File|Update File|Delete File|Move to):(.*)$", re.MULTILINE
)

# The task tool's output (OpenCode 1.19.5, tool/task.ts renderOutput). The
# result text may hold anything, a closing tag too: it runs to the block's end.
TASK = re.compile(
    r"""
    <task\ id="([^"]+)"\ state="(running|completed|error)">\n
    (?:<summary>.*?</summary>\n)?
    <(?:task_result|task_error)>\n(.*)\n</(?:task_result|task_error)>\n
    </task>
    """,
    re.DOTALL | re.VERBOSE,
)


def main() -> None:
    try:
        tools_path, manifest_path = sys.argv[1:]
        tools = parse_tools(Path(tools_path).read_text())
        manifest = parse_manifest(Path(manifest_path).read_text())
        asked = parse_opencode(parse_json(sys.stdin.read()), tools)
    except ValueError as error:
        sys.exit(f"agent-hook-opencode: {error}")
    print(json.dumps(answer(manifest, asked)))


def answer(manifest: Manifest, asked: Asked) -> JsonObject:
    match asked:
        case BeforeTool() as event:
            verdict = dispatch_verdict(
                hooks_for(manifest, event), event, run_verdict_hook
            )
            return verdict_to_opencode(verdict, event.tool)
        case tuple() as events:
            return note_to_opencode(
                reduce(
                    combine_notes,
                    (observe(manifest, event) for event in events),
                    Note(),
                )
            )


def observe(manifest: Manifest, event: Event) -> Note:
    """What the parent is told of an event it only observes. Nothing of a
    stop, as Claude's adapter, nor of a synthesized hand-back, whose context
    is for a child that has already stopped."""
    hooks = hooks_for(manifest, event)
    match event:
        case BeforeTool():
            _ = dispatch_verdict(hooks, event, run_verdict_hook)
            return Note()
        # OpenCode sends no agentError or sessionEnded (docs/KATEGORY.md).
        case AgentStop() | AgentError() | SessionEnded():
            _ = dispatch_note(hooks, event, run_note_hook)
            return Note()
        case SessionStart() | AfterTool() | AgentStart() | PromptExpansion():
            return dispatch_note(hooks, event, run_note_hook)


def parse_tools(text: str) -> ToolNames:
    """Inverts the table: each OpenCode tool belongs to one vendor-free name. A
    name OpenCode has no tool for is null."""
    match parse_json(text):
        case dict() as table:
            return {
                as_str(tool): Tool(name)
                for name, entry in table.items()
                for tool in table_tools(entry)
            }
        case _:
            raise ValueError("the tool table is not a JSON object")


def table_tools(entry: Json) -> list[Json]:
    match entry:
        case None:
            return []
        case {"tools": tools}:
            return as_list(tools)
        case _:
            raise ValueError(f"not a tool table entry: {entry!r}")


def parse_opencode(payload: Json, tools: ToolNames) -> Asked:
    match payload:
        case {"directory": str(directory)}:
            session, caller = parse_caller(payload)
            cwd = Path(directory)
        case _:
            raise ValueError("the envelope is no object with a directory")
    match payload:
        case {
            "hook": "before",
            "tool": str(name),
            "args": dict() as args,
            "callID": str(call),
            "history": list() as history,
            "model": model,
            "agentModels": dict() as agent_models,
        }:
            tool = vendor_free(tools, name)
            spawner = model_ref(model)
            called = BeforeTool(
                session,
                tool_cwd(cwd, tool, args),
                caller,
                tool,
                neutral_input(tool, args),
                tuple(as_str(command) for command in history)
                if tool == Tool.SHELL
                else (),
                harness=HARNESS,
                call=CallId(call),
                origin=parse_origin(payload.get("origin")),
            )
            return with_model(
                called,
                spawned_model(tool, args.get("subagent_type"), agent_models, spawner),
            )
        case {
            "hook": "after",
            "tool": str(name),
            "args": dict() as args,
            "callID": str(call),
            "output": dict() as output,
            "tokens": list() as tokens,
            "running": list() as running,
            "spent": dict() as spent,
        }:
            tool = vendor_free(tools, name)
            ran = AfterTool(
                session,
                tool_cwd(cwd, tool, args),
                caller,
                tool,
                neutral_input(tool, args),
                output,
                context_size(tokens),
                harness=HARNESS,
                call=CallId(call),
            )
            return tool_ran(ran, output.get("output"), running_ids(running), spent)
        case {
            "hook": "message",
            "first": bool(first),
            "created": bool(created),
            "parts": list() as parts,
            "model": model,
            "agents": dict() as agents,
            "running": list() as running,
            "spent": dict() as spent,
        }:
            still = running_ids(running)
            asked = model_ref(model)
            return started(
                session, cwd, caller, asked, first=first, created=created
            ) + tuple(
                event
                for result in background_results(parts)
                for event in task_ended(
                    session,
                    cwd,
                    result,
                    optional_role(agents.get(result.child)),
                    still,
                    spent,
                )
            )
        case {"hook": "command", "command": str(command)}:
            # The plugin passes only the command's name: its arguments are
            # unknown here, so no goal is captured from them.
            return (
                PromptExpansion(
                    session,
                    cwd,
                    caller,
                    SkillName(command),
                    None,
                    harness=HARNESS,
                ),
            )
        case {"hook": "idle", "running": list() as running}:
            return idled(session, cwd, caller, running_ids(running))
        case _:
            raise ValueError(
                "not a before, after, message, command or idle envelope with its fields"
            )


def tool_ran(
    ran: AfterTool, output: Json, running: tuple[AgentId, ...], spent: JsonObject
) -> tuple[Event, ...]:
    """The output as the kernel reads it: a shell's `stdout`, a spawn's
    `agentId`, after the events of the spawned child's end. Any other tool's
    is OpenCode's own."""
    match ran.tool:
        case Tool.SHELL:
            return (replace(ran, output={"stdout": as_str(output)}),)
        case Tool.DELEGATE:
            result = parse_task(as_str(output))
            ended = task_ended(
                ran.session,
                ran.cwd,
                result,
                optional_role(ran.input.get("subagent_type")),
                running,
                spent,
            )
            return (*ended, replace(ran, output={"agentId": result.child}))
        case _:
            return (ran,)


def parse_caller(payload: JsonObject) -> tuple[SessionId, Caller]:
    """The neutral session is the root's. The lead is the root, of the agent
    it runs as from its first message on (`opencode run --agent`, else the
    default one); a child is the agent its own session id names, of the role
    its agent name gives."""
    match payload:
        case {"sessionID": str(own), "rootID": str(root), "agent": str(role)} if (
            own == root
        ):
            return SessionId(root), Root(Role(role))
        case {"sessionID": str(own), "rootID": str(root)} if own == root:
            return SessionId(root), Root(None)
        case {"sessionID": str(own), "rootID": str(root), "agent": str(role)}:
            return SessionId(root), Spawned(Agent(AgentId(own), Role(role)))
        case {"sessionID": str(own), "rootID": str(root), "agent": None}:
            return SessionId(root), Spawned(Agent(AgentId(own), None))
        case _:
            raise ValueError("the envelope names no sessionID, rootID and agent")


def vendor_free(tools: ToolNames, name: str) -> Tool:
    return tools.get(name, Tool.OTHER)


def tool_cwd(cwd: Path, tool: Tool, args: JsonObject) -> Path:
    """Where the call runs: a bash call's `workdir`, relative to the instance
    directory, else that directory. The kernel tells a run by it."""
    match tool, args.get("workdir"):
        case Tool.SHELL, str(workdir):
            return cwd / workdir
        case _:
            return cwd


def neutral_input(tool: Tool, args: JsonObject) -> JsonObject:
    named = renamed(args, NEUTRAL_KEYS.get(tool, {}))
    match tool, args.get("patchText"):
        case Tool.EDIT, str(patch):
            return named | patched_file(patch)
        # OpenCode 1.19.6's task tool runs in the foreground when `background`
        # is missing. Saying so keeps the vendor-free wait-guard, which denies a
        # subagent's spawn without an explicit false, from denying it. A key
        # the call sent keeps its place, so the event reads as Claude's does.
        case Tool.DELEGATE, _:
            return named | {"run_in_background": named.get("run_in_background", False)}
        case _:
            return named


def patched_file(patch: str) -> JsonObject:
    """apply_patch, OpenCode's edit on gpt- models, as the `file_path` the
    kernel gates an edit by: the one file its patch changes. A patch naming
    several has none, which the kernel takes for a file outside the
    architect's notes dir. A hook's rewrite of it reaches OpenCode as a
    `filePath` apply_patch ignores."""
    files = {str(found[1]).strip() for found in PATCH_FILE.finditer(patch)} - {""}
    match sorted(files):
        case [file]:
            return {"file_path": file}
        case _:
            return {}


def renamed(fields: JsonObject, names: Mapping[str, str]) -> JsonObject:
    return {names.get(key, key): value for key, value in fields.items()}


def running_ids(running: list[Json]) -> tuple[AgentId, ...]:
    return tuple(AgentId(as_str(child)) for child in running)


def optional_role(agent: Json) -> Role | None:
    """An agent name, if OpenCode has told it."""
    match agent:
        case str(role):
            return Role(role)
        case _:
            return None


def spawned_model(
    tool: Tool, subagent_type: Json, agent_models: JsonObject, spawner: Model | None
) -> Model | None:
    """The model a spawn's child runs on, as OpenCode 1.19.6's task tool
    picks it (tool/task.ts): its agent's configured model, else the spawner's.
    None for any other tool."""
    match tool, subagent_type:
        case Tool.DELEGATE, str(role):
            configured = model_ref(agent_models.get(role))
            return spawner if configured is None else configured
        case _:
            return None


def with_model(called: BeforeTool, model: Model | None) -> BeforeTool:
    match model:
        case None:
            return called
        case Model(name=name, provider=provider):
            return replace(
                called, input=called.input | {"model": name}, provider=provider
            )


def model_ref(ref: Json) -> Model | None:
    """A model as OpenCode names it: a message's {providerID, modelID}, or
    config's `provider/model`. That splits at its first `/`, as OpenCode
    1.19.6's parseModel does (provider/provider.ts), so a model id may hold
    one: openrouter's `openrouter/anthropic/claude-x`. A later OpenCode that
    also cuts a `#variant` off must be followed here."""
    match ref:
        case None:
            return None
        case {"providerID": str(provider), "modelID": str(name)}:
            return Model(ModelId(name), ProviderName(provider))
        case str():
            match ref.partition("/"):
                case str(provider), "/", str(name) if provider and name:
                    return Model(ModelId(name), ProviderName(provider))
                case _:
                    raise ValueError(f"model {ref!r} is not provider/model")
        case _:
            raise ValueError(f"not a model: {ref!r}")


def started(  # noqa: PLR0913 - each a fact of the message that starts it
    session: SessionId,
    cwd: Path,
    caller: Caller,
    model: Model | None,
    *,
    first: bool,
    created: bool,
) -> tuple[Event, ...]:
    """A session's first message starts it: the lead's session, or a child. A
    lead this process did not see created was resumed. OpenCode has no hook
    after a compaction, so no start is a compact one. Its hooks name no
    transcript."""
    match first, caller:
        case False, _:
            return ()
        case True, Root():
            source = Source.STARTUP if created else Source.RESUME
            return (SessionStart(session, cwd, caller, source, HARNESS, None, model),)
        case True, Spawned(agent=agent):
            return (AgentStart(session, cwd, agent, harness=HARNESS),)


def idled(
    session: SessionId,
    cwd: Path,
    caller: Caller,
    running: tuple[AgentId, ...],
) -> tuple[Event, ...]:
    """Only the lead going idle is a stop: a child stops when its result
    reaches its parent (task_ended)."""
    match caller:
        case Root():
            return (AgentStop(session, cwd, caller, running, harness=HARNESS),)
        case Spawned():
            return ()


def context_size(tokens: list[Json]) -> ContextSize | None:
    """The context the newest model call sent, and the one before it. A call
    still streaming, or one that failed, has counted none yet: it is skipped."""
    counted = [count for count in map(context_tokens, tokens) if count > 0]
    *_, previous, newest = [None, None, *counted]
    match newest:
        case None:
            return None
        case int():
            return ContextSize(newest, previous)


def context_tokens(tokens: Json) -> int:
    """The tokens of context a model call sent, as Claude Code's adapter counts
    them: input and cache, not output. OpenCode's `input` leaves the cache out
    (session.ts getUsage), so this adds it back."""
    match tokens:
        case {"input": int(sent), "cache": {"read": int(read), "write": int(write)}}:
            return sent + read + write
        case _:
            raise ValueError(f"not a model call's tokens: {tokens!r}")


def spent_usage(spent: JsonObject, child: AgentId) -> Usage | None:
    """The tokens a child spent, None when the plugin saw none of its calls.
    OpenCode's `output` leaves the reasoning out, so `output` adds it back."""
    match spent.get(child):
        case None:
            return None
        case {
            "output": int(output),
            "reasoning": int(reasoning),
            "cache": {"read": int(read), "write": int(write)},
        } as tokens:
            return Usage(context_tokens(tokens), output + reasoning, read, write)
        case tokens:
            raise ValueError(f"not a child's spent tokens: {tokens!r}")


# ---- A task's result ---------------------------------------------------------------


@dataclass(frozen=True, slots=True)
class Running:
    """A background task started, or resumed."""

    child: AgentId


@dataclass(frozen=True, slots=True)
class Completed:
    child: AgentId
    text: str


@dataclass(frozen=True, slots=True)
class Failed:
    child: AgentId


type TaskResult = Running | Completed | Failed


def parse_task(output: str) -> TaskResult:
    match task_result(output):
        case None:
            raise ValueError("a task's output is no <task> block")
        case result:
            return result


def background_results(parts: list[Json]) -> Iterator[TaskResult]:
    """The task results among a message's parts: OpenCode prompts a parent
    with a synthetic text part when its background task ends."""
    for part in parts:
        match part:
            case {"type": "text", "synthetic": True, "text": str(text)}:
                match task_result(text):
                    case None:
                        pass
                    case result:
                        yield result
            case _:
                pass


def task_result(text: str) -> TaskResult | None:
    match TASK.fullmatch(text):
        case None:
            return None
        case found:
            child, state, result = found.groups()
            match state:
                case "running":
                    return Running(AgentId(child))
                case "completed":
                    return Completed(AgentId(child), result)
                case _:
                    return Failed(AgentId(child))


def task_ended(  # noqa: PLR0913 - each a fact of the envelope its events carry
    session: SessionId,
    cwd: Path,
    result: TaskResult,
    role: Role | None,
    running: tuple[AgentId, ...],
    spent: JsonObject,
) -> tuple[Event, ...]:
    """A finished child's hand-back, its last reply, and its stop, each with
    the tokens it spent. The child is running no more, whatever the plugin
    last saw."""
    still = tuple(child for child in running if child != result.child)
    match result:
        case Running():
            return ()
        case Completed(child=child, text=text):
            caller = Spawned(Agent(child, role))
            usage = spent_usage(spent, child)
            return (
                BeforeTool(
                    session,
                    cwd,
                    caller,
                    Tool.HANDBACK,
                    {"message": text},
                    harness=HARNESS,
                    usage=usage,
                ),
                AgentStop(session, cwd, caller, still, harness=HARNESS, usage=usage),
            )
        case Failed(child=child):
            return (
                AgentStop(
                    session,
                    cwd,
                    Spawned(Agent(child, role)),
                    still,
                    harness=HARNESS,
                    usage=spent_usage(spent, child),
                ),
            )


# ---- The plugin's output ------------------------------------------------------------


def verdict_to_opencode(verdict: Verdict, tool: Tool) -> JsonObject:
    """A deny's message is all the model sees of the call, so it carries the
    context too. A rewrite comes back in OpenCode's argument names."""
    match verdict:
        case Deny(reason=reason, context=context):
            return {"deny": reason if context is None else f"{reason}\n\n{context}"}
        case Allow(context=context, updated_input=updated):
            rewrite: JsonObject = (
                {} if updated is None else {"args": opencode_args(updated, tool)}
            )
            return rewrite | note_to_opencode(Note(context))


def opencode_args(updated: JsonObject, tool: Tool) -> JsonObject:
    back = {neutral: key for key, neutral in NEUTRAL_KEYS.get(tool, {}).items()}
    added = ADDED_KEYS.get(tool, frozenset())
    return renamed({k: v for k, v in updated.items() if k not in added}, back)


def note_to_opencode(note: Note) -> JsonObject:
    match note.context:
        case None:
            return {}
        case context:
            return {"context": context}


if __name__ == "__main__":
    main()
