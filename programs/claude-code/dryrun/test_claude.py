"""One Claude run: its command and what its stream-json output says. The
fixtures are real Haiku runs: run-success.jsonl cut to the events a reader
meets (no thinking or rate-limit events), run-max-turns.jsonl a run capped at
one turn."""

import sys
from pathlib import Path

from claude import (
    Limits,
    Result,
    RunFailed,
    SessionId,
    Subtype,
    Tool,
    argv,
    events_of,
    last_result,
    run,
    spend,
    total_cost,
    turn_of,
)
from hypothesis import given
from hypothesis import strategies as st

FIXTURES = Path(__file__).parent / "fixtures"
SUCCESS = FIXTURES / "run-success.jsonl"
MAX_TURNS = FIXTURES / "run-max-turns.jsonl"


def test_a_recorded_run_reads_as_its_result() -> None:
    result = last_result(SUCCESS.read_text().splitlines())

    assert result == Result(
        SessionId("fbbc03ae-cb56-42fc-8857-2380ac6a36d4"),
        Subtype.SUCCESS,
        0.0013348599999999998,
        2,
        2987,
        None,
    )


def test_a_run_capped_on_turns_ends_with_max_turns() -> None:
    match last_result(MAX_TURNS.read_text().splitlines()):
        case Result(subtype=subtype):
            assert subtype is Subtype.MAX_TURNS
        case RunFailed(detail):
            raise AssertionError(detail)


def test_a_recorded_stream_reads_as_its_tool_calls_and_final_text() -> None:
    turn = turn_of(events_of(SUCCESS.read_text().splitlines()))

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


def test_output_without_a_result_is_a_failed_run() -> None:
    lines = SUCCESS.read_text().splitlines()[:-1]

    assert isinstance(last_result(lines), RunFailed)


def test_a_result_of_an_unknown_subtype_is_a_failed_run() -> None:
    line = MAX_TURNS.read_text().replace("error_max_turns", "error_new_kind")

    assert isinstance(last_result([line]), RunFailed)


def test_every_run_has_no_agent_tool_capped_turns_and_budget_and_no_bare() -> None:
    command = argv("claude-factory", Limits(3, 0.05), Path("/role.md"), ["--tools", ""])

    assert command[0] == "claude-factory"
    assert pair(command, "--disallowedTools") == "Agent"
    assert pair(command, "--max-turns") == "3"
    assert pair(command, "--max-budget-usd") == "0.05"
    assert pair(command, "--model") == "haiku"
    assert pair(command, "--append-system-prompt-file") == "/role.md"
    assert "--bare" not in command
    assert command[-2:] == ["--tools", ""]


def test_a_non_zero_exit_that_printed_a_result_is_not_a_crash(tmp_path: Path) -> None:
    fake = fake_claude(
        tmp_path, f"print(open({str(MAX_TURNS)!r}).read()); raise SystemExit(1)"
    )

    result = run([sys.executable, str(fake)], "prompt", tmp_path, {}, 30)

    assert isinstance(result, Result)
    assert result.subtype is Subtype.MAX_TURNS


def test_the_prompt_goes_in_on_stdin(tmp_path: Path) -> None:
    fake = fake_claude(
        tmp_path,
        f"import sys; assert sys.stdin.read() == 'the prompt'; print(open({str(SUCCESS)!r}).read())",
    )

    assert isinstance(
        run([sys.executable, str(fake)], "the prompt", tmp_path, {}, 30), Result
    )


def test_a_crash_with_no_result_is_a_failed_run_with_its_stderr(tmp_path: Path) -> None:
    fake = fake_claude(
        tmp_path,
        "import sys; print('Not logged in', file=sys.stderr); raise SystemExit(1)",
    )

    match run([sys.executable, str(fake)], "prompt", tmp_path, {}, 30):
        case RunFailed(detail):
            assert "Not logged in" in detail
        case Result() as result:
            raise AssertionError(result)


def test_a_run_past_its_timeout_is_a_failed_run(tmp_path: Path) -> None:
    fake = fake_claude(tmp_path, "import time; time.sleep(5)")

    assert isinstance(
        run([sys.executable, str(fake)], "prompt", tmp_path, {}, 1), RunFailed
    )


def test_a_resumed_session_counts_by_its_last_result() -> None:
    lead = SessionId("lead")
    worker = SessionId("worker")

    cost = total_cost([result(lead, 0.10), result(worker, 0.05), result(lead, 0.30)])

    assert cost == 0.35


@given(
    st.lists(st.tuples(st.sampled_from(["a", "b", "c"]), st.floats(0, 1)), min_size=1),
    st.floats(0, 1),
)
def test_an_earlier_result_of_a_later_session_never_changes_the_cost(
    runs: list[tuple[str, float]], earlier: float
) -> None:
    results = [result(SessionId(session), cost) for session, cost in runs]
    first = result(results[-1].session_id, earlier)

    assert total_cost([first, *results]) == total_cost(results)


def test_spend_shows_cost_turns_and_minutes_with_each_session_counted_once() -> None:
    lead = SessionId("lead")
    worker = SessionId("worker")
    runs = [
        Result(lead, Subtype.SUCCESS, 0.10, 4, 30_000, None),
        Result(worker, Subtype.SUCCESS, 0.05, 3, 30_000, None),
        Result(lead, Subtype.SUCCESS, 0.30, 9, 60_000, None),
    ]

    assert spend(runs) == "$0.35, 12 turns, 2.0 min"


def result(session: SessionId, cost: float) -> Result:
    return Result(session, Subtype.SUCCESS, cost, 1, 1, None)


def pair(command: list[str], flag: str) -> str:
    return command[command.index(flag) + 1]


def fake_claude(directory: Path, body: str) -> Path:
    script = directory / "fake_claude.py"
    _ = script.write_text(body + "\n")
    return script
