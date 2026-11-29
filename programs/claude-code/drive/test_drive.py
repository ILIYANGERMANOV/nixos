"""The driver against a scripted fake Claude Code and the real `state` (#473).

Run as a program, this file is that fake: it answers the n-th line the driver
sends with the n-th reply of its script, then closes its output, as Claude Code
does when it ends, and records every line it got until the driver closes its
input. So the record holds all the driver sent, and nothing races.
"""

import json
import os
import subprocess
import sys
from dataclasses import dataclass
from pathlib import Path
from typing import cast

import pytest

# What `json.loads` can return, spelled out because typeshed says Any.
type Json = None | bool | int | float | str | list[Json] | dict[str, Json]

DRIVE = Path(__file__).with_name("drive.py")
STATE = Path(os.environ["STATE"])
SESSION = "6c2fd12a-89f5-4434-9ea5-77f0bd2ac176"
CLEARED = "f6ebed4d-7c5a-490b-851a-628459c43a4d"


def rc_answer(subtype: str) -> Json:
    answer: dict[str, Json] = (
        {"response": {"session_url": "https://claude.ai/code/session_x"}}
        if subtype == "success"
        else {"error": "Remote Control cannot be enabled from inside a remote session"}
    )
    return {
        "type": "control_response",
        "response": {"subtype": subtype, "request_id": "drive-remote-control"} | answer,
    }


def result(session: str, turns: int) -> Json:
    return {
        "type": "result",
        "subtype": "success",
        "is_error": False,
        "num_turns": turns,
        "session_id": session,
    }


RC_ON = [rc_answer("success")]
TURN = [result(SESSION, 1)]
# What Claude Code prints for `/clear`, as probed: the reset, the new
# session's init, then a result with no turns.
CLEARED_REPLY: list[Json] = [
    {"type": "conversation_reset", "trigger": "clear", "session_id": SESSION},
    {"type": "system", "subtype": "init", "session_id": CLEARED},
    result(CLEARED, 0),
]


@pytest.fixture
def run(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> Path:
    """A worktree with a fresh run, in a run store of its own: the worktree."""
    monkeypatch.setenv("XDG_STATE_HOME", str(tmp_path / "state-home"))
    monkeypatch.setenv("PATH", f"{STATE.parent}{os.pathsep}{os.environ['PATH']}")
    work = tmp_path / "work"
    work.mkdir()
    _ = subprocess.run(["git", "init", "-q"], cwd=work, check=True)
    _ = subprocess.run(
        [
            "git",
            "-c",
            "user.name=t",
            "-c",
            "user.email=t@t",
            "commit",
            "-q",
            "--allow-empty",
            "-m",
            "i",
        ],
        cwd=work,
        check=True,
    )
    _ = state(work, "init", "--notes", f"{tmp_path}/notes/")
    return work


def test_after_a_handover_past_the_warning_it_clears_then_sends_the_resume_prompt(
    run: Path,
) -> None:
    warned(run)
    handed_over(run)

    ran, got = driven(run, [RC_ON, TURN, CLEARED_REPLY, []], "go")

    assert (ran.returncode, contents(got)) == (
        0,
        [
            "go",
            "/clear",
            f"Resume run {run_id(run)}: run `state resume`, then `state next`.",
        ],
    )


def test_past_the_warning_with_no_handover_it_nudges_once_then_clears(
    run: Path,
) -> None:
    warned(run)

    _, got = driven(run, [RC_ON, TURN, TURN, []], "go")

    sent = contents(got)
    assert (len(sent), sent[1].startswith("Context is past its warning"), sent[2]) == (
        3,
        True,
        "/clear",
    )


def test_a_result_with_no_turns_relays_nothing(run: Path) -> None:
    warned(run)
    handed_over(run)

    _, got = driven(run, [RC_ON, [result(SESSION, 0)]], "go")

    assert contents(got) == ["go"]


def test_before_the_warning_a_turn_end_sends_nothing(run: Path) -> None:
    _, got = driven(run, [RC_ON, TURN], "go")

    assert contents(got) == ["go"]


def test_with_no_prompt_it_waits_and_relays_the_phones_turns(run: Path) -> None:
    warned(run)

    _, got = driven(run, [[*RC_ON, *TURN], []], None)

    assert [content[:27] for content in contents(got)] == [
        "Context is past its warning"
    ]


def test_it_turns_remote_control_on_under_the_name_in_a_driven_session(
    run: Path,
) -> None:
    _, got = driven(run, [RC_ON], None, "fix-login")

    assert (got.env, got.received[0]) == (
        "1",
        {
            "type": "control_request",
            "request_id": "drive-remote-control",
            "request": {
                "subtype": "remote_control",
                "enabled": True,
                "name": "fix-login",
            },
        },
    )


def test_a_refused_remote_control_fails_loudly_and_sends_no_prompt(run: Path) -> None:
    ran, got = driven(run, [[rc_answer("error")]], "go")

    assert (ran.returncode, "cannot be enabled" in ran.stderr, contents(got)) == (
        1,
        True,
        [],
    )


@dataclass(frozen=True)
class Got:
    """What the fake got: its KATEGORY_DRIVEN and each line the driver sent."""

    env: str | None
    received: list[Json]


def driven(
    work: Path, replies: list[list[Json]], prompt: str | None, name: str | None = None
) -> tuple[subprocess.CompletedProcess[str], Got]:
    """The driver run against the fake, and what the fake got."""
    script, record = work.parent / "replies.json", work.parent / "record.json"
    _ = script.write_text(json.dumps(replies))
    claude = work.parent / "claude"
    _ = claude.write_text(
        f'#!/bin/sh\nexec "{sys.executable}" "{__file__}" "{script}" "{record}"\n'
    )
    claude.chmod(0o755)
    ran = subprocess.run(
        [
            sys.executable,
            str(DRIVE),
            str(claude),
            *(["--name", name] if name else []),
            *([prompt] if prompt else []),
        ],
        cwd=work,
        capture_output=True,
        text=True,
        timeout=20,
        check=False,
    )
    recorded = cast("dict[str, Json]", json.loads(record.read_text()))
    return ran, Got(
        env=cast("str | None", recorded["env"]),
        received=cast("list[Json]", recorded["received"]),
    )


def contents(got: Got) -> list[str]:
    """The user messages the fake got, in order."""
    return [
        content
        for line in got.received
        if isinstance(line, dict)
        and isinstance(message := line.get("message"), dict)
        and isinstance(content := message.get("content"), str)
    ]


def warned(work: Path) -> None:
    """The main session's context past its warning, as the warn hook records it."""
    _ = subprocess.run(
        ["state-hook", "warn"],
        cwd=work,
        input=json.dumps(
            {
                "session": SESSION,
                "cwd": str(work),
                "agent": None,
                "harness": "claude-code",
                "transcript_path": str(work / "transcript.jsonl"),
                "event": "afterTool",
                "tool": "read",
                "call": None,
                "input": {"file_path": str(work / "a")},
                "output": "a",
                "context": {"tokens": 10_000_000, "previous": None},
            }
        ),
        text=True,
        check=True,
        capture_output=True,
    )


def handed_over(work: Path) -> None:
    _ = state(
        work,
        "handover",
        "--reason",
        "context",
        "--summary",
        "half done",
        "--next",
        "the rest",
    )


def run_id(work: Path) -> str:
    return state(work, "show").split()[1]


def state(work: Path, *args: str) -> str:
    return subprocess.run(
        ["state", *args], cwd=work, capture_output=True, text=True, check=True
    ).stdout


def fake_claude(script: Path, record: Path) -> None:
    replies = cast("list[list[Json]]", json.loads(script.read_text()))
    received: list[Json] = []
    for reply in replies:
        line = sys.stdin.readline()
        if not line:
            break
        received.append(cast("Json", json.loads(line)))
        for event in reply:
            print(json.dumps(event), flush=True)
    # sys.stdout does not own its descriptor: closing it would keep the pipe open.
    os.close(sys.stdout.fileno())
    received.extend(cast("Json", json.loads(line)) for line in sys.stdin)
    _ = record.write_text(
        json.dumps({"env": os.environ.get("KATEGORY_DRIVEN"), "received": received})
    )


if __name__ == "__main__":
    fake_claude(Path(sys.argv[1]), Path(sys.argv[2]))
