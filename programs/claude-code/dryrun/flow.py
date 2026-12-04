"""Mode `flow`: Haiku leads the architect, engineer and 10x flows on a toy
task, from `state next` and the skill text alone, and plays each worker it
spawns from that worker's role file.

Each lead runs in its own sandbox, with the shims of `shim.py` on its PATH.
A simulated user answers each turn's end, until the run is done or stalls.

Every `state next` a run made is checked against the action that came after
it, with the classifier of mode `first`. Flow-only checks add `state`
refusals and the same advice 3 times in a row."""

import re
import sys
import uuid
from collections.abc import Mapping, Sequence
from dataclasses import dataclass
from enum import StrEnum
from pathlib import Path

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
    ended_early,
    expected_action,
    match,
    names_of,
    parse,
    render,
)
from claude import (
    Limits,
    Result,
    RunFailed,
    SessionId,
    Tool,
    Turn,
    argv,
    call,
    ending,
    events_of,
    final_text,
    run_facts,
    spend,
    turn_of,
)
from first import USER_LEADS, Skill
from sandbox import Bundle, Sandbox, create, env, stdout
from shim import (
    TIMEOUT,
    BudgetSpent,
    Entry,
    Outcome,
    Ran,
    Shim,
    SpawnRefused,
    append,
    keep_stream,
    read_entries,
    run_result,
    runs_of,
    shim_env,
    spent,
    system_file,
    write_shims,
)


class Fuel(StrEnum):
    LOW = "low"
    MAX = "max"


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
# Sized for Fuel Max, which runs every refine pass and the review.
LEAD_LIMITS = Limits(max_turns=300, max_budget_usd=3.0)
# The whole flow's cost, summed over every session: `--max-budget-usd` caps
# one call only.
FLOW_CAP: Mapping[Fuel, float] = {Fuel.MAX: 10.0, Fuel.LOW: 3.0}
# The user's replies a flow may take before it counts as stalled.
USER_TURNS = 30
REPEATS = 3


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
    for lead, skill in USER_LEADS.items():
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
        results=tuple(run_result(run) for run in runs_of(entries)),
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
        stream, ended = keep_stream(shim.sandbox, lead, output)
        append(shim.sandbox, Entry(lead, None, prompt, Ran(shim.session, stream, None)))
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
    match ended_early(ending(ended)):
        case Stall() | HarnessError() as verdict:
            return verdict
        case None if cost >= cap:
            return Stall(StallClass.EARLY_STOP, f"flow budget ${cap:.2f} spent")
        case None:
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
        case Tool(name="Bash"):
            command = bash_command(tool)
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
            turn_of(events_of(Path(run.stream).read_text().splitlines()))
            for run in runs_of(entries)
            if run.session == session
        ]
        prompts = [entry.prompt for entry in entries if entry.parent == session]
        found.extend(
            Finding(who, at, stall) for at, stall in turn_findings(turns, prompts)
        )
    for entry in entries:
        if entry.parent is None:
            continue
        match spawn_end(entry.outcome):
            case Stall() | HarnessError() as verdict:
                found.append(Finding(entry.who, "its end", verdict))
            case None:
                pass
    return found


def sessions(entries: Sequence[Entry]) -> list[tuple[SessionId, str]]:
    """Each session that ran, once, in order, with who ran it."""
    seen: dict[SessionId, str] = {}
    for entry in entries:
        match entry.outcome:
            case Ran(session=session):
                _ = seen.setdefault(session, entry.who)
            case SpawnRefused() | BudgetSpent():
                pass
    return list(seen.items())


def spawn_end(outcome: Outcome) -> Stall | HarnessError | None:
    """A spawn the kernel refused, or a worker's run and its end. A spawn
    past the budget is the lead's stall, which `after_turn` finds."""
    match outcome:
        case Ran() as run:
            return worker_end(run_result(run), run.handback_refused)
        case SpawnRefused(reason):
            return Stall(StallClass.WRONG_ACTION, f"refused spawn: {reason}")
        case BudgetSpent():
            return None


def worker_end(
    ended: Result | RunFailed, handback_refused: str | None
) -> Stall | HarnessError | None:
    """A worker's run that ended early, or whose hand-back the kernel
    refused. A lead's ending is `after_turn`'s."""
    match ended_early(ending(ended)), handback_refused:
        case Stall() | HarnessError() as verdict, _:
            return verdict
        case None, str(reason):
            return Stall(StallClass.WRONG_ACTION, f"refused hand-back: {reason}")
        case None, None:
            return None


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
    rows = stdout([state, "sql", TOP_RUN], shim.sandbox.root, run_env).splitlines()[1:]
    match [row.split("\t") for row in rows]:
        case []:
            return NoRun()
        case [["finished", *_], *_]:
            return Finished()
        case [["stopped", _, _, reason, detail], *_]:
            return Stopped(reason, detail)
        case [[_, step, worktree, *_], *_]:
            return Active(step, parse(stdout([state, "next"], Path(worktree), run_env)))
        case other:
            raise ValueError(f"state sql printed no run row: {other}")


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
            f"flow {flow.lead}: reached DONE {reached}, {len(flow.results)} runs, {spend(results)}"
        )
    results = [r for flow in flows for r in flow.results if isinstance(r, Result)]
    stalls = sum(isinstance(f.verdict, Stall) for flow in flows for f in flow.findings)
    out.append(f"flow: {len(flows)} leads, {stalls} stalls, {spend(results)}")
    return out


def facts(flows: Sequence[FlowRun]) -> list[dict[str, object]]:
    """Each flow's outcome, its runs' facts under Claude's own field names,
    and its stall lines: a flow's streams are not kept, so its stalls are."""
    return [
        {
            "case": flow.lead,
            "reached_done": flow.reached,
            "runs": [
                {"session_id": result.session_id, **run_facts(result)}
                for result in flow.results
                if isinstance(result, Result)
            ],
            "stalls": [line for line in lines([flow]) if line.startswith("STALL")],
        }
        for flow in flows
    ]
