"""A scripted stand-in for an OpenAI-compatible chat completions API, so
check-headless.sh and check-headless-review.sh run opencode-kategory-review
offline and the same way every run.

It answers `POST .../chat/completions` with one streamed turn
(https://platform.openai.com/docs/api-reference/chat-streaming), picked by
the request. A title request gets a title. Any other is an agent's: the first
agent of the script whose `model` is the request's and whose `match` is in
the request's first user message, its brief. Its turn is the one at the
count of tool results the request holds, so its first turn answers its brief
and each later one the call before. The script, a JSON file:

    {"agents": [{"model": <id>, "match": <text>, "turns": [<turn>, ...]}, ...]}

A turn is one of:

    {"text": <text>}                 a final text: the agent's hand-back
    {"tool": <name>, "args": {...}}  one tool call
    {"hang": true}                   no answer ever: a hung agent
    {"fail": <why>}                  a 400 naming why

A 400 is what OpenCode reports and gives up on, where a 500 would be
retried. A request with no agent or no turn gets one too, naming it.

It appends each request but a title one to <requests-file>, one JSON object
per line with its `model`, its `system` prompt and its `brief`, so a check
sees which models and agents ran and what each was told.

Usage: scripted-model.py <port-file> <requests-file> <script-file>. A
script's model is a bare model id. It listens on a free loopback port and writes the
port to <port-file> once it accepts connections.
"""

import json
import sys
import threading
from dataclasses import dataclass
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from typing import cast, override

# What `json.loads` can return, spelled out because typeshed says Any.
type Json = None | bool | int | float | str | list[Json] | dict[str, Json]
type Payload = dict[str, Json]


@dataclass(frozen=True, slots=True)
class Text:
    text: str


@dataclass(frozen=True, slots=True)
class ToolCall:
    name: str
    arguments: Payload


@dataclass(frozen=True, slots=True)
class Hang:
    pass


@dataclass(frozen=True, slots=True)
class Fail:
    why: str


type Turn = Text | ToolCall | Hang | Fail


@dataclass(frozen=True, slots=True)
class Agent:
    model: str
    match: str
    turns: tuple[Turn, ...]


type Script = tuple[Agent, ...]


def turn(script: Script, request: Payload) -> Turn:
    """The reply to one request."""
    if is_title(request):
        return Text("Headless check")
    model = request.get("model")
    brief = first_user_text(request)
    results = sum(1 for m in messages(request) if m.get("role") == "tool")
    agent = next((a for a in script if a.model == model and a.match in brief), None)
    match agent:
        case Agent(turns=turns) if results < len(turns):
            return turns[results]
        case _:
            return Fail(f"no turn for model={model} tool_results={results}")


def is_title(request: Payload) -> bool:
    """OpenCode asks for a session title with no tools and a system prompt
    about titles; an agent sends its tools."""
    return not request.get("tools") and "title" in system(request).lower()


def system(request: Payload) -> str:
    """The request's system prompt, its system messages joined."""
    return " ".join(
        str(m.get("content")) for m in messages(request) if m.get("role") == "system"
    )


def first_user_text(request: Payload) -> str:
    """The text of the request's first user message: a string, or a list of
    parts whose text ones are joined."""
    users = (m.get("content") for m in messages(request) if m.get("role") == "user")
    match next(users, None):
        case str() as text:
            return text
        case list() as parts:
            return " ".join(
                str(part.get("text"))
                for part in parts
                if isinstance(part, dict) and part.get("type") == "text"
            )
        case _:
            return ""


def messages(request: Payload) -> list[Payload]:
    match request.get("messages"):
        case list() as listed:
            return [m for m in listed if isinstance(m, dict)]
        case _:
            return []


def parse_script(raw: Json) -> Script:
    """The script file's agents; a malformed one fails at start."""
    match raw:
        case {"agents": list() as agents}:
            return tuple(parse_agent(agent) for agent in agents)
        case _:
            raise ValueError(f"not a script: {raw}")


def parse_agent(raw: Json) -> Agent:
    match raw:
        case {
            "model": str() as model,
            "match": str() as match,
            "turns": list() as turns,
        }:
            return Agent(model, match, tuple(parse_turn(t) for t in turns))
        case _:
            raise ValueError(f"not an agent: {raw}")


def parse_turn(raw: Json) -> Turn:
    match raw:
        case {"text": str() as text}:
            return Text(text)
        case {"tool": str() as name, "args": dict() as arguments}:
            return ToolCall(name, arguments)
        case {"hang": True}:
            return Hang()
        case {"fail": str() as why}:
            return Fail(why)
        case _:
            raise ValueError(f"not a turn: {raw}")


def stream(reply: Text | ToolCall) -> bytes:
    """The turn as server-sent events, ending with OpenAI's [DONE]."""
    delta: Payload
    match reply:
        case Text(text):
            delta = {"role": "assistant", "content": text}
            finish = "stop"
        case ToolCall(name, arguments):
            call: Payload = {
                "index": 0,
                "id": f"call_{name}",
                "type": "function",
                "function": {"name": name, "arguments": json.dumps(arguments)},
            }
            delta = {"role": "assistant", "content": None, "tool_calls": [call]}
            finish = "tool_calls"
    events = [chunk(delta, None), chunk({}, finish), "[DONE]"]
    return "".join(f"data: {event}\n\n" for event in events).encode()


def chunk(delta: Payload, finish: str | None) -> str:
    return json.dumps(
        {
            "id": "scripted",
            "object": "chat.completion.chunk",
            "created": 0,
            "model": "scripted",
            "choices": [{"index": 0, "delta": delta, "finish_reason": finish}],
        }
    )


def handler(script: Script, requests_file: Path) -> type[BaseHTTPRequestHandler]:
    class Handler(BaseHTTPRequestHandler):
        def do_POST(self) -> None:
            request = cast(
                "Payload",
                json.loads(self.rfile.read(int(self.headers["Content-Length"]))),
            )
            if not is_title(request):
                logged = {
                    "model": request.get("model"),
                    "system": system(request),
                    "brief": first_user_text(request),
                }
                with requests_file.open("a") as requests:
                    _ = requests.write(json.dumps(logged) + "\n")
            match turn(script, request):
                case Hang():
                    # Held until the server dies: its threads are daemons.
                    _ = threading.Event().wait()
                case Fail(why):
                    error = {"error": {"message": why, "type": "invalid_request_error"}}
                    self.send(400, "application/json", json.dumps(error).encode())
                case Text() | ToolCall() as reply:
                    self.send(200, "text/event-stream", stream(reply))

        def send(self, status: int, content_type: str, body: bytes) -> None:
            self.send_response(status)
            self.send_header("Content-Type", content_type)
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            _ = self.wfile.write(body)

        @override
        def log_message(self, format: str, *args: object) -> None:
            pass

    return Handler


def main() -> None:
    port_file, requests_file, script_file = sys.argv[1:]
    script = parse_script(cast("Json", json.loads(Path(script_file).read_text())))
    server = ThreadingHTTPServer(("127.0.0.1", 0), handler(script, Path(requests_file)))
    # Written whole, then renamed, so a reader never sees half a port.
    partial = Path(port_file).with_suffix(".partial")
    _ = partial.write_text(str(server.server_address[1]))
    _ = partial.replace(port_file)
    server.serve_forever()


if __name__ == "__main__":
    main()
