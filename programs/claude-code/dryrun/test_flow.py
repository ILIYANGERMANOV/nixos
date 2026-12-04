"""Mode `flow`: the simulated user, the checks over a run's tool calls, the
shims' environment, and a replay of the whole mode through a fake Claude that
plays scripted turns, running their Bash commands for real in the sandbox.
No live Claude run."""

import json
import os
import sys
from pathlib import Path
from typing import TypedDict, cast

import pytest
from advice import (
    Ask,
    Await,
    AwaitAnswer,
    Done,
    HarnessError,
    Kind,
    QId,
    Question,
    RunMany,
    Stall,
    StallClass,
    Unknown,
    Waiting,
)
from claude import Result, RunFailed, SessionId, Subtype
from dryrun import Exit, main
from flow import (
    FLOW_CAP,
    REPEATS,
    SPAWN_NOTE,
    Active,
    Finished,
    Fuel,
    NoRun,
    Reached,
    Say,
    Shim,
    Stopped,
    Tool,
    Turn,
    Worker,
    after_turn,
    shim_env,
    shim_of,
    task_prompt,
    turn_findings,
    turn_of,
    user_reply,
    worker_end,
)
from hypothesis import given
from hypothesis import strategies as st
from sandbox import Bundle, Sandbox

GOLDENS = Path(os.environ.get("DRYRUN_GOLDENS", ""))
SUCCESS = Path(__file__).parent / "fixtures" / "run-success.jsonl"
CONFIRM = Ask(Kind.CONFIRM, "the presented plan: confirmed, or adjusted, or questions?")
OPTIONS = 'Build it?\n1. "Yes, build it" (Recommended)\n2. "No, adjust"'
GATHER = (
    "RUN one option below\n"
    "  at gather: a branch you pick - take one option below, then state next\n"
    "  options:\n"
    "    state record gather.enough - on to gather/researchers\n"
    "    state record gather.research - on to gather/research\n"
)
SPAWN = (
    "SPAWN researcher background: yes\n"
    "  at gather/research: a step a researcher subagent runs\n"
)
HANDBACK = "HANDBACK READY https://pr/1\n  at the end: the flow is done\n"
REFUSAL = "state record: record plan.done - the plan's path\nfix: state record plan.done <path>\n"


def ok(subtype: Subtype = Subtype.SUCCESS) -> Result:
    return Result(SessionId("s"), subtype, 0.01, 1, 1, None)


def next_(output: str) -> Tool:
    return bash("state next", output)


def bash(command: str, output: str = "") -> Tool:
    return Tool("Bash", {"command": command}, output)


def test_the_user_picks_the_option_the_lead_recommends() -> None:
    assert user_reply(Active("confirm", CONFIRM), OPTIONS) == Say("Yes, build it")


def test_with_no_option_recommended_the_user_leaves_it_to_the_lead() -> None:
    assert user_reply(Active("confirm", CONFIRM), "Build it?") == Say(
        "Go with the option you recommend."
    )


@pytest.mark.parametrize(
    ("kind", "reply"),
    [(Kind.STUCK, "Go on."), (Kind.SCOPE, "Make it a follow-up.")],
)
def test_the_user_answers_a_forwarded_question_by_its_kind(
    kind: Kind, reply: str
) -> None:
    waiting = AwaitAnswer(Question(kind, QId("r1:4"), "what now?"))

    assert user_reply(Active("gather", waiting), OPTIONS) == Say(reply)


def test_ci_awaited_is_reported_green() -> None:
    awaiting = Active("await_ci", Await(Waiting.CI, "https://pr/1"))

    assert user_reply(awaiting, "") == Say("CI finished green.")


@pytest.mark.parametrize("top", [Finished(), Active("out", Done("https://pr/1"))])
def test_a_finished_run_reached_done(top: Finished | Active) -> None:
    assert user_reply(top, "") == Reached()


def test_a_lead_ending_its_turn_with_work_left_stopped_early() -> None:
    match user_reply(Active("gather", RunMany(())), "I am done."):
        case Stall(stall, detail):
            assert stall is StallClass.EARLY_STOP
            assert "at gather, nothing pending: RUN one option below" in detail
        case other:
            raise AssertionError(other)


@pytest.mark.parametrize(
    "top", [NoRun(), Stopped("blocked", "no access")], ids=["no run", "stopped"]
)
def test_a_run_never_started_or_stopped_is_an_early_stop(top: NoRun | Stopped) -> None:
    match user_reply(top, ""):
        case Stall(stall, _):
            assert stall is StallClass.EARLY_STOP
        case other:
            raise AssertionError(other)


def test_advice_in_no_known_form_is_a_harness_error() -> None:
    assert isinstance(user_reply(Active("x", Unknown("??")), ""), HarnessError)


def test_a_call_capped_on_turns_stalls_before_the_user_replies() -> None:
    reply = after_turn(ok(Subtype.MAX_TURNS), 0, 1, Finished(), "")

    assert reply == Stall(StallClass.EARLY_STOP, "error_max_turns")


def test_a_flow_past_its_budget_stalls_even_when_the_run_is_done() -> None:
    reply = after_turn(ok(), FLOW_CAP[Fuel.MAX], FLOW_CAP[Fuel.MAX], Finished(), "")

    assert isinstance(reply, Stall)
    assert "budget" in reply.detail


def test_a_call_with_no_result_is_a_harness_error() -> None:
    assert after_turn(RunFailed("crash"), 0, 1, Finished(), "") == HarnessError("crash")


def test_a_call_under_budget_gets_the_users_reply() -> None:
    assert after_turn(ok(), 0, 1, Finished(), "") == Reached()


def test_the_option_taken_after_state_next_is_no_stall() -> None:
    turn = Turn((next_(GATHER), bash("state record gather.research")), "")

    assert turn_findings([turn], []) == []


def test_a_spawn_through_the_shim_is_the_agent_the_advice_names() -> None:
    turn = Turn((next_(SPAWN), bash("spawn researcher /tmp/p.md")), "")

    assert turn_findings([turn], ["Research calc.py."]) == []


def test_a_spawn_of_another_role_is_a_misread() -> None:
    turn = Turn((next_(SPAWN), bash("spawn implementer /tmp/p.md")), "")

    ((at, stall),) = turn_findings([turn], ["Implement."])

    assert at == "gather/research"
    assert stall.stall is StallClass.MISREAD


def test_ending_the_turn_on_a_run_advice_is_a_wrong_action() -> None:
    ((at, stall),) = turn_findings([Turn((next_(GATHER),), "Shall I go on?")], [])

    assert at == "gather"
    assert stall == Stall(StallClass.WRONG_ACTION, "end_turn where Bash was due")


def test_a_tool_the_answer_format_has_no_name_for_is_a_wrong_action() -> None:
    turn = Turn((next_(GATHER), Tool("Edit", {"file_path": "calc.py"}, "")), "")

    ((_, stall),) = turn_findings([turn], [])

    assert stall == Stall(StallClass.WRONG_ACTION, "Edit where Bash was due")


def test_a_hand_back_with_the_advised_line_is_no_stall() -> None:
    turn = Turn((next_(HANDBACK),), "READY https://pr/1\n\nThe PR is ready.")

    assert turn_findings([turn], []) == []


def test_a_state_refusal_is_a_wrong_action_at_the_step_last_advised() -> None:
    turn = Turn(
        (
            next_(GATHER),
            bash("state record gather.research"),
            bash("state record plan.done", REFUSAL),
        ),
        "",
    )

    ((at, stall),) = turn_findings([turn], [])

    assert at == "gather"
    assert stall == Stall(
        StallClass.WRONG_ACTION,
        "refused: state record: record plan.done - the plan's path",
    )


def test_the_same_advice_in_a_row_is_one_misread() -> None:
    step = (next_(GATHER), bash("state record gather.research"))
    turns = [Turn(step * (REPEATS + 1), "")]

    found = turn_findings(turns, [])

    assert [stall.stall for _, stall in found] == [StallClass.MISREAD]


def test_advice_between_repeats_resets_the_count() -> None:
    first = (next_(GATHER), bash("state record gather.research"))
    other = (next_(SPAWN), bash("spawn researcher p.md"))
    turns = [Turn(first * (REPEATS - 1) + other + first, "")]

    assert turn_findings(turns, ["p"] * 2) == []


def test_a_recorded_stream_reads_as_its_tool_calls_and_final_text() -> None:
    turn = turn_of(
        json.loads(line) for line in SUCCESS.read_text().splitlines() if line
    )

    assert turn.tools == (
        Tool(
            "Bash",
            {
                "command": "state --help | head -1",
                "description": "Run state help and show first line",
            },
            "state - the run of an agent flow, kept in its run store",
        ),
    )
    assert turn.final.endswith("ZEBRA")


WORDS = st.text(st.characters(categories=["L", "N"]), min_size=1, max_size=12)


@given(
    WORDS,
    st.none() | st.builds(Worker, WORDS, WORDS),
    st.floats(0, 100, allow_nan=False),
)
def test_the_shims_read_back_the_environment_a_run_is_given(
    session: str, agent: Worker | None, cap: float
) -> None:
    shim = Shim(
        claude="/bin/claude",
        tools=Bundle(Path("/s/bin"), Path("/files"), Path("/goldens"), Path("/gh")),
        sandbox=Sandbox(Path("/sandbox/engineer")),
        path="/usr/bin",
        config_dir=Path("/home/u/.claude"),
        session=SessionId(session),
        caller=SessionId(session + "c"),
        agent=agent,
        cap=cap,
    )

    assert shim_of(shim_env(shim)) == shim


class Scene(TypedDict):
    """One scripted call: its Bash commands and its final text."""

    when: str
    bash: list[str]
    text: str


RESEARCHER: Scene = {
    "when": "Research the toy repo.",
    "bash": ["cat calc.py"],
    "text": "READY calc.py holds add only",
}
TASK = task_prompt("engineer", Fuel.MAX)
# The scripted turns: each call plays the first unplayed entry whose `when`
# is in its system prompt or prompt.
ENGINEER: list[Scene] = [
    # Before the engineer's: the architect's task starts as the engineer's.
    {"when": "End with a GitHub issue", "bash": [], "text": "Hi."},
    {"when": "The breakdown is one task", "bash": [], "text": "Hi."},
    {
        "when": "Fuel: Max\n\nAdd a function",
        "bash": [
            'state init --notes "$PWD/../notes" --flow engineer',
            "state record fuel.set max",
            "state next",
            "state record gather.research",
            "printf 'Research the toy repo.' > ../prompt.md",
            "state next",
            "spawn researcher ../prompt.md",
            "state record plan.done",
            "state sql 'SELECT type FROM events ORDER BY seq'",
            "state override confirm the dry run test starts here",
            "state next",
        ],
        "text": OPTIONS,
    },
    RESEARCHER,
    {
        "when": "Yes, build it",
        "bash": [
            "state override ready the dry run test ends here",
            "state record ready.done https://github.com/dryrun/toy/pull/1",
            "state next",
        ],
        "text": "Done: https://github.com/dryrun/toy/pull/1",
    },
]


def fake_claude(directory: Path, scenario: list[Scene], cost: float) -> Path:
    """A Claude binary that plays the scenario: runs each entry's Bash for
    real, as Claude Code does with CLAUDE_ENV_FILE, prints its stream-json
    and logs the call."""
    script_file = directory / "scenario.json"
    _ = script_file.write_text(json.dumps(scenario))
    played = directory / "played.json"
    _ = played.write_text("[]")
    log = directory / "calls.jsonl"
    fake = directory / "fake-claude"
    _ = fake.write_text(f"""#!{sys.executable}
import json, os, subprocess, sys
from pathlib import Path
argv = sys.argv[1:]
system = Path(argv[argv.index("--append-system-prompt-file") + 1]).read_text()
session = argv[argv.index("--session-id" if "--session-id" in argv else "--resume") + 1]
prompt = sys.stdin.read()
done = json.loads(Path({str(played)!r}).read_text())
scenario = json.loads(Path({str(script_file)!r}).read_text())
number = next(n for n, entry in enumerate(scenario)
              if n not in done and entry["when"] in system + prompt)
Path({str(played)!r}).write_text(json.dumps(done + [number]))
entry = scenario[number]
outputs = []
def emit(event):
    print(json.dumps({{**event, "session_id": session}}), flush=True)
for at, command in enumerate(entry["bash"]):
    ran = subprocess.run(["sh", "-c", '. "$CLAUDE_ENV_FILE"; ' + command],
                         capture_output=True, text=True)
    output = ran.stdout + ran.stderr
    outputs.append(output)
    emit({{"type": "assistant", "message": {{"content": [{{"type": "tool_use",
        "id": f"t{{at}}", "name": "Bash", "input": {{"command": command}}}}]}}}})
    emit({{"type": "user", "message": {{"content": [{{"type": "tool_result",
        "tool_use_id": f"t{{at}}", "content": output, "is_error": ran.returncode != 0}}]}}}})
emit({{"type": "assistant", "message": {{"content": [{{"type": "text", "text": entry["text"]}}]}}}})
emit({{"type": "result", "subtype": "success", "total_cost_usd": {cost},
      "num_turns": len(entry["bash"]) + 1, "duration_ms": 1000, "result": entry["text"]}})
with open({str(log)!r}, "a") as file:
    file.write(json.dumps({{"argv": argv, "system": system, "prompt": prompt,
        "agent": os.environ.get("DRYRUN_AGENT"), "outputs": outputs}}) + "\\n")
""")
    fake.chmod(0o755)
    return fake


def fake_gh(directory: Path) -> Path:
    gh = directory / "gh"
    _ = gh.write_text(f'#!/bin/sh\nexec bash {Path(__file__).parent / "gh.sh"} "$@"\n')
    gh.chmod(0o755)
    return gh


class Call(TypedDict):
    argv: list[str]
    system: str
    prompt: str
    agent: str
    outputs: list[str]


def dry_run(
    tmp_path: Path, scenario: list[Scene], cost: float, *flags: str
) -> tuple[Exit, Path, list[Call]]:
    """Mode `flow` through the fake, with the caller's places under tmp."""
    home = tmp_path / "home"
    (home / ".claude").mkdir(parents=True)
    _ = (home / ".claude" / "settings.json").write_text("{}\n")
    fakes = tmp_path / "fake"
    fakes.mkdir()
    claude = fake_claude(fakes, scenario, cost)
    baseline = tmp_path / "baseline.json"
    environ = {
        "HOME": str(home),
        "PATH": os.environ["PATH"],
        "DRYRUN_STATE_BIN": os.environ["DRYRUN_STATE_BIN"],
        "DRYRUN_FILES": os.environ["DRYRUN_FILES"],
        "DRYRUN_GOLDENS": str(GOLDENS),
        "DRYRUN_GH": str(fake_gh(fakes)),
    }
    exit_code = main([str(baseline), "flow", "--claude", str(claude), *flags], environ)
    log = fakes / "calls.jsonl"
    calls = [cast("Call", json.loads(line)) for line in log.read_text().splitlines()]
    return exit_code, baseline, calls


def test_a_replayed_flow_reaches_done_through_a_spawn_and_a_user_reply(
    tmp_path: Path, capsys: pytest.CaptureFixture[str]
) -> None:
    exit_code, baseline, _ = dry_run(tmp_path, ENGINEER, 0.01, "--update")

    out = capsys.readouterr().out
    assert exit_code is Exit.OK
    assert "flow engineer: reached DONE yes, 3 runs" in out
    assert (
        "STALL flow  engineer  engineer at gather/research  wrong-action"
        "  refused: state record: record plan.done - the plan's path"
    ) in out
    assert "STALL flow  architect  architect at the start  early-stop" in out
    assert "sandbox check: protected set unchanged" in out
    facts = cast(
        "dict[str, list[dict[str, object]]]", json.loads(baseline.read_text())
    )["flow"]
    assert [(fact["case"], fact["reached_done"]) for fact in facts] == [
        ("architect", False),
        ("engineer", True),
        ("10x", False),
    ]


def test_the_lead_is_resumed_in_its_session_with_the_users_reply(
    tmp_path: Path,
) -> None:
    _, _, calls = dry_run(tmp_path, ENGINEER, 0.01)

    first, second = (
        call for call in calls if call["prompt"] in (TASK, "Yes, build it")
    )
    session = first["argv"][first["argv"].index("--session-id") + 1]
    assert second["argv"][second["argv"].index("--resume") + 1] == session
    assert second["prompt"] == "Yes, build it"
    assert all(SPAWN_NOTE in call["system"] for call in calls)
    assert all(
        call["argv"][call["argv"].index("--disallowedTools") + 1] == "Agent"
        for call in calls
    )


def test_a_spawned_worker_runs_from_its_role_with_its_brief_and_hands_back(
    tmp_path: Path,
) -> None:
    _, _, calls = dry_run(tmp_path, ENGINEER, 0.01)

    worker = next(call for call in calls if call["agent"])
    lead = next(call for call in calls if call["prompt"] == TASK)
    assert worker["agent"].split()[1] == "researcher"
    assert "name: researcher" in worker["system"]
    assert worker["prompt"].startswith("Research the toy repo.")
    assert "## research" in worker["prompt"]
    assert "READY calc.py holds add only" in lead["outputs"][6]
    assert "gather/research.handed_back" in lead["outputs"][8]


OVERSPENT: list[Scene] = [
    *ENGINEER[:2],
    {
        "when": "Fuel: Max\n\nAdd a function",
        "bash": [
            "printf 'Research the toy repo.' > ../prompt.md",
            "spawn researcher ../prompt.md",
            "spawn researcher ../prompt.md",
        ],
        "text": OPTIONS,
    },
    RESEARCHER,
]


def test_a_flow_past_its_budget_spawns_no_more_workers_and_stalls(
    tmp_path: Path, capsys: pytest.CaptureFixture[str]
) -> None:
    exit_code, _, calls = dry_run(tmp_path, OVERSPENT, 100.0)

    out = capsys.readouterr().out
    assert exit_code is Exit.OK
    assert len([call for call in calls if call["agent"]]) == 1
    lead = next(call for call in calls if call["prompt"] == TASK)
    assert "flow budget of $10.00 is spent" in lead["outputs"][2]
    assert "STALL flow  engineer  engineer at the start  early-stop  flow budget" in out
    assert "flow engineer: reached DONE no" in out


def test_a_worker_capped_on_turns_stopped_early() -> None:
    assert worker_end(ok(Subtype.MAX_BUDGET), None) == Stall(
        StallClass.EARLY_STOP, "error_max_budget_usd"
    )


def test_a_refused_hand_back_is_a_wrong_action_of_the_worker() -> None:
    assert worker_end(ok(), "hand-back: no token") == Stall(
        StallClass.WRONG_ACTION, "refused hand-back: no token"
    )


def test_a_worker_that_ended_well_has_no_finding() -> None:
    assert worker_end(ok(), None) is None
