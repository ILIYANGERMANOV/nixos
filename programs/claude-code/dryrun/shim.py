"""The sandbox's `spawn` and `state` shims, run as `shim.py spawn|state ...`.

No Claude Code hook runs in a dry run: the shims fire the kernel's hooks
themselves. `spawn <role> <prompt-file>` stands in for the Agent tool: the
spawn, bind and begin hooks, a nested Claude run as the worker, then the
handback hook. `state` binds its caller after a `state init`, as the bind hook
does on a real Bash call.

Each run's environment carries what the shims need (`shim_env`), and every
Claude call of a flow lands in the sandbox's run index, which the flow's
driver and the spawn shim's budget check both read."""

import json
import os
import subprocess
import sys
import uuid
from collections.abc import Mapping, Sequence
from dataclasses import asdict, dataclass, replace
from enum import StrEnum
from pathlib import Path
from typing import assert_never, cast

from claude import (
    Limits,
    Output,
    Result,
    RunFailed,
    SessionId,
    argv,
    call,
    final_text,
    last_result,
    result_of,
    total_cost,
)
from first import Source, Subagent
from first import system_file as source_file
from sandbox import Bundle, Sandbox, bundle, env

# The lines of prose the harness adds. Real runs spawn with the Agent tool.
SPAWN_NOTE = (
    "In this sandbox the Agent tool is replaced by `spawn <role> <prompt-file>`:"
    " write the prompt you would give the Agent tool to a file, then run that"
    " command with Bash. It runs the subagent and prints its hand-back."
)
# Real runs put their notes dirs under /tmp, which the skills name literally:
# this note keeps a run's own files in its sandbox.
TMP_NOTE = (
    "In this sandbox /tmp is {tmp}: put every dir a skill or brief names under"
    " /tmp there instead, with the same name, such as"
    " {tmp}/engineer-<owner>-<repo>-<slug>/."
)
WORKER_LIMITS = Limits(max_turns=200, max_budget_usd=2.0)
# A lead's call waits on its workers, which run inside its Bash calls: the
# Bash timeout is raised to match.
TIMEOUT = 3600


@dataclass(frozen=True)
class Lead:
    """The top lead's own run, which the hooks name with no agent."""


@dataclass(frozen=True)
class Worker:
    """A subagent as the hooks name it: its agent id and role."""

    id: str
    role: str


# Whose run a shim is called from.
Agent = Lead | Worker


@dataclass(frozen=True)
class Shim:
    """What the sandbox's shims need, carried in each run's environment.

    `session` is the top lead's, which every hook names, as a subagent's hooks
    name its lead's session; `caller` is the calling run's own Claude session,
    and `agent` the calling run: the lead or a subagent."""

    claude: str
    tools: Bundle
    sandbox: Sandbox
    # The system PATH the sandbox's own bin goes in front of.
    path: str
    config_dir: Path
    session: SessionId
    caller: SessionId
    agent: Agent
    cap: float


@dataclass(frozen=True)
class Run:
    """A Claude call that ran: its session and its stream's path."""

    session: SessionId
    stream: str


@dataclass(frozen=True)
class LeadCall:
    """One of the lead's turns, which the flow's driver runs."""

    who: str
    prompt: str
    run: Run


@dataclass(frozen=True)
class WorkerSpawn:
    """A spawn by the `parent` session, and how it went."""

    who: str
    parent: SessionId
    prompt: str
    outcome: "SpawnOutcome"


# The run index's entries, in the order they ended.
Entry = LeadCall | WorkerSpawn


@dataclass(frozen=True)
class Ran:
    """A worker that ran, and what the kernel made of its hand-back."""

    run: Run
    handback: "HandbackOutcome"


@dataclass(frozen=True)
class SpawnRefused:
    reason: str


@dataclass(frozen=True)
class BudgetSpent:
    """A spawn refused because the flow's budget was spent."""


SpawnOutcome = Ran | SpawnRefused | BudgetSpent


@dataclass(frozen=True)
class Took:
    """A hand-back the kernel took."""


@dataclass(frozen=True)
class HandbackRefused:
    reason: str


HandbackOutcome = Took | HandbackRefused


# A hook's reply, as `state-hook` prints it.
@dataclass(frozen=True)
class Allow:
    context: str


@dataclass(frozen=True)
class Deny:
    reason: str


HookReply = Allow | Deny


def main(argv_: Sequence[str], environ: Mapping[str, str]) -> int:
    """The shims: `spawn <role> <prompt-file>` and `state <args>`."""
    match argv_:
        case ["spawn", role, prompt_file]:
            return spawn(role, Path(prompt_file), shim_of(environ))
        case ["state", *args]:
            return state(args, shim_of(environ))
        case ["spawn", *_]:
            print("usage: spawn <role> <prompt-file>", file=sys.stderr)
            return 2
        case _:
            print("usage: shim.py spawn|state ...", file=sys.stderr)
            return 2


def spawn(role: str, prompt_file: Path, shim: Shim) -> int:
    """The Agent tool, simulated: the spawn, bind and begin hooks, the worker
    as a nested Claude run in the caller's cwd, then the handback hook.
    Prints what the lead would see: the hooks' context and the hand-back."""
    prompt = prompt_file.read_text()
    if spent(shim.sandbox) >= shim.cap:
        append(shim.sandbox, WorkerSpawn(role, shim.caller, prompt, BudgetSpent()))
        print(f"spawn: the dry run's flow budget of ${shim.cap:.2f} is spent")
        return 1
    worker = Worker(f"a{uuid.uuid4().hex[:12]}", role)
    delegate = {"subagent_type": role, "prompt": prompt}
    match hook(
        shim,
        "spawn",
        shim.agent,
        {
            "event": "beforeTool",
            "tool": "delegate",
            "call": f"toolu_{worker.id}",
            "input": delegate,
            "history": [],
            "usage": None,
        },
    ):
        case Deny(reason):
            append(
                shim.sandbox,
                WorkerSpawn(role, shim.caller, prompt, SpawnRefused(reason)),
            )
            print(f"spawn: refused by the spawn hook: {reason}")
            return 1
        case Allow(spawned):
            pass
    bound = hook(
        shim,
        "bind",
        shim.agent,
        {
            "event": "afterTool",
            "tool": "delegate",
            "call": f"toolu_{worker.id}",
            "input": delegate,
            "output": {"status": "completed", "agentId": worker.id, "agentType": role},
            "context": None,
        },
    )
    begun = hook(shim, "begin", worker, {"event": "agentStart"})
    session = SessionId(str(uuid.uuid4()))
    child = replace(shim, caller=session, agent=worker)
    system = system_file(shim.sandbox, shim.tools.files / ".claude", Subagent(role))
    output = call(
        argv(shim.claude, WORKER_LIMITS, system, ["--session-id", session]),
        "\n\n".join(part for part in (prompt, context_of(begun)) if part),
        Path.cwd(),
        shim_env(child),
        TIMEOUT,
    )
    handed = final_text(output)
    back = hook(
        shim,
        "handback",
        worker,
        {
            "event": "beforeTool",
            "tool": "handback",
            "call": None,
            "input": {"message": handed},
            "history": [],
            "usage": None,
        },
    )
    match back:
        case Allow():
            handback: HandbackOutcome = Took()
        case Deny(reason):
            handback = HandbackRefused(reason)
        case _:
            assert_never(back)
    stream, _ = keep_stream(shim.sandbox, role, output)
    append(
        shim.sandbox,
        WorkerSpawn(role, shim.caller, prompt, Ran(Run(session, stream), handback)),
    )
    print("\n\n".join(part for part in (spawned, context_of(bound), handed) if part))
    return 0


def state(args: Sequence[str], shim: Shim) -> int:
    """The branch's `state`, then the bind hook after a `state init` that
    started or resumed a run: Claude Code fires it on that Bash call, and a
    child lead's later hooks find its run by it."""
    done = subprocess.run(
        [str(shim.tools.state_bin / "state"), *args],
        stdout=subprocess.PIPE,
        text=True,
        check=False,
    )
    _ = sys.stdout.write(done.stdout)
    if args[:1] == ["init"] and done.returncode == 0:
        bound = hook(
            shim,
            "bind",
            shim.agent,
            {
                "event": "afterTool",
                "tool": "shell",
                "call": None,
                "input": {
                    "command": " ".join(["state", *args]),
                    "description": "start the run",
                },
                "output": {"stdout": done.stdout, "stderr": "", "interrupted": False},
                "context": None,
            },
        )
        print(context_of(bound))
    return done.returncode


def hook(
    shim: Shim, name: str, agent: Agent, fields: Mapping[str, object]
) -> HookReply:
    """Fires one kernel hook, as Claude Code's would in the caller's cwd. A
    hook that fails is a harness bug: it throws."""
    event = {
        "session": shim.session,
        "cwd": str(Path.cwd()),
        "agent": hook_agent(agent),
        "harness": "claude-code",
        "transcript_path": None,
        **fields,
    }
    printed = subprocess.run(
        [str(shim.tools.state_bin / "state-hook"), name],
        input=json.dumps(event),
        env=shim_env(shim),
        capture_output=True,
        text=True,
        check=True,
    ).stdout
    match cast("object", json.loads(printed)) if printed.strip() else None:
        case {"decision": "deny", "reason": str(reason)}:
            return Deny(reason)
        case {"context": str(context)}:
            return Allow(context)
        case _:
            return Allow("")


def hook_agent(agent: Agent) -> dict[str, str] | None:
    """The event's `agent`: none for the lead, as Claude Code's hooks."""
    match agent:
        case Lead():
            return None
        case Worker() as worker:
            return asdict(worker)


def context_of(reply: HookReply) -> str:
    match reply:
        case Allow(context):
            return context.strip()
        case Deny(reason):
            return reason


def shim_env(shim: Shim) -> dict[str, str]:
    """A run's environment: the sandbox's, what its shims read, and a Bash
    timeout that outlasts a worker's run."""
    return {
        **env(shim.sandbox, shim.path, shim.config_dir),
        "BASH_DEFAULT_TIMEOUT_MS": str(TIMEOUT * 1000),
        "BASH_MAX_TIMEOUT_MS": str(TIMEOUT * 1000),
        "DRYRUN_CLAUDE": shim.claude,
        "DRYRUN_STATE_BIN": str(shim.tools.state_bin),
        "DRYRUN_FILES": str(shim.tools.files),
        "DRYRUN_GOLDENS": str(shim.tools.goldens),
        "DRYRUN_GH": str(shim.tools.gh),
        "DRYRUN_ROOT": str(shim.sandbox.root),
        "DRYRUN_PATH": shim.path,
        "DRYRUN_HOOK_SESSION": shim.session,
        "DRYRUN_SESSION": shim.caller,
        "DRYRUN_AGENT": agent_text(shim.agent),
        "DRYRUN_CAP": str(shim.cap),
    }


def shim_of(environ: Mapping[str, str]) -> Shim:
    """`shim_env`'s inverse. Set by the harness: a missing key is its bug."""
    return Shim(
        claude=environ["DRYRUN_CLAUDE"],
        tools=bundle(environ),
        sandbox=Sandbox(Path(environ["DRYRUN_ROOT"])),
        path=environ["DRYRUN_PATH"],
        config_dir=Path(environ["CLAUDE_CONFIG_DIR"]),
        session=SessionId(environ["DRYRUN_HOOK_SESSION"]),
        caller=SessionId(environ["DRYRUN_SESSION"]),
        agent=agent_of(environ["DRYRUN_AGENT"]),
        cap=float(environ["DRYRUN_CAP"]),
    )


def agent_text(agent: Agent) -> str:
    match agent:
        case Lead():
            return ""
        case Worker(agent_id, role):
            return f"{agent_id} {role}"


def agent_of(text: str) -> Agent:
    """`agent_text`'s inverse. Any other text is a harness bug: it throws."""
    match text.split():
        case []:
            return Lead()
        case [agent_id, role]:
            return Worker(agent_id, role)
        case _:
            raise ValueError(
                f"DRYRUN_AGENT is neither empty nor '<id> <role>': {text!r}"
            )


def write_shims(sandbox: Sandbox) -> None:
    """`spawn` and `state` in the sandbox's bin: this module, run as each.
    The shim `state` replaces the kernel's link, which it calls itself."""
    for name in ("spawn", "state"):
        shim = sandbox.bin / name
        shim.unlink(missing_ok=True)
        _ = shim.write_text(
            f'#!/bin/sh\nexec {sys.executable} {Path(__file__).resolve()} {name} "$@"\n'
        )
        shim.chmod(0o755)


def system_file(sandbox: Sandbox, claude_dir: Path, source: Source) -> Path:
    """The source's text and the harness's notes, for
    `--append-system-prompt-file`."""
    prompts = sandbox.root / "prompts"
    prompts.mkdir(exist_ok=True)
    return source_file(
        prompts, claude_dir, source, SPAWN_NOTE, TMP_NOTE.format(tmp=sandbox.tmp)
    )


def keep_stream(
    sandbox: Sandbox, who: str, output: Output | RunFailed
) -> tuple[str, Result | RunFailed]:
    """Keeps a call's stream in the sandbox's `streams` dir: its path and the
    call's result."""
    streams = sandbox.root / "streams"
    streams.mkdir(exist_ok=True)
    stream = streams / f"{len(list(streams.iterdir())):03d}-{who}.jsonl"
    match output:
        case Output(lines=lines):
            _ = stream.write_text("".join(f"{line}\n" for line in lines))
            ended = result_of(output)
        case RunFailed() as failed:
            _ = stream.write_text("")
            ended = failed
    return str(stream), ended


def append(sandbox: Sandbox, entry: Entry) -> None:
    """Adds an entry to the flow's run index: one JSON object a line."""
    with (sandbox.root / "runs.jsonl").open("a") as index:
        _ = index.write(json.dumps(line_of(entry)) + "\n")


class Tag(StrEnum):
    """The run index's `kind` tags, one per arm of its SUMs."""

    LEAD = "lead"
    WORKER = "worker"
    RAN = "ran"
    SPAWN_REFUSED = "spawn-refused"
    BUDGET_SPENT = "budget-spent"
    TOOK = "took"
    HANDBACK_REFUSED = "handback-refused"


def line_of(entry: Entry) -> dict[str, object]:
    """An entry as an index line, each SUM tagged by `kind`."""
    match entry:
        case LeadCall(who, prompt, run):
            return {"kind": Tag.LEAD, "who": who, "prompt": prompt, "run": asdict(run)}
        case WorkerSpawn(who, parent, prompt, outcome):
            return {
                "kind": Tag.WORKER,
                "who": who,
                "parent": parent,
                "prompt": prompt,
                "outcome": outcome_line(outcome),
            }
        case _:
            assert_never(entry)


def outcome_line(outcome: SpawnOutcome) -> dict[str, object]:
    match outcome:
        case Ran(run, handback):
            return {
                "kind": Tag.RAN,
                "run": asdict(run),
                "handback": handback_line(handback),
            }
        case SpawnRefused(reason):
            return {"kind": Tag.SPAWN_REFUSED, "reason": reason}
        case BudgetSpent():
            return {"kind": Tag.BUDGET_SPENT}
        case _:
            assert_never(outcome)


def handback_line(handback: HandbackOutcome) -> dict[str, object]:
    match handback:
        case Took():
            return {"kind": Tag.TOOK}
        case HandbackRefused(reason):
            return {"kind": Tag.HANDBACK_REFUSED, "reason": reason}
        case _:
            assert_never(handback)


def read_entries(sandbox: Sandbox) -> list[Entry]:
    index = sandbox.root / "runs.jsonl"
    if not index.exists():
        return []
    return [
        entry_of(cast("object", json.loads(line)))
        for line in index.read_text().splitlines()
    ]


def entry_of(line: object) -> Entry:
    """`line_of`'s inverse. Only `append` writes the index, so a line in
    another form is a bug."""
    match line:
        case {
            "kind": Tag.LEAD,
            "who": str(who),
            "prompt": str(prompt),
            "run": object() as run,
        }:
            return LeadCall(who, prompt, run_of(run))
        case {
            "kind": Tag.WORKER,
            "who": str(who),
            "parent": str(parent),
            "prompt": str(prompt),
            "outcome": object() as outcome,
        }:
            return WorkerSpawn(who, SessionId(parent), prompt, outcome_of(outcome))
        case _:
            raise ValueError(f"run index line in no known form: {line}")


def outcome_of(outcome: object) -> SpawnOutcome:
    match outcome:
        case {
            "kind": Tag.RAN,
            "run": object() as run,
            "handback": object() as handback,
        }:
            return Ran(run_of(run), handback_of(handback))
        case {"kind": Tag.SPAWN_REFUSED, "reason": str(reason)}:
            return SpawnRefused(reason)
        case {"kind": Tag.BUDGET_SPENT}:
            return BudgetSpent()
        case _:
            raise ValueError(f"spawn outcome in no known form: {outcome}")


def handback_of(handback: object) -> HandbackOutcome:
    match handback:
        case {"kind": Tag.TOOK}:
            return Took()
        case {"kind": Tag.HANDBACK_REFUSED, "reason": str(reason)}:
            return HandbackRefused(reason)
        case _:
            raise ValueError(f"hand-back in no known form: {handback}")


def run_of(run: object) -> Run:
    match run:
        case {"session": str(session), "stream": str(stream)}:
            return Run(SessionId(session), stream)
        case _:
            raise ValueError(f"run in no known form: {run}")


def runs_of(entries: Sequence[Entry]) -> list[tuple[str, Run]]:
    """The calls that ran, in order, with who ran each."""
    found: list[tuple[str, Run]] = []
    for entry in entries:
        match entry:
            case LeadCall(who=who, run=run):
                found.append((who, run))
            case WorkerSpawn(who=who, outcome=outcome):
                match outcome:
                    case Ran(run=run):
                        found.append((who, run))
                    case SpawnRefused() | BudgetSpent():
                        pass
    return found


def spent(sandbox: Sandbox) -> float:
    """The flow's cost so far, each session counted once."""
    results = [run_result(run) for _, run in runs_of(read_entries(sandbox))]
    return total_cost(result for result in results if isinstance(result, Result))


def run_result(run: Run) -> Result | RunFailed:
    return last_result(Path(run.stream).read_text().splitlines())


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:], os.environ))
