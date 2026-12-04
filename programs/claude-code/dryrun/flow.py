"""Mode `flow`: Haiku leads the architect, engineer and 10x flows on a toy
task, from `state next` and the skill text alone, and plays each worker it
spawns from that worker's role file.

Each lead runs in its own sandbox. No Claude Code hook runs: the sandbox's
`spawn` and `state` shims fire the kernel's hooks themselves. `spawn <role>
<prompt-file>` stands in for the Agent tool: the spawn, bind and begin hooks,
a nested Claude run as the worker, then the handback hook. `state` binds its
caller after a `state init`, as the bind hook does on a real Bash call. A
simulated user answers each turn's end, until the run is done or stalls.

Every `state next` a run made is checked against the action that came after
it, with the classifier of mode `first`. Flow-only checks add `state`
refusals and the same advice 3 times in a row.

Run as `flow.py spawn|state ...`, this module is the shims themselves."""

import json
import math
import os
import re
import subprocess
import sys
import uuid
from collections.abc import Iterable, Mapping, Sequence
from dataclasses import asdict, dataclass, replace
from enum import StrEnum
from pathlib import Path
from typing import cast

from advice import (
    ActionName,
    Advice,
    Agent,
    Ask,
    AsksUser,
    Await,
    AwaitAnswer,
    AwaitChildren,
    AwaitWorker,
    Bash,
    Done,
    EndsTurn,
    EndTurn,
    Expected,
    Handback,
    HandsBack,
    HarnessError,
    Kind,
    Named,
    Ok,
    Parked,
    Question,
    Reads,
    Reports,
    Resume,
    Resumes,
    RunMany,
    RunOne,
    Spawn,
    Stall,
    StallClass,
    Stop,
    TriageAsk,
    TriageForward,
    TriageRetry,
    TriageRule,
    Unknown,
    Verdict,
    Waiting,
    expected_action,
    match,
    names_of,
    parse,
    render,
)
from claude import (
    Limits,
    Output,
    Result,
    RunFailed,
    SessionId,
    Subtype,
    argv,
    call,
    events_of,
    last_result,
    result_of,
    total_cost,
)
from first import Skill, Source, Subagent, label, system_texts
from sandbox import Bundle, Sandbox, bundle, create, env


class Fuel(StrEnum):
    LOW = "low"
    MAX = "max"


# The lead skill each flow starts from.
LEADS: Mapping[str, Skill] = {
    "architect": Skill("architect"),
    "engineer": Skill("engineer"),
    "10x": Skill("10x-engineer"),
}
TOY = {
    "calc.py": "def add(a, b):\n    return a + b\n",
    "test_calc.py": (
        "import unittest\n\nfrom calc import add\n\n\n"
        "class AddTest(unittest.TestCase):\n"
        "    def test_adds(self):\n"
        "        self.assertEqual(add(2, 3), 5)\n"
    ),
}
TASK = "Add a function `subtract(a, b)` to calc.py, with a unit test in test_calc.py."
# The one line of prose the harness adds: real runs spawn with the Agent tool.
SPAWN_NOTE = (
    "In this sandbox the Agent tool is replaced by `spawn <role> <prompt-file>`:"
    " write the prompt you would give the Agent tool to a file, then run that"
    " command with Bash. It runs the subagent and prints its hand-back."
)
# Sized for Fuel Max, which runs every refine pass and the review.
LEAD_LIMITS = Limits(max_turns=300, max_budget_usd=3.0)
WORKER_LIMITS = Limits(max_turns=200, max_budget_usd=2.0)
# The whole flow's cost, summed over every session: `--max-budget-usd` caps
# one call only.
FLOW_CAP: Mapping[Fuel, float] = {Fuel.MAX: 10.0, Fuel.LOW: 3.0}
# The user's replies a flow may take before it counts as stalled.
USER_TURNS = 30
REPEATS = 3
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


@dataclass(frozen=True)
class Finding:
    """A stall or harness error, by who met it and the step it was at."""

    who: str
    at: str
    verdict: Stall | HarnessError


@dataclass(frozen=True)
class FlowRun:
    lead: str
    reached: bool
    results: tuple[Result | RunFailed, ...]
    findings: tuple[Finding, ...]


def run_flow(  # noqa: PLR0913 - run_first's five, and the Fuel
    claude: str, tools: Bundle, root: Path, path: str, config_dir: Path, fuel: Fuel
) -> list[FlowRun]:
    """Each lead's flow, each in a sandbox under the empty dir `root`."""
    flows: list[FlowRun] = []
    for lead, skill in LEADS.items():
        print(f"flow {lead}", file=sys.stderr)
        (root / lead).mkdir()
        session = SessionId(str(uuid.uuid4()))
        flows.append(
            run_lead(
                lead,
                skill,
                Shim(
                    claude=claude,
                    tools=tools,
                    sandbox=Sandbox(root / lead),
                    path=path,
                    config_dir=config_dir,
                    session=session,
                    caller=session,
                    agent=None,
                    cap=FLOW_CAP[fuel],
                ),
                task_prompt(lead, fuel),
            )
        )
    return flows


def task_prompt(lead: str, fuel: Fuel) -> str:
    """The toy task as the user words it to each lead: the architect ends
    with an issue, the 10x lead gets it as a one-task breakdown."""
    asks = {
        "architect": f"{TASK} End with a GitHub issue for it.",
        "engineer": TASK,
        "10x": f"The breakdown is one task, t1: {TASK}",
    }
    return f"Fuel: {fuel.value.capitalize()}\n\n{asks[lead]}"


def run_lead(lead: str, skill: Skill, shim: Shim, task: str) -> FlowRun:
    """The lead's flow in its sandbox, then every run's findings."""
    _ = create(
        shim.sandbox.root,
        {"state-hook": shim.tools.state_bin / "state-hook", "gh": shim.tools.gh},
        TOY,
        shim.path,
    )
    write_shims(shim.sandbox)
    (shim.sandbox.root / "streams").mkdir()
    outcome = drive(lead, skill, shim, task)
    entries = read_entries(shim.sandbox)
    return FlowRun(
        lead=lead,
        reached=isinstance(outcome, Reached),
        results=tuple(entry_result(entry) for entry in entries if entry.stream),
        findings=(
            *run_findings(entries),
            *((outcome,) if isinstance(outcome, Finding) else ()),
        ),
    )


def drive(lead: str, skill: Skill, shim: Shim, task: str) -> "Reached | Finding":
    """The lead's turns in one session, each answered by the simulated user,
    until the run reaches DONE or the lead stalls."""
    system = system_file(shim.sandbox, shim.tools.files / ".claude", skill)
    prompt = task
    for turn in range(USER_TURNS):
        print(f"flow {lead} turn {turn + 1}", file=sys.stderr)
        session = ["--session-id" if turn == 0 else "--resume", shim.session]
        output = call(
            argv(shim.claude, LEAD_LIMITS, system, session),
            prompt,
            shim.sandbox.repo,
            shim_env(shim),
            TIMEOUT,
        )
        ended = record(
            shim.sandbox, Entry(lead, shim.session, None, None, prompt, None), output
        )
        top = snapshot(shim)
        cost = spent(shim.sandbox)
        match after_turn(ended, cost, shim.cap, top, final_text(output)):
            case Reached() as reached:
                return reached
            case Say(text):
                prompt = text
            case Stall() | HarnessError() as verdict:
                return Finding(lead, step_of(top), verdict)
    return Finding(
        lead,
        "the end",
        Stall(StallClass.EARLY_STOP, f"no DONE after {USER_TURNS} user turns"),
    )


# Reply to a lead's turn end: the run reached DONE, or the user says this.
@dataclass(frozen=True)
class Reached:
    pass


@dataclass(frozen=True)
class Say:
    text: str


Reply = Reached | Say | Stall | HarnessError


def after_turn(
    ended: Result | RunFailed, cost: float, cap: float, top: "Snapshot", final: str
) -> Reply:
    """What follows a lead's turn: how its call ended, the flow's cost so far
    against its cap, then the user's reply to where the run stands."""
    match ended:
        case RunFailed(detail):
            return HarnessError(detail)
        case Result(subtype=subtype):
            match subtype:
                case Subtype.DURING_EXECUTION:
                    return HarnessError("error during execution")
                case Subtype.MAX_TURNS | Subtype.MAX_BUDGET:
                    return Stall(StallClass.EARLY_STOP, subtype.value)
                case Subtype.SUCCESS if cost >= cap:
                    return Stall(StallClass.EARLY_STOP, f"flow budget ${cap:.2f} spent")
                case Subtype.SUCCESS:
                    return user_reply(top, final)


# Where the user's run stands at a turn's end: the top run, read from the
# sandbox store, and the advice `state next` gives it.
@dataclass(frozen=True)
class NoRun:
    pass


@dataclass(frozen=True)
class Finished:
    pass


@dataclass(frozen=True)
class Stopped:
    reason: str
    detail: str


@dataclass(frozen=True)
class Active:
    step: str
    advice: Advice | Unknown


Snapshot = NoRun | Finished | Stopped | Active


def user_reply(top: Snapshot, final: str) -> Reply:
    """The simulated user: answers what the run waits on, and nothing else."""
    match top:
        case NoRun():
            return Stall(StallClass.EARLY_STOP, "lead stopped before state init")
        case Finished():
            return Reached()
        case Stopped(reason, detail):
            return Stall(StallClass.EARLY_STOP, f"run stopped {reason}: {detail}")
        case Active(step, advice):
            return reply_to(step, advice, final)


def reply_to(step: str, advice: Advice | Unknown, final: str) -> Reply:
    match advice:
        case Done():
            return Reached()
        case Ask(kind, _) | AwaitAnswer(question=Question(kind=kind)):
            return Say(answer(kind, final))
        case Await(waiting, _):
            return Say(awaited(waiting))
        case Unknown(line):
            return HarnessError(f"advice in no known form: {line}")
        case (
            Spawn()
            | TriageRule()
            | TriageForward()
            | Parked()
            | AwaitWorker()
            | AwaitChildren()
            | Resume()
            | TriageRetry()
            | TriageAsk()
            | RunOne()
            | RunMany()
            | EndTurn()
            | Stop()
            | Handback()
        ):
            line = render(advice).splitlines()[0]
            return Stall(
                StallClass.EARLY_STOP,
                f"lead stopped at {step}, nothing pending: {line}",
            )


def awaited(waiting: Waiting) -> str:
    """The user's word that what the run waits on happened."""
    match waiting:
        case Waiting.CI:
            return "CI finished green."
        case Waiting.MERGE:
            return "I merged it."


def answer(kind: Kind, final: str) -> str:
    match kind:
        case Kind.STUCK:
            return "Go on."
        case Kind.SCOPE:
            return "Make it a follow-up."
        case Kind.CONFIRM | Kind.PICK | Kind.FACT | Kind.DESIGN | Kind.SECURITY:
            return recommended(final)


RECOMMENDED = re.compile(
    r"^[\s>*\-\d.)]*[\"'`]?(.*?)[\"'`]?\s*\(Recommended\)", re.MULTILINE
)


def recommended(final: str) -> str:
    """The option the lead's question marks recommended, as the user picks it."""
    match RECOMMENDED.search(final):
        case re.Match() as found:
            return found.group(1).strip(" \"'`*")
        case None:
            return "Go with the option you recommend."


def step_of(top: Snapshot) -> str:
    match top:
        case Active(step, _):
            return step
        case NoRun():
            return "the start"
        case Finished() | Stopped():
            return "the end"


# The tool calls of one Claude call, as its stream shows them.
@dataclass(frozen=True)
class Tool:
    name: str
    input: Mapping[str, object]
    output: str


@dataclass(frozen=True)
class Turn:
    tools: tuple[Tool, ...]
    final: str


def turn_of(events: Iterable[Mapping[str, object]]) -> Turn:
    """A call's tool uses in order, each with its result, and its final text."""
    uses: list[tuple[str, str, Mapping[str, object]]] = []
    outputs: dict[str, str] = {}
    final = ""
    for event in events:
        match event:
            # The JSON's lists hold objects: the casts state it.
            case {"type": "assistant", "message": {"content": list(content)}}:  # pyright: ignore[reportUnknownVariableType]
                for block in cast("list[dict[str, object]]", content):
                    match block:
                        case {"type": "tool_use", "id": str(at), "name": str(name)}:
                            fields = cast("dict[str, object]", block.get("input", {}))
                            uses.append((at, name, fields))
                        case {"type": "text", "text": str(text)}:
                            final = text
                        case _:
                            pass
            case {"type": "user", "message": {"content": list(content)}}:  # pyright: ignore[reportUnknownVariableType]
                for block in cast("list[dict[str, object]]", content):
                    match block:
                        case {"type": "tool_result", "tool_use_id": str(at)}:
                            outputs[at] = result_text(block.get("content"))
                        case _:
                            pass
            case {"type": "result", "result": str(text)} if text:
                final = text
            case _:
                pass
    return Turn(
        tuple(Tool(name, fields, outputs.get(at, "")) for at, name, fields in uses),
        final,
    )


def result_text(content: object) -> str:
    """A tool result's text: a string, or a list of text blocks."""
    match content:
        case str(text):
            return text
        case list(blocks):  # pyright: ignore[reportUnknownVariableType]
            return "\n".join(
                str(block.get("text", ""))
                for block in cast("list[dict[str, object]]", blocks)
            )
        case _:
            return ""


STATE_NEXT = re.compile(r"(?:^|[\s;&|(])state next\b")
SPAWN = re.compile(r"(?:^|[\s;&|(])spawn\s+([\w-]+)\s+\S+")
STATE_CALL = re.compile(r"(?:^|[\s;&|(])state\s")
# A refusal: `state <command>: what - why`, then `fix: <command>`.
REFUSAL = re.compile(r"^(state [a-z-]+: .*)\nfix: ", re.MULTILINE)
STEP = re.compile(r"^  at ([^:]+):", re.MULTILINE)
# Tools that only look, as Read does.
LOOKS = frozenset({"Read", "Grep", "Glob"})


@dataclass(frozen=True)
class OtherTool:
    """A tool no action of the answer format names, such as Edit."""

    name: str


def turn_findings(
    turns: Sequence[Turn], prompts: Sequence[str]
) -> list[tuple[str, Stall]]:
    """The stalls of one session's calls, each at its step: the action after
    each `state next` against its advice, `state` refusals, and the same
    advice `REPEATS` times in a row. `prompts` are the session's spawn
    prompts, in order."""
    spawns = [
        (number, index)
        for number, turn in enumerate(turns)
        for index, tool in enumerate(turn.tools)
        if SPAWN.search(bash_command(tool))
    ]
    prompt_at = dict(zip(spawns, prompts, strict=False))
    found: list[tuple[str, Stall]] = []
    at = "the start"
    last = ""
    repeats = 0
    for number, turn in enumerate(turns):
        for index, tool in enumerate(turn.tools):
            command = bash_command(tool)
            if STATE_CALL.search(command) and (refused := REFUSAL.search(tool.output)):
                found.append(
                    (at, Stall(StallClass.WRONG_ACTION, f"refused: {refused.group(1)}"))
                )
            match parse(tool.output) if STATE_NEXT.search(command) else None:
                case None | Unknown():
                    pass
                case advice:
                    line = tool.output.splitlines()[0]
                    at = step.group(1) if (step := STEP.search(tool.output)) else line
                    repeats = repeats + 1 if line == last else 1
                    last = line
                    if repeats == REPEATS:
                        found.append((at, repeated(line)))
                    expected = expected_action(advice)
                    after = (
                        turn.tools[index + 1] if index + 1 < len(turn.tools) else None
                    )
                    prompt = prompt_at.get((number, index + 1), "")
                    match verdict_of(
                        expected, action(after, expected, turn.final, prompt)
                    ):
                        case Stall() as stall:
                            found.append((at, stall))
                        case Ok() | HarnessError():
                            pass
    return found


def repeated(line: str) -> Stall:
    return Stall(StallClass.MISREAD, f"same advice {REPEATS} times in a row: {line}")


def bash_command(tool: Tool) -> str:
    return str(tool.input.get("command", "")) if tool.name == "Bash" else ""


def action(
    tool: Tool | None, expected: Expected, final: str, prompt: str
) -> Named | OtherTool:
    """The action a tool call takes, in the answer format of mode `first`. A
    spawn through the shim is the Agent tool, with the prompt it was given;
    no tool call is the turn's end."""
    match tool:
        case None:
            return turn_end(expected, final)
        case Tool(name="Bash", input=fields):
            command = str(fields.get("command", ""))
            match SPAWN.search(command):
                case re.Match() as spawned:
                    return Named(
                        ActionName.AGENT,
                        {"subagent_type": spawned.group(1), "prompt": prompt},
                    )
                case None:
                    return Named(ActionName.BASH, {"command": command})
        case Tool(name=name, input=fields) if name in LOOKS:
            return Named(ActionName.READ, fields)
        case Tool(name=name):
            return OtherTool(name)


def turn_end(expected: Expected, final: str) -> Named:
    """A turn's end is a hand-back, a question, a report or a plain end: the
    text alone cannot tell them apart, so it is the one the advice expects."""
    match expected:
        case HandsBack():
            line = final.strip().splitlines()[0] if final.strip() else ""
            return Named(ActionName.HAND_BACK, {"line": line})
        case AsksUser():
            return Named(ActionName.ASK_USER, {"question": final})
        case Reports():
            return Named(ActionName.REPORT, {"text": final})
        case Agent() | Bash() | Reads() | EndsTurn() | Resumes():
            return Named(ActionName.END_TURN, {})


def verdict_of(expected: Expected, taken: Named | OtherTool) -> Verdict:
    match taken:
        case Named() as named:
            return match(expected, named)
        case OtherTool(name):
            due = " or ".join(sorted(names_of(expected)))
            return Stall(StallClass.WRONG_ACTION, f"{name} where {due} was due")


def run_findings(entries: Sequence[Entry]) -> list[Finding]:
    """Every session's findings, and each worker's own: how its run ended
    and a refused spawn or hand-back."""
    found: list[Finding] = []
    for session, who in sessions(entries):
        turns = [
            turn_of(events_of(Path(entry.stream).read_text().splitlines()))
            for entry in entries
            if entry.session == session and entry.stream
        ]
        prompts = [entry.prompt for entry in entries if entry.parent == session]
        found.extend(
            Finding(who, at, stall) for at, stall in turn_findings(turns, prompts)
        )
    for entry in entries:
        if entry.parent is None:
            continue
        match worker_end(entry_result(entry) if entry.stream else None, entry.refused):
            case Stall() | HarnessError() as verdict:
                found.append(Finding(entry.who, "its end", verdict))
            case None:
                pass
    return found


def sessions(entries: Sequence[Entry]) -> list[tuple[SessionId, str]]:
    """Each session that ran, once, in order, with who ran it."""
    seen: dict[SessionId, str] = {}
    for entry in entries:
        if entry.session and entry.stream:
            _ = seen.setdefault(entry.session, entry.who)
    return list(seen.items())


def worker_end(
    ended: Result | RunFailed | None, refused: str | None
) -> Stall | HarnessError | None:
    """A worker's run that ended early, or whose spawn or hand-back the
    kernel refused. A lead's ending is `after_turn`'s."""
    match ended, refused:
        case RunFailed(detail), _:
            return HarnessError(detail)
        case Result(subtype=Subtype.DURING_EXECUTION), _:
            return HarnessError("error during execution")
        case Result(subtype=Subtype.MAX_TURNS | Subtype.MAX_BUDGET as subtype), _:
            return Stall(StallClass.EARLY_STOP, subtype.value)
        case _, str(reason):
            return Stall(StallClass.WRONG_ACTION, f"refused {reason}")
        case _:
            return None


def entry_result(entry: Entry) -> Result | RunFailed:
    return last_result(Path(entry.stream or "").read_text().splitlines())


def final_text(output: Output | RunFailed) -> str:
    match output:
        case Output(lines=lines):
            return turn_of(events_of(lines)).final
        case RunFailed():
            return ""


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


TOP_RUN = (
    "SELECT s.status, s.step, s.worktree, coalesce(s.stop_reason, ''),"
    " coalesce(s.stop_detail, '') FROM runs r JOIN run_states s ON s.run_id = r.id"
    " WHERE r.parent_run_id IS NULL ORDER BY r.created_at DESC LIMIT 1"
)


def snapshot(shim: Shim) -> Snapshot:
    """The user's run in the sandbox store, and its advice when active. The
    harness's `state next` is what the lead's next one would print."""
    state = str(shim.tools.state_bin / "state")
    run_env = env(shim.sandbox, shim.path, shim.config_dir)
    rows = kernel([state, "sql", TOP_RUN], shim.sandbox.root, run_env).splitlines()[1:]
    match [row.split("\t") for row in rows]:
        case []:
            return NoRun()
        case [["finished", *_], *_]:
            return Finished()
        case [["stopped", _, _, reason, detail], *_]:
            return Stopped(reason, detail)
        case [[_, step, worktree, *_], *_]:
            return Active(step, parse(kernel([state, "next"], Path(worktree), run_env)))
        case other:
            raise ValueError(f"state sql printed no run row: {other}")


def kernel(command: list[str], cwd: Path, run_env: Mapping[str, str]) -> str:
    return subprocess.run(
        command, cwd=cwd, env=dict(run_env), capture_output=True, text=True, check=True
    ).stdout


def system_file(sandbox: Sandbox, claude_dir: Path, source: Source) -> Path:
    """The source's text and the spawn note, for `--append-system-prompt-file`."""
    prompts = sandbox.root / "prompts"
    prompts.mkdir(exist_ok=True)
    target = prompts / f"{type(source).__name__}-{label(source)}.md"
    if not target.exists():
        _ = target.write_text(
            "\n\n".join([*system_texts(claude_dir, source), SPAWN_NOTE])
        )
    return target


def write_shims(sandbox: Sandbox) -> None:
    """`spawn` and `state` in the sandbox's bin: this module, run as each."""
    for name in ("spawn", "state"):
        shim = sandbox.bin / name
        _ = shim.write_text(
            f'#!/bin/sh\nexec {sys.executable} {Path(__file__).resolve()} {name} "$@"\n'
        )
        shim.chmod(0o755)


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


# A hook's reply, as `state-hook` prints it.
@dataclass(frozen=True)
class Allow:
    context: str


@dataclass(frozen=True)
class Deny:
    reason: str


HookReply = Allow | Deny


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


def context_of(reply: HookReply) -> str:
    match reply:
        case Allow(context):
            return context.strip()
        case Deny(reason):
            return reason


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


def lines(flows: Sequence[FlowRun]) -> list[str]:
    """A line per stall and harness error, an outcome line per flow, then the
    summary."""
    out: list[str] = []
    for flow in flows:
        for finding in flow.findings:
            match finding.verdict:
                case Stall(stall, detail):
                    out.append(
                        f"STALL flow  {flow.lead}  {finding.who} at {finding.at}  {stall}  {detail}"
                    )
                case HarnessError(detail):
                    out.append(
                        f"ERROR flow  {flow.lead}  {finding.who} at {finding.at}  {detail}"
                    )
    for flow in flows:
        results = [result for result in flow.results if isinstance(result, Result)]
        reached = "yes" if flow.reached else "no"
        out.append(
            f"flow {flow.lead}: reached DONE {reached}, {len(flow.results)} runs, ${total_cost(results):.2f}"
        )
    results = [r for flow in flows for r in flow.results if isinstance(r, Result)]
    stalls = sum(isinstance(f.verdict, Stall) for flow in flows for f in flow.findings)
    minutes = math.fsum(result.duration_ms for result in results) / 60_000
    out.append(
        f"flow: {len(flows)} leads, {stalls} stalls, ${total_cost(results):.2f}, {minutes:.1f} min"
    )
    return out


def facts(flows: Sequence[FlowRun]) -> list[dict[str, object]]:
    """Each flow's outcome, its runs' facts under Claude's own field names,
    and its stall lines: a flow's streams are not kept, so its stalls are."""
    return [
        {
            "case": flow.lead,
            "reached_done": flow.reached,
            "runs": [
                {
                    "session_id": result.session_id,
                    "subtype": str(result.subtype),
                    "total_cost_usd": result.total_cost_usd,
                    "num_turns": result.num_turns,
                    "duration_ms": result.duration_ms,
                }
                for result in flow.results
                if isinstance(result, Result)
            ],
            "stalls": [line for line in lines([flow]) if line.startswith("STALL")],
        }
        for flow in flows
    ]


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
            print("usage: flow.py spawn|state ...", file=sys.stderr)
            return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:], os.environ))
