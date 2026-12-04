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
from pathlib import Path
from typing import cast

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
class Worker:
    """A subagent as the hooks name it: its agent id and role."""

    id: str
    role: str


@dataclass(frozen=True)
class Shim:
    """What the sandbox's shims need, carried in each run's environment.

    `session` is the top lead's, which every hook names, as a subagent's hooks
    name its lead's session; `caller` is the calling run's own Claude session,
    and `agent` the calling subagent, None for the lead."""

    claude: str
    tools: Bundle
    sandbox: Sandbox
    # The system PATH the sandbox's own bin goes in front of.
    path: str
    config_dir: Path
    session: SessionId
    caller: SessionId
    agent: Worker | None
    cap: float


@dataclass(frozen=True)
class Entry:
    """One Claude call of a flow, in the order they ended. A spawn refused
    before its run has no session and no stream. `parent` is the session
    that spawned it, None for a lead's call."""

    who: str
    session: SessionId | None
    parent: SessionId | None
    stream: str | None
    prompt: str
    refused: str | None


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
        append(shim.sandbox, Entry(role, None, shim.caller, None, prompt, None))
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
            refusal = f"spawn: {reason}"
            append(shim.sandbox, Entry(role, None, shim.caller, None, prompt, refusal))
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
    refused = f"hand-back: {back.reason}" if isinstance(back, Deny) else None
    _ = record(
        shim.sandbox, Entry(role, session, shim.caller, None, prompt, refused), output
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
    shim: Shim, name: str, agent: Worker | None, fields: Mapping[str, object]
) -> HookReply:
    """Fires one kernel hook, as Claude Code's would in the caller's cwd. A
    hook that fails is a harness bug: it throws."""
    event = {
        "session": shim.session,
        "cwd": str(Path.cwd()),
        "agent": asdict(agent) if agent else None,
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
        "DRYRUN_AGENT": f"{shim.agent.id} {shim.agent.role}" if shim.agent else "",
        "DRYRUN_CAP": str(shim.cap),
    }


def shim_of(environ: Mapping[str, str]) -> Shim:
    """`shim_env`'s inverse. Set by the harness: a missing key is its bug."""
    match environ["DRYRUN_AGENT"].split():
        case [agent_id, role]:
            agent: Worker | None = Worker(agent_id, role)
        case _:
            agent = None
    return Shim(
        claude=environ["DRYRUN_CLAUDE"],
        tools=bundle(environ),
        sandbox=Sandbox(Path(environ["DRYRUN_ROOT"])),
        path=environ["DRYRUN_PATH"],
        config_dir=Path(environ["CLAUDE_CONFIG_DIR"]),
        session=SessionId(environ["DRYRUN_HOOK_SESSION"]),
        caller=SessionId(environ["DRYRUN_SESSION"]),
        agent=agent,
        cap=float(environ["DRYRUN_CAP"]),
    )


def write_shims(sandbox: Sandbox) -> None:
    """`spawn` and `state` in the sandbox's bin: this module, run as each."""
    for name in ("spawn", "state"):
        shim = sandbox.bin / name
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


def record(
    sandbox: Sandbox, ran: Entry, output: Output | RunFailed
) -> Result | RunFailed:
    """Keeps a call's stream, and its entry in the flow's index; its result."""
    streams = sandbox.root / "streams"
    stream = streams / f"{len(list(streams.iterdir())):03d}-{ran.who}.jsonl"
    match output:
        case Output(lines=lines):
            _ = stream.write_text("".join(f"{line}\n" for line in lines))
            ended = result_of(output)
        case RunFailed() as failed:
            _ = stream.write_text("")
            ended = failed
    append(sandbox, replace(ran, stream=str(stream)))
    return ended


def append(sandbox: Sandbox, entry: Entry) -> None:
    with (sandbox.root / "runs.jsonl").open("a") as index:
        _ = index.write(json.dumps(asdict(entry)) + "\n")


def read_entries(sandbox: Sandbox) -> list[Entry]:
    index = sandbox.root / "runs.jsonl"
    if not index.exists():
        return []
    return [
        Entry(**cast("dict[str, str | None]", json.loads(line)))  # pyright: ignore[reportArgumentType]
        for line in index.read_text().splitlines()
    ]


def spent(sandbox: Sandbox) -> float:
    """The flow's cost so far, each session counted once."""
    results = [entry_result(entry) for entry in read_entries(sandbox) if entry.stream]
    return total_cost(result for result in results if isinstance(result, Result))


def entry_result(entry: Entry) -> Result | RunFailed:
    return last_result(Path(entry.stream or "").read_text().splitlines())


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:], os.environ))
