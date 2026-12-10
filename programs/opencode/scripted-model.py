"""A scripted stand-in for an OpenAI-compatible chat completions API, so
check-headless.sh runs opencode-kategory-review offline and the same way
every run.

It answers `POST .../chat/completions` with one streamed turn
(https://platform.openai.com/docs/api-reference/chat-streaming), picked by
the request. A title request gets a title. Any other is the lead's or the
worker's, told apart by the request's `model`:

    lead    first turn: a task call spawning one reviewer
            after its result: <final-text>
    worker  first turn: one shell call running <command>
            after its result: its hand-back

It appends each request but a title one to <requests-file>, one JSON object
per line with its `model` and its `system` prompt, so the check sees which
models ran and what each was told. A request it has no turn for gets a 400
naming it, which OpenCode reports and exits 1 on, where a 500 would be
retried.

Usage: scripted-model.py <port-file> <requests-file> <lead-model> <worker-model>
<command> <final-text>. Each model is a bare model id. It listens on a free
loopback port and writes the port to <port-file> once it accepts connections.
"""

import json
import sys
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
class Script:
    lead: str
    worker: str
    command: str
    final_text: str


@dataclass(frozen=True, slots=True)
class Unscripted:
    why: str


type Turn = Text | ToolCall | Unscripted


def turn(script: Script, request: Payload) -> Turn:
    """The reply to one request."""
    tool_results = sum(1 for m in messages(request) if m.get("role") == "tool")
    match (is_title(request), request.get("model"), tool_results):
        case (True, _, _):
            return Text("Headless check")
        case (False, script.lead, 0):
            return ToolCall(
                "task",
                {
                    "description": "the scripted review",
                    "prompt": "Run the scripted command.",
                    "subagent_type": "reviewer",
                },
            )
        case (False, script.lead, 1):
            return Text(script.final_text)
        case (False, script.worker, 0):
            return ToolCall(
                "bash",
                {"command": script.command, "description": "the scripted command"},
            )
        case (False, script.worker, 1):
            return Text("The scripted command ran.")
        case (_, model, results):
            return Unscripted(f"no turn for model={model} tool_results={results}")


def is_title(request: Payload) -> bool:
    """OpenCode asks for a session title with no tools and a system prompt
    about titles; a lead or a worker sends its tools."""
    return not request.get("tools") and "title" in system(request).lower()


def system(request: Payload) -> str:
    """The request's system prompt, its system messages joined."""
    return " ".join(
        str(m.get("content")) for m in messages(request) if m.get("role") == "system"
    )


def messages(request: Payload) -> list[Payload]:
    match request.get("messages"):
        case list() as listed:
            return [m for m in listed if isinstance(m, dict)]
        case _:
            return []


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
                logged = {"model": request.get("model"), "system": system(request)}
                with requests_file.open("a") as requests:
                    _ = requests.write(json.dumps(logged) + "\n")
            match turn(script, request):
                case Unscripted(why):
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
    port_file, requests_file, lead, worker, command, final_text = sys.argv[1:]
    script = Script(lead, worker, command, final_text)
    server = ThreadingHTTPServer(("127.0.0.1", 0), handler(script, Path(requests_file)))
    # Written whole, then renamed, so a reader never sees half a port.
    partial = Path(port_file).with_suffix(".partial")
    _ = partial.write_text(str(server.server_address[1]))
    _ = partial.replace(port_file)
    server.serve_forever()


if __name__ == "__main__":
    main()
