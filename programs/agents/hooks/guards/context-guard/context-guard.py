"""afterTool hook on every tool: tell an agent its context is past the budget.

Reads a neutral event (agent_hook.py) on stdin, whose `context` holds the
tokens the newest model call sent and those of the last earlier call that ran a
tool, the last the hook saw. So it needs no state, loses no crossing on a
text-only reply, and speaks only when the context crosses a line: once at the
warn limit, at the stop limit, then every STOP_STEP past it. The limits depend
on who calls: the top-level session (`main`), an agent by its role, or `other`
for any role the table does not name. They come from hooks/context.json, which
the kernel's `state-hook context` reads too; AGENT_CONTEXT_LIMITS names another
file of that shape at run time, such as a test-sized one for a probe. With no
earlier call the newest one counts as a crossing. Calls sent together share a
message and may each repeat the notice. The hook only talks: blocking tools
here would also block the commit and the push the notice asks for. Everything
else, including any input this script does not understand, an event with no
context or a limits file that does not read, prints nothing: the guard fails
open.
"""

import os
import sys
from pathlib import Path
from typing import NamedTuple

from agent_hook import (
    AfterTool,
    Agent,
    Caller,
    ContextSize,
    Json,
    Note,
    Role,
    Root,
    Spawned,
    emit_result,
    parse_event,
    parse_json,
)

# hooks/context.json, substituted at build. The kernel's wrapper names the same
# file as AGENT_CONTEXT_LIMITS's default, so both read one table.
LIMITS_FILE = "@context@"
LIMITS_ENV = "AGENT_CONTEXT_LIMITS"
STOP_STEP = 10_000
WARN = (
    "Context {size}k, budget {stop}k: stop there. Until then, never run a check "
    "over about @longCheckMinutes@ minutes yourself: commit, push and hand back naming it."
)
HAND_BACK = (
    "Context {size}k, over the {stop}k budget: stop now. Commit, push, hand back "
    "a short note (files, decisions, what remains, how to verify); a fresh agent "
    "continues."
)
# A `state` run's lead hands over through the kernel, which keeps what a fresh
# agent needs and refuses a packet that lacks it, one fix line per item. From
# its warn limit the run is in handover mode: the kernel refuses any spawn but a
# researcher's or one recorded before the drain, and any context handover while
# agents are at work. `state next` states that rule, so this text points to it.
# It holds no braces: the texts it joins are format strings.
HANDOVER = (
    "enter handover mode: follow the drain line `state next` prints, let the "
    "agents at work hand back and record them, "
    '`state note --topic <t> --tier core|useful|archive "<text>"` for what '
    'matters, then `state handover --reason context --summary "<s>" '
    '--next "<step>"`; refused, run each `fix:` line, then rerun it if no fix line did'
)
# A lead's openings: it hands over at its warn limit, so its stop is a hard
# stop, never a budget. "Budget" is a worker's word.
LEAD_WARN_OPENING = "Context {size}k: hand over now, the hard stop is {stop}k."
LEAD_STOP_OPENING = "Context {size}k, past the {stop}k hard stop: hand over now"
# The engineer role leads a child `state` run: its caller resumes it. Its
# handover mode starts at its warn limit, as the kernel's does.
ENGINEER_WARN = (
    LEAD_WARN_OPENING
    + " Commit, push, "
    + HANDOVER
    + ", then hand back; a fresh agent continues."
)
ENGINEER_HAND_BACK = (
    LEAD_STOP_OPENING
    + ". Commit, push, "
    + HANDOVER
    + ", then hand back; a fresh agent continues."
)
# The top-level agent has no caller to hand back to. The hook knows no role or
# run, so the texts cover a `state` lead and any other session. A `state` lead
# self-resumes: from its warn limit it hands over, a successor session takes
# the run on, and this one ends. Its handover may run past the warn limit; the
# stop far beyond is no dead stop either, it repeats the handover and the
# relay. Without a successor the user resumes it by hand. A session with no
# run prepares at the warn limit and stops at the stop limit.
SUCCESSOR = (
    "A successor session then takes the run on by itself: end this session as "
    "`state next` says, its line starts the successor. If none starts, tell the "
    "user to run `/<role> resume <run>` in a fresh session."
)
LEAD_WARN = (
    LEAD_WARN_OPENING
    + " Commit and push. Leading a `state` run: "
    + HANDOVER
    + ". "
    + SUCCESSOR
    + (
        " Else note what remains in your notes dir: stop at {stop}k. Never run "
        "a check over about 4 minutes yourself now."
    )
)
RESUME = (
    LEAD_STOP_OPENING
    + ", never stop dead. Commit and push. Leading a `state` run: "
    + HANDOVER
    + ", unless it is recorded. "
    + SUCCESSOR
    + (
        " Else write a short note (files, decisions, what remains, how to verify) "
        "to your notes dir and tell the user how to resume in a fresh session."
    )
)


class Limits(NamedTuple):
    """Context sizes in tokens: warn once at `warn`, stop at `stop`."""

    warn: int
    stop: int


class Table(NamedTuple):
    """hooks/context.json: the main session's limits, a role's own, any other role's."""

    main: Limits
    roles: dict[Role, Limits]
    other: Limits


class Texts(NamedTuple):
    """What a caller is told at its warn limit and past its stop limit."""

    warn: str
    stop: str


LEAD_TEXTS = Texts(warn=LEAD_WARN, stop=RESUME)
ROLE_TEXTS = {Role("engineer"): Texts(warn=ENGINEER_WARN, stop=ENGINEER_HAND_BACK)}
OTHER_TEXTS = Texts(warn=WARN, stop=HAND_BACK)


def main() -> None:
    try:
        event = parse_event(sys.stdin.read())
        table = read_table(Path(os.environ.get(LIMITS_ENV, LIMITS_FILE)))
    except Exception:  # noqa: BLE001 - any failure must let the call through
        sys.exit(0)

    match event:
        case AfterTool(
            caller=who, context=ContextSize(tokens=current, previous=previous)
        ):
            limit, texts = caller(table, who)
            message = notice(previous or 0, current, limit, texts)
        case _:
            message = None
    if message is not None:
        print(emit_result(Note(message)))


def read_table(path: Path) -> Table:
    """The limits file; one that does not read raises."""
    match parse_json(path.read_text()):
        case {"main": lead, "roles": dict() as roles, "other": other}:
            return Table(
                main=limits_of(lead),
                roles={Role(role): limits_of(own) for role, own in roles.items()},
                other=limits_of(other),
            )
        case _:
            raise ValueError(f"{path}: not a context limits table")


def limits_of(value: Json) -> Limits:
    match value:
        case {"warn": int(warn), "stop": int(stop)}:
            return Limits(warn=warn, stop=stop)
        case _:
            raise ValueError(f"not a warn and stop limit: {value!r}")


def caller(table: Table, who: Caller) -> tuple[Limits, Texts]:
    """The caller's limits and texts: the lead's whatever role it was started
    as, and a role-less agent gets `other`."""
    match who:
        case Root():
            return table.main, LEAD_TEXTS
        case Spawned(agent=Agent(role=role)) if role:
            return table.roles.get(role, table.other), ROLE_TEXTS.get(role, OTHER_TEXTS)
        case Spawned():
            return table.other, OTHER_TEXTS


def notice(previous: int, current: int, limit: Limits, texts: Texts) -> str | None:
    """What to say when the context moved from previous to current."""
    before, after = band(previous, limit), band(current, limit)
    match (before < after, after):
        case (False, _):
            return None
        case (True, 1):
            template = texts.warn
        case _:
            template = texts.stop
    return template.format(size=current // 1000, stop=limit.stop // 1000)


def band(size: int, limit: Limits) -> int:
    """0 under budget, 1 warned, 2 and up one per STOP_STEP past stop."""
    if size < limit.warn:
        return 0
    if size < limit.stop:
        return 1
    return 2 + (size - limit.stop) // STOP_STEP


if __name__ == "__main__":
    main()
