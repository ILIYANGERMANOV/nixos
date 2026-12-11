"""The wait guard, on the shell calls of the lead and of its subagents."""

import os
from pathlib import Path
from typing import Literal

import bash_commands
import pytest
from agent_hook import Agent, Caller, JsonObject, Spawned, Tool
from guard_harness import (
    ALLOWED,
    BLOCKED,
    BROKEN_SHFMT,
    FAIL_OPEN_CASES,
    LEAD,
    SUBAGENT,
    BrokenShfmt,
    Case,
    Decision,
    decision,
    guard_cases,
    guard_on,
    guard_on_broken,
    judge,
    reason,
    shell_event,
    tool_event,
)
from hypothesis import given, settings
from hypothesis import strategies as st
from json_strategies import json_values

GUARD = os.environ["WAIT_GUARD"]
SOURCE = Path(os.environ["WAIT_GUARD_SOURCE"])

FOREGROUND_CASES: list[Case[str]] = [
    (BLOCKED, "a long sleep is blocked", "sleep 30"),
    (BLOCKED, "a sleep with a unit is blocked", "sleep 1m"),
    (
        BLOCKED,
        "a long sleep after another command is blocked",
        "nix build && sleep 600; cat log",
    ),
    (
        BLOCKED,
        "an until loop around a sleep is blocked",
        "until [ -f x ]; do sleep 5; done",
    ),
    (
        BLOCKED,
        "a while loop around a sleep is blocked",
        "while pgrep foo; do sleep 2; done",
    ),
    (BLOCKED, "a multi-line poll is blocked", "while true\ndo\n  sleep 1\ndone"),
    (
        BLOCKED,
        "a sleep as a while condition is blocked",
        "while sleep 5; do curl x && break; done",
    ),
    (BLOCKED, "a sleep as an until condition is blocked", "until sleep 3; do :; done"),
    (BLOCKED, "a long sleep as an if condition is blocked", "if sleep 30; then ls; fi"),
    (ALLOWED, "invalid Bash is allowed, whatever it names", "sleep 30 && ("),
    (ALLOWED, "a short sleep is allowed", "sleep 2"),
    (ALLOWED, "a short sleep as an if condition is allowed", "if sleep 2; then ls; fi"),
    (
        ALLOWED,
        "a loop without a sleep is allowed",
        'while read l; do echo "$l"; done < f',
    ),
    (
        ALLOWED,
        "a sleep named in a string is allowed",
        "echo 'sleep 30' && git commit -m 'until done, sleep 60'",
    ),
    (
        ALLOWED,
        "a heredoc body naming a sleep is allowed",
        "cat > s.sh <<'EOF'\nsleep 30\nEOF",
    ),
    (
        BLOCKED,
        "a poll in bash -c is blocked",
        "bash -c 'until [ -f x ]; do sleep 5; done'",
    ),
    (
        BLOCKED,
        "a poll in sh -c is blocked",
        "sh -c 'while pgrep foo; do sleep 2; done'",
    ),
    (BLOCKED, "a long sleep in bash -c is blocked", "bash -c 'sleep 30'"),
    (
        BLOCKED,
        "a poll in bash -lc is blocked",
        "bash -lc 'until [ -f x ]; do sleep 5; done'",
    ),
    (
        BLOCKED,
        "a poll in bash with options before -c is blocked",
        "bash -euo pipefail -c 'until [ -f x ]; do sleep 5; done'",
    ),
    (
        BLOCKED,
        "a poll under timeout is blocked",
        "timeout 590 bash -c 'until [ -f x ]; do sleep 5; done'; cat log",
    ),
    (
        BLOCKED,
        "a poll under nix develop is blocked",
        "nix develop .#ci -c bash -c 'until [ -f x ]; do sleep 5; done'",
    ),
    (
        BLOCKED,
        "a poll under timeout and nix develop is blocked",
        "timeout 600 nix develop -c bash -c 'sleep 30'",
    ),
    (
        BLOCKED,
        "a poll after an assignment is blocked",
        "D=/tmp bash -c 'until [ -f x ]; do sleep 5; done'",
    ),
    (BLOCKED, "a long sleep under timeout is blocked", "timeout 60 sleep 30"),
    (BLOCKED, "a wait after a flake reference is blocked", "nix build .#foo; sleep 30"),
    (
        BLOCKED,
        "a wait after a flake reference in bash -c is blocked",
        "bash -c 'nix build .#foo; sleep 30'",
    ),
    (
        BLOCKED,
        "a double-quoted bash -c keeps its flake reference apart",
        'bash -c "nix build .#foo; sleep 30"',
    ),
    (
        BLOCKED,
        "a nested bash -c keeps its flake reference apart",
        "bash -c \"bash -c 'nix build .#foo; sleep 30'\"",
    ),
    (
        BLOCKED,
        "an until around a bash -c condition is blocked",
        "until bash -c 'test -f x'; do sleep 5; done",
    ),
    (
        BLOCKED,
        "a while around a wrapped condition is blocked",
        "while timeout 60 bash -c 'pgrep foo'; do sleep 2; done",
    ),
    (BLOCKED, "a long sleep under nohup is blocked", "nohup sleep 30"),
    (
        BLOCKED,
        "a poll under env is blocked",
        "env -i A=1 bash -c 'until [ -f x ]; do sleep 5; done'",
    ),
    (BLOCKED, "a long sleep under command is blocked", "command sleep 30"),
    (BLOCKED, "tail -f is blocked", "tail -f build.log"),
    (BLOCKED, "tail -F is blocked", "tail -F build.log"),
    (BLOCKED, "tail --follow is blocked", "tail --follow build.log"),
    (BLOCKED, "tail --follow=name is blocked", "tail --follow=name build.log"),
    (BLOCKED, "tail with -f in a flag cluster is blocked", "tail -fn 20 build.log"),
    (
        BLOCKED,
        "tail -f piped into a filter is blocked",
        "tail -n +1 -f build.log | grep -m1 ^EXIT",
    ),
    (BLOCKED, "tail -f on a pid is blocked", 'tail --pid="$P" -f /dev/null'),
    (
        BLOCKED,
        "tail -f under timeout is blocked",
        "timeout 590 tail -n +1 -f build.log | grep -m1 done",
    ),
    (BLOCKED, "tail -f in bash -c is blocked", "bash -c 'tail -f build.log'"),
    (BLOCKED, "tail -f before && is blocked", "tail -f build.log && just build"),
    (
        BLOCKED,
        "a wait after a backgrounded tail -f is blocked",
        "tail -f build.log & sleep 30",
    ),
    (
        BLOCKED,
        "a bash -c script that does not parse keeps the outer verdict",
        "sleep 30; bash -c 'x('",
    ),
    (
        BLOCKED,
        "a loop of bash -c scripts that do not parse is still a loop",
        "while bash -c 'x('; do bash -c 'y('; done; sleep 2",
    ),
    (ALLOWED, "a bash -c script that does not parse is allowed alone", "bash -c 'x('"),
    (
        ALLOWED,
        "a tail -f sent to the background with & is allowed",
        "tail -f build.log & just build; kill %1",
    ),
    (ALLOWED, "a commented-out wait is allowed", "ls # sleep 30"),
    (ALLOWED, "a one-shot script in bash -c is allowed", "bash -c 'echo hi; ls'"),
    (ALLOWED, "a commented-out wait in bash -c is allowed", "bash -c 'ls # sleep 30'"),
    (
        ALLOWED,
        "a bash -c in a loop without a sleep is allowed",
        "while read l; do bash -c 'echo hi'; done < f",
    ),
    (
        ALLOWED,
        "a short sleep after a bash -c condition is allowed",
        "if bash -c 'true'; then sleep 2; fi",
    ),
    (ALLOWED, "a short sleep in bash -c is allowed", "bash -c 'sleep 2'"),
    (
        ALLOWED,
        "a build under nix develop is allowed",
        "nix develop -c bash -c 'just test'",
    ),
    (ALLOWED, "a command under timeout is allowed", "timeout 600 just test"),
    (ALLOWED, "a short timeout bounds tail -f", "timeout 4 tail -f build.log"),
    (
        ALLOWED,
        "a short timeout bounds a poll",
        "timeout 5 bash -c 'until [ -f x ]; do sleep 1; done'",
    ),
    (ALLOWED, "tail -n is allowed", "tail -n 20 build.log"),
    (ALLOWED, "tail -c is allowed", "tail -c 100 build.log"),
    (ALLOWED, "tail on a file named after the flag is allowed", "tail -n 5 -- f"),
    (ALLOWED, "a plain tail is allowed", "tail build.log"),
    (ALLOWED, "a tail in a pipe is allowed", "just test | tail -20"),
    (
        ALLOWED,
        "a -f on another command is allowed",
        "rm -f build.log; grep -f patterns log",
    ),
    (
        ALLOWED,
        "a wrapper named in a string is allowed",
        "echo \"bash -c 'sleep 30'\" && git commit -m 'tail -f log'",
    ),
    (BLOCKED, "a sleep split by a line continuation is blocked", "sleep \\\n60"),
    (BLOCKED, "a tail -f split by a line continuation is blocked", "tail \\\n-f log"),
    (BLOCKED, "a sleep in backticks is blocked", "echo `sleep 60`"),
    (
        BLOCKED,
        "a sleep in a quoted substitution is blocked",
        'echo "$(cat big; sleep 60)"',
    ),
    (BLOCKED, "a sleep in a process substitution is blocked", "cat <(sleep 60)"),
    (
        BLOCKED,
        "a substitution in an unquoted heredoc body runs, so it is blocked",
        "cat <<EOF\n$(sleep 60)\nEOF",
    ),
    (
        BLOCKED,
        "a comment after a mid-word hash hides no next line",
        "echo a#b # comment\nsleep 12",
    ),
    (BLOCKED, "a sleep in a coproc is blocked", "coproc sleep 60"),
    (
        ALLOWED,
        "a substitution in a quoted heredoc body is text, so it is allowed",
        "cat <<\\EOF\n$(sleep 60)\nEOF",
    ),
    (
        ALLOWED,
        "a short sleep in a for loop is allowed",
        "for i in 1 2; do sleep 1; done",
    ),
    (
        ALLOWED,
        "a short sleep in an arithmetic for loop is allowed",
        "for ((i = 0; i < 2; i++)); do sleep 1; done",
    ),
    (
        ALLOWED,
        "a short sleep in a select loop is allowed",
        "select x in a b; do sleep 1; done",
    ),
]

BACKGROUND_CASES: list[Case[str]] = [
    (ALLOWED, "a backgrounded long sleep is allowed", "sleep 30"),
    (ALLOWED, "a backgrounded poll is allowed", "until [ -f x ]; do sleep 5; done"),
    (ALLOWED, "a backgrounded tail -f is allowed", "tail -f build.log"),
    (
        ALLOWED,
        "a backgrounded bash -c poll is allowed",
        "bash -c 'until [ -f x ]; do sleep 5; done'",
    ),
]

# Who calls: the lead, a subagent that read the checks and a run once already,
# or one that has not.
type Who = Literal["lead", "polled", "fresh"]
# A subagent's wait on CI that needs no `sleep` to be one.
POLL = "for i in 1 2 3; do gh pr checks 7; done"

AGENT_CASES: list[Case[tuple[Who, str, bool]]] = [
    (
        BLOCKED,
        "a repeated read in a substitution is blocked",
        ("fresh", 'a="$(gh pr checks 7)"; b="$(gh pr checks 7)"', False),
    ),
    (
        ALLOWED,
        "a one-shot read of checks read before is allowed",
        ("polled", "gh pr checks 7", False),
    ),
    (
        ALLOWED,
        "a one-shot read with other flags of checks read before is allowed",
        ("polled", "gh pr checks 7 --json state", False),
    ),
    (
        BLOCKED,
        "a second read of the same run is blocked",
        ("polled", "gh run view 12", False),
    ),
    (
        BLOCKED,
        "a second read of the same run with other flags is blocked",
        ("polled", "gh run view 12 --json status", False),
    ),
    (
        BLOCKED,
        "a repeated run read behind a value flag is blocked",
        ("polled", "gh run view --repo o/r 12", False),
    ),
    (
        BLOCKED,
        "a read of checks read before beside another status read is blocked",
        ("polled", "gh pr checks 7; gh run view 13", False),
    ),
    (
        ALLOWED,
        "another run's status is allowed",
        ("polled", "gh run view 13", False),
    ),
    (
        ALLOWED,
        "a repeated command that is not CI is allowed",
        ("polled", "git status", False),
    ),
    (
        BLOCKED,
        "a watch of checks read before is blocked",
        ("polled", "gh pr checks 7 --watch", False),
    ),
    (
        BLOCKED,
        "a watch of checks read before, set to true, is blocked",
        ("polled", "gh pr checks 7 --watch=true", False),
    ),
    (
        ALLOWED,
        "a one-shot read of checks read before, its watch set to false, is allowed",
        ("polled", "gh pr checks 7 --watch=false", False),
    ),
    (
        BLOCKED,
        "a loop over checks read before is blocked",
        ("polled", POLL, False),
    ),
    (
        BLOCKED,
        "a repeated read in one command with other flags is blocked",
        ("fresh", "gh pr checks 7; gh pr checks 7 --json state", False),
    ),
    (
        BLOCKED,
        "a repeated read in one command behind a value flag is blocked",
        ("fresh", "gh pr checks --repo o/r 7; gh pr checks 7", False),
    ),
    (
        ALLOWED,
        "reads of two pull requests behind a value flag are allowed",
        ("fresh", "gh pr checks --repo o/r 7; gh pr checks --repo o/r 8", False),
    ),
    (
        ALLOWED,
        "reads of two pull requests behind a value flag with = are allowed",
        ("fresh", "gh pr checks --repo=o/r 7; gh pr checks --repo=o/r 8", False),
    ),
    (
        ALLOWED,
        "a first read is allowed",
        ("fresh", "gh pr checks 7", False),
    ),
    (
        ALLOWED,
        "a log read is allowed",
        ("fresh", "gh run view 12 --log-failed | rg error", False),
    ),
    (ALLOWED, "a one-shot run status is allowed", ("fresh", "gh run view 12", False)),
    (
        ALLOWED,
        "a status read after a loop is allowed",
        ("fresh", 'for f in a b; do ls "$f"; done; gh pr checks 7', False),
    ),
    (
        ALLOWED,
        "a status read after a loop around bash -c is allowed",
        ("fresh", "until bash -c 'a; b'; do ls; done; gh pr checks 7", False),
    ),
    (
        ALLOWED,
        "watch over something else is allowed",
        ("fresh", "watch -n 30 ls", False),
    ),
    (
        BLOCKED,
        "gh pr checks --watch is blocked",
        ("fresh", "gh pr checks 7 --watch", False),
    ),
    (
        BLOCKED,
        "gh pr checks --watch in the background is blocked",
        ("fresh", "gh pr checks 7 --watch", True),
    ),
    (BLOCKED, "gh run watch is blocked", ("fresh", "gh run watch 12", False)),
    (
        BLOCKED,
        "gh run watch under timeout is blocked",
        ("fresh", "timeout 300 gh run watch 12", False),
    ),
    (
        BLOCKED,
        "gh run watch in nix develop is blocked",
        ("fresh", "nix develop -c bash -c 'gh run watch 12'", False),
    ),
    (
        BLOCKED,
        "a polling loop in the background is blocked",
        ("fresh", "until gh pr checks 7; do sleep 30; done", True),
    ),
    (
        BLOCKED,
        "a for loop over a read is blocked",
        ("fresh", "for i in 1 2 3; do gh run view 12; sleep 30; done", True),
    ),
    (
        BLOCKED,
        "a read after a sleep in a loop body is blocked",
        ("fresh", "while true; do sleep 30; gh pr checks 7; done", True),
    ),
    (
        BLOCKED,
        "a read deep in a for body is blocked",
        ("fresh", "for i in 1 2; do ls; gh pr checks 7; done", False),
    ),
    (
        BLOCKED,
        "a read deep in an until body is blocked",
        ("fresh", "until false; do ls; gh run list; done", True),
    ),
    (
        BLOCKED,
        "a read in a loop in bash -c is blocked",
        ("fresh", "bash -c 'while true; do sleep 30; gh pr checks 7; done'", True),
    ),
    (
        BLOCKED,
        "a read in bash -c in a loop is blocked",
        ("fresh", "while true; do sleep 30; bash -c 'gh pr checks 7'; done", True),
    ),
    (
        BLOCKED,
        "a read after an inner loop of an outer one is blocked",
        ("fresh", "while true; do for i in 1; do ls; done; gh pr checks 7; done", True),
    ),
    (
        ALLOWED,
        "a finite loop over failed logs is allowed",
        (
            "fresh",
            'for r in 12 13; do gh run view "$r" --log-failed | rg error; done',
            False,
        ),
    ),
    (
        ALLOWED,
        "a loop in the background over a log is allowed",
        ("fresh", 'while read r; do gh run view "$r" --log; done < runs', True),
    ),
    (BLOCKED, "watch over a read is blocked", ("fresh", "watch gh pr checks 7", False)),
    (
        BLOCKED,
        "watch with an interval is blocked",
        ("fresh", "watch -n 30 'gh pr checks 7'", False),
    ),
    (
        BLOCKED,
        "watch under timeout in the background is blocked",
        ("fresh", "timeout 300 watch -n 30 gh run list", True),
    ),
    (
        BLOCKED,
        "gh run watch under env is blocked",
        ("fresh", "env A=1 gh run watch 12", False),
    ),
    (
        BLOCKED,
        "gh pr checks --watch under nohup is blocked",
        ("fresh", "nohup gh pr checks 7 --watch", False),
    ),
    (
        BLOCKED,
        "gh run watch under command is blocked",
        ("fresh", "command gh run watch 12", False),
    ),
    (
        BLOCKED,
        "two reads in one command are blocked",
        ("fresh", "gh pr checks 7; sleep 5; gh pr checks 7", False),
    ),
    (
        ALLOWED,
        "reads of two pull requests in one command are allowed",
        ("fresh", "gh pr checks 7; gh pr checks 8", False),
    ),
    (ALLOWED, "the lead may read checks again", ("lead", "gh pr checks 7", False)),
    (
        ALLOWED,
        "the lead may watch in the background",
        ("lead", "gh pr checks 7 --watch", True),
    ),
    (ALLOWED, "the lead may run gh run watch", ("lead", "gh run watch 12", False)),
    (
        BLOCKED,
        "pr-ci-wait is blocked",
        ("fresh", "pr-ci-wait https://github.com/o/r/pull/7", False),
    ),
    (
        BLOCKED,
        "pr-ci-wait in the background is blocked",
        ("fresh", "pr-ci-wait https://github.com/o/r/pull/7", True),
    ),
    (
        ALLOWED,
        "the lead may run pr-ci-wait in the background",
        ("lead", "pr-ci-wait https://github.com/o/r/pull/7", True),
    ),
]


SPAWN_CASES: list[Case[tuple[Caller, bool]]] = [
    (BLOCKED, "a subagent's background spawn is blocked", (SUBAGENT, True)),
    (
        BLOCKED,
        "a background spawn by a subagent with no id is blocked",
        (Spawned(Agent(None, None)), True),
    ),
    (ALLOWED, "a subagent's foreground spawn is allowed", (SUBAGENT, False)),
    (ALLOWED, "the lead's background spawn is allowed", (LEAD, True)),
]


@guard_cases(FOREGROUND_CASES)
def test_foreground_call(want: Decision, given: str) -> None:
    assert decision(judge([GUARD], shell_event(given))) == want


@guard_cases(BACKGROUND_CASES)
def test_background_call(want: Decision, given: str) -> None:
    assert decision(judge([GUARD], shell_event(given, background=True))) == want


@guard_cases(AGENT_CASES)
def test_agent_call(want: Decision, given: tuple[Who, str, bool]) -> None:
    who, command, background = given

    verdict = judge([GUARD], call_by(who, command, background=background))

    assert decision(verdict) == want


@guard_cases(SPAWN_CASES)
def test_spawn(want: Decision, given: tuple[Caller, bool]) -> None:
    caller, background = given

    verdict = judge([GUARD], spawn_event(caller, background=background))

    assert decision(verdict) == want


def test_a_subagent_spawn_with_no_background_key_is_blocked() -> None:
    event = tool_event(Tool.DELEGATE, {"prompt": "brief"}, caller=SUBAGENT)

    assert decision(judge([GUARD], event)) == BLOCKED


def test_a_subagent_spawn_with_the_string_false_is_blocked() -> None:
    event = tool_event(
        Tool.DELEGATE,
        {"prompt": "brief", "run_in_background": "false"},
        caller=SUBAGENT,
    )

    assert decision(judge([GUARD], event)) == BLOCKED


@settings(deadline=None, max_examples=40)  # Each example runs the guard.
@given(
    st.sampled_from([LEAD, SUBAGENT]),
    st.dictionaries(st.just("run_in_background"), json_values, max_size=1),
)
def test_only_a_boolean_false_lets_a_subagent_spawn(
    caller: Caller, background: JsonObject
) -> None:
    """`background` holds the key or is empty, for a call that omits it."""
    allowed = caller == LEAD or background.get("run_in_background") is False

    verdict = judge(
        [GUARD],
        tool_event(Tool.DELEGATE, {"prompt": "brief"} | background, caller=caller),
    )

    assert decision(verdict) == (ALLOWED if allowed else BLOCKED)


def test_a_denied_spawn_says_to_re_call_it_in_the_foreground() -> None:
    told = reason(judge([GUARD], spawn_event(SUBAGENT, background=True)))

    assert told == (
        "A subagent's background child dies at its hand-back: "
        "re-call with run_in_background: false."
    )


def test_each_call_of_a_24_spawn_foreground_batch_is_allowed() -> None:
    """The guard judges each call alone, so a subagent lead's batch of 24
    foreground spawns passes call by call. How many run at once is the
    harness's limit, not the guard's."""
    batch = [
        tool_event(
            Tool.DELEGATE,
            {"prompt": f"brief {n}", "run_in_background": False},
            caller=SUBAGENT,
        )
        for n in range(24)
    ]

    assert [decision(judge([GUARD], event)) for event in batch] == [ALLOWED] * 24


@guard_cases(FAIL_OPEN_CASES)
def test_raw_input(want: Decision, given: str) -> None:
    assert decision(judge([GUARD], given)) == want


@pytest.mark.parametrize(
    "earlier",
    [
        "cd sub && gh run view 12 | tail -5",
        "gh run \\\n  view 12",
        "bash -c 'gh run view 12'",
        'echo "$(gh run view 12)"',
        "nix develop -c gh run view 12",
    ],
)
def test_an_earlier_status_read_counts_among_other_commands(earlier: str) -> None:
    history = ["ls", earlier, "git status"]
    event = shell_event("gh run view 12", caller=SUBAGENT, history=history)

    assert decision(judge([GUARD], event)) == BLOCKED


def test_a_subagent_with_no_id_never_waits_on_ci() -> None:
    event = shell_event("gh pr checks 7 --watch", caller=Spawned(Agent(None, None)))

    assert decision(judge([GUARD], event)) == BLOCKED


def test_a_working_shfmt_blocks_on_the_runner_of_the_broken_ones() -> None:
    argv = guard_on(SOURCE, bash_commands.SHFMT)

    assert decision(judge(argv, shell_event("sleep 30"))) == BLOCKED


@guard_cases(BROKEN_SHFMT)
def test_a_broken_shfmt_allows_a_wait(
    tmp_path: Path, want: Decision, given: BrokenShfmt
) -> None:
    verdict = judge(guard_on_broken(SOURCE, given, tmp_path), shell_event("sleep 30"))

    assert decision(verdict) == want


def test_a_working_shfmt_blocks_a_polling_loop_on_that_runner() -> None:
    argv = guard_on(SOURCE, bash_commands.SHFMT)

    assert decision(judge(argv, call_by("fresh", POLL))) == BLOCKED


@guard_cases(BROKEN_SHFMT)
def test_a_broken_shfmt_allows_a_polling_loop(
    tmp_path: Path, want: Decision, given: BrokenShfmt
) -> None:
    verdict = judge(guard_on_broken(SOURCE, given, tmp_path), call_by("fresh", POLL))

    assert decision(verdict) == want


def test_a_deny_says_to_background_and_when_to_hand_back() -> None:
    told = reason(judge([GUARD], shell_event("sleep 30")))

    assert "run_in_background" in told
    assert "about 60k context" in told


def test_a_polling_loop_says_a_subagent_never_waits_on_ci() -> None:
    told = reason(judge([GUARD], call_by("fresh", POLL)))

    assert "never waits on CI" in told


def call_by(who: Who, command: str, *, background: bool = False) -> str:
    """A shell call by `who`, whose history holds one read of PR 7's checks
    and one of run 12 unless it is `fresh`."""
    read_once = ["gh pr checks 7", "gh run view 12"]
    match who:
        case "lead":
            caller, history = LEAD, read_once
        case "polled":
            caller, history = SUBAGENT, read_once
        case "fresh":
            caller, history = SUBAGENT, []
    return shell_event(command, background=background, caller=caller, history=history)


def spawn_event(caller: Caller, *, background: bool) -> str:
    """A delegate call by `caller`."""
    tool_input: JsonObject = {"prompt": "brief", "run_in_background": background}
    return tool_event(Tool.DELEGATE, tool_input, caller=caller)
