"""The context guard: what it tells an agent after a call, from the event's context.

How a backend reads the context from its transcript is the backend's test.
"""

import json
import os
from pathlib import Path

from agent_hook import Agent, AgentId, Caller, ContextSize, Note, Role, Root, Spawned
from guard_harness import LEAD, SUBAGENT, Case, after_tool_event, guard_cases, observe

GUARD = os.environ["CONTEXT_GUARD"]

ENGINEER = Spawned(Agent(AgentId("e1"), Role("engineer")))
NO_ROLE = Spawned(Agent(AgentId("n1"), None))
WARNED = ContextSize(300_600, 298_600)
STOPPED = ContextSize(600_600, 598_600)

# Want: what the notice holds. Given: the caller, the context before and after.
NOTICE_CASES: list[Case[tuple[Caller, ContextSize], str]] = [
    ("Context 300k", "the lead warns at 300k", (LEAD, WARNED)),
    (
        "Context 300k",
        "a lead started as a role keeps the lead's limits",
        (Root(Role("engineer")), WARNED),
    ),
    ("past the 600k hard stop", "the lead's hard stop is 600k", (LEAD, STOPPED)),
    (
        "enter handover mode: follow the drain line `state next` prints",
        "the lead's warning enters handover mode",
        (LEAD, WARNED),
    ),
    (
        "A successor session then takes the run on by itself",
        "the lead's warning names the successor session that self-resumes the run",
        (LEAD, WARNED),
    ),
    (
        "`state handover --reason context",
        "the lead's warning hands a `state` run over through the kernel",
        (LEAD, WARNED),
    ),
    (
        "run each `fix:` line, then rerun it if no fix line did",
        "the lead's warning fills what a refused handover lacks",
        (LEAD, WARNED),
    ),
    (
        "Else note what remains in your notes dir: stop at 600k",
        "the lead's warning still serves a session with no `state` run",
        (LEAD, WARNED),
    ),
    (
        "never stop dead",
        "the lead's hard stop is no dead stop",
        (LEAD, STOPPED),
    ),
    (
        "`state next` says, its line starts the successor",
        "the lead's hard stop names the relay to the successor",
        (LEAD, STOPPED),
    ),
    (
        "If none starts, tell the user to run `/<role> resume <run>` in a fresh session",
        "the lead's hard stop has the user resume its run when no successor starts",
        (LEAD, STOPPED),
    ),
    (
        "Else write a short note",
        "the lead's hard stop still serves a session with no `state` run",
        (LEAD, STOPPED),
    ),
    (
        "hand over now",
        "another 10k past the hard stop says hand over again",
        (LEAD, ContextSize(610_600, 608_600)),
    ),
    (
        "Context 300k",
        "a first call past the line warns",
        (LEAD, ContextSize(300_600, None)),
    ),
    (
        "Context 260k",
        "an engineer warns at 260k",
        (ENGINEER, ContextSize(260_600, 258_600)),
    ),
    (
        "over the 350k",
        "an engineer stops at 350k",
        (ENGINEER, ContextSize(350_600, 348_600)),
    ),
    (
        "hand back",
        "an engineer's stop says hand back",
        (ENGINEER, ContextSize(350_600, 348_600)),
    ),
    (
        "`state handover --reason context",
        "an engineer's stop hands its run over before it hands back",
        (ENGINEER, ContextSize(350_600, 348_600)),
    ),
    (
        "enter handover mode",
        "an engineer's stop enters handover mode",
        (ENGINEER, ContextSize(350_600, 348_600)),
    ),
    (
        "enter handover mode",
        "an engineer's warning enters handover mode",
        (ENGINEER, ContextSize(260_600, 258_600)),
    ),
    (
        "commit, push and hand back naming it",
        "any other role's warning names its long checks",
        (SUBAGENT, ContextSize(220_600, 218_600)),
    ),
    (
        "hand back a short note",
        "any other role's stop hands back a note",
        (SUBAGENT, ContextSize(300_600, 298_600)),
    ),
    (
        "Context 220k",
        "any other role warns at 220k",
        (SUBAGENT, ContextSize(220_600, 218_600)),
    ),
    (
        "over the 300k",
        "any other role stops at 300k",
        (SUBAGENT, ContextSize(300_600, 298_600)),
    ),
    (
        "Context 220k",
        "an agent naming no role warns at 220k",
        (NO_ROLE, ContextSize(220_600, 218_600)),
    ),
    (
        "over the 300k",
        "an agent naming no role stops at 300k",
        (NO_ROLE, ContextSize(300_600, 298_600)),
    ),
]

SILENT = Note()
SILENT_CASES: list[Case[tuple[Caller, ContextSize | None], Note]] = [
    (SILENT, "under the budget it says nothing", (LEAD, ContextSize(2_000, 1_000))),
    (SILENT, "the 60k check line stays silent", (LEAD, ContextSize(60_000, 58_000))),
    (
        SILENT,
        "the lead crossing a worker's 220k says nothing",
        (LEAD, ContextSize(220_600, 218_600)),
    ),
    (
        SILENT,
        "an engineer crossing a worker's 220k says nothing",
        (ENGINEER, ContextSize(220_600, 218_600)),
    ),
    (
        SILENT,
        "staying past the warning says nothing",
        (SUBAGENT, ContextSize(221_000, 220_000)),
    ),
    (
        SILENT,
        "staying past the budget says nothing",
        (SUBAGENT, ContextSize(301_000, 300_000)),
    ),
    (
        SILENT,
        "a compacted context says nothing",
        (SUBAGENT, ContextSize(90_000, 310_000)),
    ),
    (
        SILENT,
        "the lead crossing its old 400k stop says nothing",
        (LEAD, ContextSize(400_600, 398_600)),
    ),
    (SILENT, "an unknown context says nothing", (LEAD, None)),
]


@guard_cases(NOTICE_CASES)
def test_notice(want: str, given: tuple[Caller, ContextSize]) -> None:
    agent, context = given
    match observe([GUARD], after_tool_event(context, agent)):
        case Note(context=str(told)):
            assert want in told
        case silent:
            raise AssertionError(f"no notice: {silent}")


@guard_cases(SILENT_CASES)
def test_silence(want: Note, given: tuple[Caller, ContextSize | None]) -> None:
    agent, context = given
    assert observe([GUARD], after_tool_event(context, agent)) == want


def test_malformed_input_says_nothing() -> None:
    assert observe([GUARD], "not json") == SILENT


TEST_SIZED = {
    "main": {"warn": 10_000, "stop": 20_000},
    "roles": {},
    "other": {"warn": 5_000, "stop": 8_000},
}


def write_test_sized(directory: Path) -> Path:
    """A test-sized limits file, as a probe writes one."""
    limits = directory / "context.json"
    _ = limits.write_text(json.dumps(TEST_SIZED))
    return limits


def overridden(path: Path) -> dict[str, str]:
    return {**os.environ, "AGENT_CONTEXT_LIMITS": str(path)}


def test_override_sets_the_limits(tmp_path: Path) -> None:
    limits = write_test_sized(tmp_path)
    event = after_tool_event(ContextSize(10_600, 9_000), LEAD)
    match observe([GUARD], event, overridden(limits)):
        case Note(context=str(told)):
            assert "Context 10k: hand over now, the hard stop is 20k" in told
        case silent:
            raise AssertionError(f"no notice: {silent}")


def test_override_drops_a_role_it_does_not_name_to_other(tmp_path: Path) -> None:
    limits = write_test_sized(tmp_path)
    event = after_tool_event(ContextSize(8_600, 7_000), ENGINEER)
    match observe([GUARD], event, overridden(limits)):
        case Note(context=str(told)):
            assert "over the 8k budget" in told
        case silent:
            raise AssertionError(f"no notice: {silent}")


def test_unreadable_override_says_nothing(tmp_path: Path) -> None:
    # Past the lead's default warn limit: falling back to the defaults would warn.
    event = after_tool_event(WARNED, LEAD)
    assert observe([GUARD], event, overridden(tmp_path / "missing.json")) == SILENT
