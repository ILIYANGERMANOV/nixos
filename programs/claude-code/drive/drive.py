"""Hosts one Claude Code session on Remote Control and clears it in place (#473).

`drive.py <claude> [--name <n>] [<prompt>]` starts `<claude>` in stream-json,
turns Remote Control on under that name, and sends the prompt, if any; else the
phone sends the first message. At each real turn's end it runs `state relay`
and does what it prints: nothing, a nudge, or `/clear` then the prompt the next
generation starts from.

Claude Code's stream-json format lives here and nowhere else; the decision is
the kernel's (`State.Protocol.Relay`). The driver keeps no state of its own.
"""

import argparse
import json
import os
import subprocess
import sys
from collections.abc import Iterator
from dataclasses import dataclass
from typing import IO, cast

# What `json.loads` can return, spelled out because typeshed says Any.
type Json = None | bool | int | float | str | list[Json] | dict[str, Json]

STREAM_JSON = [
    "-p",
    "--input-format",
    "stream-json",
    "--output-format",
    "stream-json",
    "--verbose",
]
REMOTE_CONTROL_ID = "drive-remote-control"


@dataclass(frozen=True)
class TurnEnded:
    """A turn that reached the model ended: `/clear`'s own result has no turns."""

    session: str


@dataclass(frozen=True)
class Reset:
    """The conversation was cleared."""


@dataclass(frozen=True)
class ControlDone:
    request_id: str
    response: Json


@dataclass(frozen=True)
class ControlFailed:
    request_id: str
    error: str


@dataclass(frozen=True)
class Other:
    """A line the driver does not act on."""


type Event = TurnEnded | Reset | ControlDone | ControlFailed | Other


@dataclass(frozen=True)
class Idle:
    pass


@dataclass(frozen=True)
class Nudge:
    text: str


@dataclass(frozen=True)
class Clear:
    prompt: str


@dataclass(frozen=True)
class Unrelayed:
    """`state relay` refused, such as for a session with no run yet."""

    reason: str


type Relay = Idle | Nudge | Clear | Unrelayed


class ClaudeExitedError(Exception):
    """Claude Code closed its output while the driver waited on it."""


def main(argv: list[str]) -> int:
    args = parse_args(argv)
    claude = subprocess.Popen(
        [args.claude, *STREAM_JSON],
        stdin=subprocess.PIPE,
        stdout=subprocess.PIPE,
        text=True,
        env=os.environ | {"KATEGORY_DRIVEN": "1"},
    )
    stdin, stdout = cast("IO[str]", claude.stdin), cast("IO[str]", claude.stdout)
    events = map(parse_event, stdout)
    try:
        drive(stdin, events, args.name, args.prompt)
    except ClaudeExitedError:
        pass
    except RemoteControlError as refused:
        print(f"drive: Remote Control refused: {refused}", file=sys.stderr)
        stdin.close()
        _ = claude.wait()
        return 1
    # Claude Code closed its output: its input closed too, it ends.
    stdin.close()
    return claude.wait()


@dataclass(frozen=True)
class Args:
    claude: str
    name: str | None
    prompt: str | None


def parse_args(argv: list[str]) -> Args:
    parser = argparse.ArgumentParser(
        prog="drive", description="Host a Claude Code session on Remote Control."
    )
    _ = parser.add_argument("claude", help="the Claude Code program to run")
    _ = parser.add_argument("--name", help="the session's name on Remote Control")
    _ = parser.add_argument("prompt", nargs="?", help="the first message, if any")
    parsed = parser.parse_args(argv)
    return Args(
        claude=cast("str", parsed.claude),
        name=cast("str | None", parsed.name),
        prompt=cast("str | None", parsed.prompt),
    )


class RemoteControlError(Exception):
    """Claude Code answered the Remote Control request with an error."""


def drive(
    stdin: IO[str], events: Iterator[Event], name: str | None, prompt: str | None
) -> None:
    """Remote Control on, the prompt sent, then each real turn's end relayed,
    until Claude Code exits."""
    send(stdin, remote_control(name))
    match control_answer(events, REMOTE_CONTROL_ID):
        case ControlFailed(error=error):
            raise RemoteControlError(error)
        case ControlDone(response=response):
            print(f"drive: on Remote Control: {session_url(response)}", file=sys.stderr)
    if prompt is not None:
        send(stdin, user(prompt))
    for event in events:
        match event:
            case TurnEnded(session=session):
                act(stdin, events, relay(session))
            case Reset() | ControlDone() | ControlFailed() | Other():
                pass


def act(stdin: IO[str], events: Iterator[Event], decided: Relay) -> None:
    match decided:
        case Idle():
            pass
        case Nudge(text=text):
            send(stdin, user(text))
        case Clear(prompt=prompt):
            send(stdin, user("/clear"))
            await_reset(events)
            send(stdin, user(prompt))
        case Unrelayed(reason=reason):
            print(f"drive: state relay: {reason}", file=sys.stderr)


def relay(session: str) -> Relay:
    """What `state relay` says to do at the end of this session's turn."""
    ran = subprocess.run(
        ["state", "relay", "--session", session],
        capture_output=True,
        text=True,
        check=False,
    )
    match ran.returncode:
        case 0:
            return parse_relay(ran.stdout)
        case _:
            return Unrelayed(ran.stderr.strip())


def parse_relay(said: str) -> Relay:
    verb, _, rest = said.rstrip("\n").partition(" ")
    match verb:
        case "idle":
            return Idle()
        case "nudge":
            return Nudge(rest)
        case "clear":
            return Clear(rest)
        case _:
            raise ValueError(f"state relay printed {said!r}")


def control_answer(
    events: Iterator[Event], request_id: str
) -> ControlDone | ControlFailed:
    for event in events:
        match event:
            case ControlDone() | ControlFailed() if event.request_id == request_id:
                return event
            case TurnEnded() | Reset() | ControlDone() | ControlFailed() | Other():
                pass
    raise ClaudeExitedError


def await_reset(events: Iterator[Event]) -> None:
    for event in events:
        match event:
            case Reset():
                return
            case TurnEnded() | ControlDone() | ControlFailed() | Other():
                pass
    raise ClaudeExitedError


def parse_event(line: str) -> Event:
    match cast("Json", json.loads(line)):
        case {
            "type": "result",
            "num_turns": int(turns),
            "session_id": str(session),
        } if turns > 0:
            return TurnEnded(session)
        case {"type": "conversation_reset"}:
            return Reset()
        case {
            "type": "control_response",
            "response": {"subtype": "success", "request_id": str(request_id), **answer},
        }:
            return ControlDone(request_id, answer.get("response"))
        case {
            "type": "control_response",
            "response": {
                "subtype": "error",
                "request_id": str(request_id),
                "error": str(error),
            },
        }:
            return ControlFailed(request_id, error)
        case _:
            return Other()


def session_url(response: Json) -> str:
    match response:
        case {"session_url": str(url)}:
            return url
        case _:
            return json.dumps(response)


def remote_control(name: str | None) -> Json:
    named: dict[str, Json] = {} if name is None else {"name": name}
    return {
        "type": "control_request",
        "request_id": REMOTE_CONTROL_ID,
        "request": {"subtype": "remote_control", "enabled": True} | named,
    }


def user(text: str) -> Json:
    return {"type": "user", "message": {"role": "user", "content": text}}


def send(stdin: IO[str], message: Json) -> None:
    _ = stdin.write(json.dumps(message) + "\n")
    stdin.flush()


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
