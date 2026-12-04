"""One headless Claude run as the dry run makes it: the command, and what its
stream-json output says happened - the session, how it ended, its cost and
turns. Every run is Haiku at low effort, with no Agent tool and capped turns
and budget, and never `--bare`, which has no OAuth login."""

import json
import math
import subprocess
from collections.abc import Iterable, Mapping, Sequence
from dataclasses import dataclass
from enum import StrEnum
from pathlib import Path
from typing import NewType, cast

SessionId = NewType("SessionId", str)


@dataclass(frozen=True)
class Limits:
    max_turns: int
    max_budget_usd: float


class Subtype(StrEnum):
    """How a run ended, as Claude's result event names it."""

    SUCCESS = "success"
    MAX_TURNS = "error_max_turns"
    MAX_BUDGET = "error_max_budget_usd"
    DURING_EXECUTION = "error_during_execution"


@dataclass(frozen=True)
class Result:
    """A run's last result event, under Claude's own field names.
    `structured_output` is the JSON a `--json-schema` run answers with: None
    for a run without a schema or one that ended before answering."""

    session_id: SessionId
    subtype: Subtype
    total_cost_usd: float
    num_turns: int
    duration_ms: int
    structured_output: object


@dataclass(frozen=True)
class RunFailed:
    """The run printed no result: it crashed, timed out or was not Claude."""

    detail: str


def argv(
    binary: str, limits: Limits, system_prompt: Path, extra: Sequence[str]
) -> list[str]:
    """The command for one run. The prompt goes on stdin: `--disallowedTools`
    and `--tools` take a list, which would swallow a prompt after them."""
    return [
        binary,
        "-p",
        "--model",
        "haiku",
        "--effort",
        "low",
        "--permission-mode",
        "auto",
        # Only the project's settings: the user's hooks, skills and agents stay
        # off, so no installed hook writes the real store.
        "--setting-sources",
        "project",
        "--strict-mcp-config",
        "--disallowedTools",
        "Agent",
        "--max-turns",
        str(limits.max_turns),
        "--max-budget-usd",
        str(limits.max_budget_usd),
        "--output-format",
        "stream-json",
        "--verbose",
        "--append-system-prompt-file",
        str(system_prompt),
        *extra,
    ]


@dataclass(frozen=True)
class Output:
    """What a run printed: its stream-json lines, exit code and stderr."""

    lines: tuple[str, ...]
    returncode: int
    stderr: str


def run(
    command: list[str], prompt: str, cwd: Path, env: Mapping[str, str], timeout: int
) -> Result | RunFailed:
    """Runs one Claude call, to its result."""
    match call(command, prompt, cwd, env, timeout):
        case RunFailed() as failed:
            return failed
        case Output() as output:
            return result_of(output)


def call(
    command: list[str], prompt: str, cwd: Path, env: Mapping[str, str], timeout: int
) -> Output | RunFailed:
    """Runs one Claude call, keeping all it printed."""
    try:
        done = subprocess.run(
            command,
            input=prompt,
            cwd=cwd,
            env=dict(env),
            capture_output=True,
            text=True,
            timeout=timeout,
            check=False,
        )
    except subprocess.TimeoutExpired:
        return RunFailed(f"no result within {timeout}s")
    return Output(tuple(done.stdout.splitlines()), done.returncode, done.stderr)


def result_of(output: Output) -> Result | RunFailed:
    """A non-zero exit that printed a result is a run that ended early, not a
    crash."""
    match last_result(output.lines):
        case Result() as result:
            return result
        case RunFailed(detail):
            return RunFailed(
                f"exit {output.returncode}: {detail}: {tail(output.stderr)}"
            )


def last_result(lines: Iterable[str]) -> Result | RunFailed:
    """The last result event of a stream-json output."""
    results = [event for event in events_of(lines) if event.get("type") == "result"]
    return parse_result(results[-1]) if results else RunFailed("no result event")


def events_of(lines: Iterable[str]) -> list[dict[str, object]]:
    return [cast("dict[str, object]", json.loads(line)) for line in lines if line]


def parse_result(event: Mapping[str, object]) -> Result | RunFailed:
    match event:
        case {
            "session_id": str(session),
            "subtype": str(subtype),
            "total_cost_usd": int() | float() as cost,
            "num_turns": int(turns),
            "duration_ms": int(duration),
        } if subtype in Subtype:
            return Result(
                SessionId(session),
                Subtype(subtype),
                float(cost),
                turns,
                duration,
                event.get("structured_output"),
            )
        case _:
            return RunFailed(f"unknown result event: {tail(json.dumps(event))}")


def ending(ended: Result | RunFailed) -> Subtype | RunFailed:
    match ended:
        case Result(subtype=subtype):
            return subtype
        case RunFailed() as failed:
            return failed


def run_facts(result: Result) -> dict[str, object]:
    """A run's cost and length, under Claude's own field names."""
    return {
        "subtype": str(result.subtype),
        "total_cost_usd": result.total_cost_usd,
        "num_turns": result.num_turns,
        "duration_ms": result.duration_ms,
    }


def spend(results: Sequence[Result]) -> str:
    """What a set of runs cost, in dollars and minutes."""
    minutes = math.fsum(result.duration_ms for result in results) / 60_000
    return f"${total_cost(results):.2f}, {minutes:.1f} min"


def total_cost(results: Iterable[Result]) -> float:
    """What a set of runs cost. A resumed session's result already counts its
    earlier turns, so each session counts by its last result alone."""
    last = {result.session_id: result.total_cost_usd for result in results}
    return math.fsum(last.values())


def tail(text: str) -> str:
    return text.strip()[-500:]
