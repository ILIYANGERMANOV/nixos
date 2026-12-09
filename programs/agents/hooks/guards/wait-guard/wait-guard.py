"""beforeTool hook on shell and delegate: deny a foreground shell call that
waits, and a subagent's background spawn.

Reads a neutral event (agent_hook.py) on stdin. A call not sent with
run_in_background whose command sleeps MIN_SLEEP seconds or more in one go,
loops with `until` or `while` around a `sleep`, or follows a file with
`tail -f`, is denied, the hint its reason. A wait counts behind
`bash -c`, `sh -c`, `timeout`, `env`, `nohup`, `command`, `nix develop -c` and an
assignment prefix, unless a `timeout` under MIN_SLEEP bounds it. A `tail -f` sent to the background with
`&` follows beside the call instead of holding it. Only commands count, so
`echo "sleep 30"` and a heredoc body naming one are allowed. Everything else
prints nothing, including any input this script does not understand: the guard
fails open.

A subagent never waits on CI: its caller does. In a subagent, backgrounded or
not, the guard also blocks `gh pr checks --watch`, `gh run watch`, `pr-ci-wait`
(the lead's CI wait), `watch` over
a CI read, a status read (`gh pr checks`, `gh run view`, `gh run list`) in a
`while`, `until` or `for` loop, and a status read the agent already made, in
this command or an earlier one of the event's `history`. One status read stays
allowed, because review agents read CI as evidence. So does a one-shot
`gh pr checks <n>`, a call holding no other status read, an earlier one in the
history or not: a subagent resumed after its caller waited reads the result
once. So does a log read, in a loop too: `gh run view --log` of a finished run
returns the same log, and only the filter after it changes. This guards
accidents, not an adversary: `gh api` goes unseen.

A subagent's background child dies at its hand-back, so a subagent's delegate
call is denied unless its run_in_background is the boolean false: a missing key
runs in the background in an interactive Claude session. The lead's spawn is
always allowed.
"""

import re
import sys
from collections.abc import Callable, Iterable, Iterator
from dataclasses import dataclass
from enum import Enum, auto
from itertools import dropwhile, pairwise

from agent_hook import BeforeTool, Deny, Spawned, Tool, emit_result, parse_event
from bash_commands import Loop, Parsed, Simple, Unparsable, is_tail_follow, parse

MIN_SLEEP = 10
# Past this context an agent hands a long check back: a wait over the 5 minute
# cache costs more in rewrites than a fresh small agent running the check.
CHECK_HANDBACK_AT = int("@checkHandbackTokens@")
HINT = (
    "Blocked: this command waits in the foreground. Run a long command with "
    "run_in_background and wait for its task notification, never polling its "
    "output; to wait for a condition, use the Monitor tool. A subagent's "
    "background task dies at its hand-back, so a subagent runs the long command "
    "in the foreground with timeout 600000. "
    f"Past about {CHECK_HANDBACK_AT // 1000}k context, a check "
    "over about @longCheckMinutes@ minutes is not yours: commit, push and hand back naming it."
)
CI_HINT = (
    "Blocked: a subagent never waits on CI. Hand back now and your caller waits "
    "on the PR. A one-shot `gh pr checks <n>` read is allowed."
)
SPAWN_HINT = (
    "A subagent's background child dies at its hand-back: "
    "re-call with run_in_background: false."
)
# GNU sleep: a number with an optional unit suffix.
DURATION = re.compile(r"(\d+(?:\.\d*)?|\.\d+)([smhd]?)")
UNIT_SECONDS = {"": 1, "s": 1, "m": 60, "h": 3600, "d": 86400}
ASSIGNMENT = re.compile(r"[A-Za-z_]\w*=.*")
SHELLS = {"bash", "sh"}
SHELL_COMMAND_FLAG = re.compile(r"-[a-z]*c[a-z]*")
# gh flags whose value is no operand of a status read. A filter such as `--branch`
# stays out, so its value keeps reads of two branches apart.
GH_VALUE_FLAGS = {
    "-R",
    "--repo",
    "-q",
    "--jq",
    "-t",
    "--template",
    "--json",
    "-L",
    "--limit",
    "-i",
    "--interval",
}
# Parsing an earlier command spawns shfmt, so 500 of them cost seconds on each status
# read. No command without this holds one, but for a `gh` split by a quote or a
# continuation, which stays unseen: this guards accidents, not an adversary.
MAY_READ_CI = re.compile(r"\bgh\b")


def main() -> None:
    try:
        match parse_event(sys.stdin.read()):
            case BeforeTool(
                tool=Tool.SHELL,
                caller=caller,
                input={"command": str(command)} as shell,
                history=history,
            ):
                background = shell.get("run_in_background") is True
                waits = is_wait(command)
                polls = isinstance(caller, Spawned) and polls_ci(command, history)
            case BeforeTool(
                tool=Tool.DELEGATE,
                caller=Spawned(),
                input={"run_in_background": False},
            ):
                return
            case BeforeTool(tool=Tool.DELEGATE, caller=Spawned()):
                print(emit_result(Deny(SPAWN_HINT)))
                return
            case _:
                return
    except Exception:  # noqa: BLE001 - any failure must let the call through
        sys.exit(0)

    match (polls, background, waits):
        case (True, _, _):
            print(emit_result(Deny(CI_HINT)))
        case (False, False, True):
            print(emit_result(Deny(HINT)))
        case _:
            pass


@dataclass(frozen=True)
class Step:
    """A simple command with its wrappers gone, and what repeats it."""

    words: list[str]
    looped: Loop


class CiRead(Enum):
    NONE = auto()
    STATUS = auto()
    LOG = auto()
    WATCH = auto()


def polls_ci(command: str, earlier: Iterable[str]) -> bool:
    """Whether a subagent's command waits on CI. Only a status read reads earlier."""
    steps = parsed(command)
    kinds = [ci_read(step.words) for step in steps]
    looped = any(
        step.looped is not Loop.NONE and kind is CiRead.STATUS
        for step, kind in zip(steps, kinds, strict=True)
    )
    statuses = status_reads(steps)
    if CiRead.WATCH in kinds or looped or len(set(statuses)) < len(statuses):
        return True
    return (
        bool(statuses)
        and not is_one_shot_pr_checks(statuses)
        and any(
            status in statuses
            for earlier_command in earlier
            if MAY_READ_CI.search(earlier_command)
            for status in status_reads(parsed(earlier_command))
        )
    )


def is_one_shot_pr_checks(statuses: list[tuple[str, ...]]) -> bool:
    """A call whose only status read is `gh pr checks`, `--watch` being a watch."""
    match statuses:
        case [("gh", "pr", "checks", *_)]:
            return True
        case _:
            return False


def ci_read(words: list[str]) -> CiRead:
    match words:
        case ["gh", "run", "watch", *_] | ["pr-ci-wait", *_]:
            return CiRead.WATCH
        case ["gh", "pr", "checks", *args]:
            return CiRead.WATCH if any(map(is_watch_flag, args)) else CiRead.STATUS
        case ["gh", "run", "view", *args]:
            logs = any(arg.startswith("--log") for arg in args)
            return CiRead.LOG if logs else CiRead.STATUS
        case ["gh", "run", "list", *_]:
            return CiRead.STATUS
        case ["watch", *args]:
            script = " ".join(args).split()
            read = ci_read(list(dropwhile(lambda word: word != "gh", script)))
            return CiRead.NONE if read is CiRead.NONE else CiRead.WATCH
        case _:
            return CiRead.NONE


def is_watch_flag(arg: str) -> bool:
    """`--watch` in any spelling gh takes (`--watch=true`), but `--watch=false`."""
    return arg.startswith("--watch") and arg != "--watch=false"


def status_reads(steps: list[Step]) -> list[tuple[str, ...]]:
    return [
        status_key(step.words) for step in steps if ci_read(step.words) is CiRead.STATUS
    ]


def status_key(words: list[str]) -> tuple[str, ...]:
    """What a status read asks about: its subcommand and first operand."""
    args = words[3:]
    operands = [
        word
        for before, word in pairwise(["", *args])
        if not word.startswith("-") and before not in GH_VALUE_FLAGS
    ]
    return (*words[:3], *operands[:1])


def parsed(command: str, around: Loop = Loop.NONE) -> list[Step]:
    """A command's simple commands, none for one that does not parse."""
    match parse(command):
        case Parsed(commands):
            return [step for simple in commands for step in steps_of(simple, around)]
        case Unparsable():
            return []


def steps_of(simple: Simple, around: Loop) -> Iterator[Step]:
    """What a simple command runs, under the loop around its script.

    The script of a `bash -c` stands in for the shell, so what it runs counts,
    and `until bash -c ...` is still a loop. A script that does not parse stands
    as the shell itself, so it cannot hide what the commands around it do.
    """
    inner = unwrap(list(simple.words))
    looped = max(around, simple.looped)
    if simple.background and is_tail_follow(inner):
        return
    match shell_script(inner):
        case None:
            yield Step(inner, looped)
        case script:
            yield from parsed(script, looped) or [Step(inner, looped)]


def is_wait(command: str) -> bool:
    steps = parsed(command)
    loops = any(step.looped is Loop.ON_CONDITION for step in steps)
    sleeps = [seconds(s.words[1:]) for s in steps if s.words[:1] == ["sleep"]]
    follows = any(is_tail_follow(step.words) for step in steps)
    return any(s >= MIN_SLEEP for s in sleeps) or (loops and bool(sleeps)) or follows


def unwrap(words: list[str]) -> list[str]:
    """The command a wrapper runs. A timeout under MIN_SLEEP hides no wait."""
    match words:
        case [word, *rest] if ASSIGNMENT.fullmatch(word):
            return unwrap(rest)
        case ["timeout", *rest]:
            match list(dropwhile(lambda arg: arg.startswith("-"), rest)):
                case [limit, *inner] if duration(limit) >= MIN_SLEEP:
                    return unwrap(inner)
                case _:
                    return []
        case ["nix", "develop", *rest]:
            return unwrap(after(lambda arg: arg == "-c", rest))
        case ["env" | "nohup" | "command", *rest]:
            return unwrap(list(dropwhile(lambda arg: arg.startswith("-"), rest)))
        case _:
            return words


def shell_script(words: list[str]) -> str | None:
    match words:
        case [shell, *args] if shell in SHELLS:
            match after(SHELL_COMMAND_FLAG.fullmatch, args):
                case [script, *_]:
                    return script
                case _:
                    return None
        case _:
            return None


def after(is_flag: Callable[[str], object], args: list[str]) -> list[str]:
    """What follows the first flag, nothing without one."""
    return list(dropwhile(lambda arg: not is_flag(arg), args))[1:]


def seconds(args: list[str]) -> float:
    """GNU sleep's total: it sums its operands. An unparsed one counts as 0."""
    return sum(duration(arg) for arg in args)


def duration(arg: str) -> float:
    match DURATION.fullmatch(arg):
        case None:
            return 0
        case found:
            return float(found.group(1)) * UNIT_SECONDS[found.group(2)]


if __name__ == "__main__":
    main()
