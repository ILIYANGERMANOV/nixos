"""Reads a Bash command as Bash would, for the beforeTool guards.

`parse` is the interface. It runs shfmt, whose JSON stays inside this module, and
never raises: whatever goes wrong is an `Unparsable`, which a guard fails open on.
"""

import re
import subprocess
from collections.abc import Iterator
from dataclasses import dataclass, replace
from enum import Enum, IntEnum, auto
from typing import cast

from agent_hook import Json, parse_json

# Substituted at build time by guards/default.nix; a test's comes from $SHFMT via
# programs/agents/conftest.py.
SHFMT = "@shfmt@"
SHFMT_TIMEOUT_SECONDS = 2
# Longest first, so that `>>` is never read as `>`.
OPERATORS = (
    "&>>",
    "<<<",
    "&>",
    ">>",
    ">&",
    ">|",
    "<<",
    "<&",
    "<>",
    ">",
    "<",
    "&&",
    "||",
    "|&",
    "|",
)
UNQUOTED_ESCAPE = re.compile(r"\\(.)", re.DOTALL)
DOUBLE_QUOTED_ESCAPE = re.compile(r'\\([$`"\\])')

PIPES = {"|", "|&"}
# GNU tail: `-f` or `-F`, alone or after flags that take no value.
TAIL_FOLLOW = re.compile(r"-[\dqvz]*[fF]\w*|--follow(=.*)?")


class Sink(Enum):
    """Where a simple command's stdout goes."""

    SCREEN = auto()
    FILE = auto()
    PIPE = auto()
    # A `$(...)` out of double quotes or a heredoc: its output becomes outer words.
    BARE_SUBSTITUTION = auto()


class Loop(IntEnum):
    """What repeats a command. Nested, the larger wins: `max` of the two."""

    NONE = auto()
    OVER_LIST = auto()  # `for` and `select`
    ON_CONDITION = auto()  # `while` and `until`


@dataclass(frozen=True)
class Simple:
    """One simple command, with what it inherits from the compounds around it.

    Words have their quotes removed and keep expansions as source text. The
    arguments of `declare`, `export` and the like stay source text whole.
    """

    words: tuple[str, ...]
    sink: Sink = Sink.SCREEN
    background: bool = False
    looped: Loop = Loop.NONE
    substituted: bool = False  # inside `$(...)`, backticks or `<(...)`


@dataclass(frozen=True)
class Parsed:
    commands: tuple[Simple, ...]


@dataclass(frozen=True)
class Unparsable:
    reason: str


Script = Parsed | Unparsable

type Node = dict[str, Json]


def parse(command: str) -> Script:
    """Every simple command in `command`, those in substitutions included."""
    try:
        return read_script(command)
    except Exception as failure:  # noqa: BLE001 - a guard gets a Script, whatever shfmt does
        return Unparsable(repr(failure))


def is_tail_follow(words: list[str]) -> bool:
    """Whether these words run a `tail` that follows its file and never ends."""
    return words[:1] == ["tail"] and any(
        TAIL_FOLLOW.fullmatch(arg) for arg in words[1:]
    )


def read_script(command: str) -> Script:
    source = command.encode()
    shfmt = subprocess.run(
        [SHFMT, "--to-json", "-ln", "bash"],
        input=source,
        capture_output=True,
        timeout=SHFMT_TIMEOUT_SECONDS,
        check=False,
    )
    if shfmt.returncode != 0:
        return Unparsable(shfmt.stderr.decode(errors="replace").strip())
    tree = cast("Node", parse_json(shfmt.stdout.decode()))
    return Parsed(tuple(statements(children(tree, "Stmts"), Simple(()), source)))


def statements(nodes: list[Node], around: Simple, source: bytes) -> Iterator[Simple]:
    """`around` is an empty command holding what these inherit from their parents."""
    for node in nodes:
        yield from statement(node, around, source)


def statement(node: Node, around: Simple, source: bytes) -> Iterator[Simple]:
    if node.get("Background"):
        around = replace(around, background=True)
    sink = around.sink
    for redirect in children(node, "Redirs"):
        sink = sink_after(sink, redirect, source)
    command = optional_child(node, "Cmd")
    if command is not None:
        yield from compound(command, replace(around, sink=sink), source)
    yield from substitutions(node.get("Redirs"), around, source)


def sink_after(sink: Sink, redirect: Node, source: bytes) -> Sink:
    """Where stdout goes after one redirection."""
    operator = operator_at(redirect, source)
    descriptor = optional_child(redirect, "N")
    if descriptor is not None:
        fd = string(descriptor, "Value")
    else:
        fd = "0" if operator.startswith("<") else "1"
    match (fd, operator):
        case ("1", ">&") if word_text(child(redirect, "Word"), source).isdigit():
            return sink
        case ("1", ">" | ">>" | ">|" | ">&" | "<>") | (_, "&>" | "&>>"):
            return Sink.FILE
        case _:
            return sink


def compound(  # noqa: C901 - one arm per shfmt node type
    node: Node, around: Simple, source: bytes
) -> Iterator[Simple]:
    """The commands of one shfmt command node, simple ones included."""
    match node["Type"]:
        case "CallExpr":
            yield from call(node, around, source)
        case "DeclClause":
            words = [raw_text(argument, source) for argument in children(node, "Args")]
            variant = string(child(node, "Variant"), "Value")
            yield replace(around, words=(variant, *words))
            yield from substitutions(node, around, source)
        case "BinaryCmd":
            yield from binary(node, around, source)
        case "WhileClause":
            looped = replace(around, looped=Loop.ON_CONDITION)
            body = children(node, "Cond") + children(node, "Do")
            yield from statements(body, looped, source)
        case "ForClause":
            yield from for_clause(node, around, source)
        case "IfClause":
            yield from if_clause(node, around, source)
        case "Subshell" | "Block":
            yield from statements(children(node, "Stmts"), around, source)
        case "CaseClause":
            yield from substitutions(node["Word"], around, source)
            for item in children(node, "Items"):
                yield from substitutions(item.get("Patterns"), around, source)
                yield from statements(children(item, "Stmts"), around, source)
        case "FuncDecl":
            yield from statement(child(node, "Body"), around, source)
        case "TimeClause" | "CoprocClause":
            yield from prefixed(node, around, source)
        case _:
            yield from substitutions(node, around, source)


def call(node: Node, around: Simple, source: bytes) -> Iterator[Simple]:
    arguments = children(node, "Args")
    if arguments:
        words = tuple(word_text(word, source) for word in arguments)
        yield replace(around, words=words)
    yield from substitutions(node, around, source)


def binary(node: Node, around: Simple, source: bytes) -> Iterator[Simple]:
    piped = operator_at(node, source) in PIPES
    left = replace(around, sink=Sink.PIPE) if piped else around
    yield from statement(child(node, "X"), left, source)
    yield from statement(child(node, "Y"), around, source)


def prefixed(node: Node, around: Simple, source: bytes) -> Iterator[Simple]:
    """`time` and `coproc` run one statement, and a bare `time` holds none."""
    body = optional_child(node, "Stmt")
    if body is not None:
        yield from statement(body, around, source)


def for_clause(node: Node, around: Simple, source: bytes) -> Iterator[Simple]:
    yield from substitutions(node["Loop"], around, source)
    looped = replace(around, looped=max(around.looped, Loop.OVER_LIST))
    yield from statements(children(node, "Do"), looped, source)


def if_clause(node: Node, around: Simple, source: bytes) -> Iterator[Simple]:
    """An `elif` or `else` is an `Else` node of the same shape, without a `Type`."""
    body = children(node, "Cond") + children(node, "Then")
    yield from statements(body, around, source)
    otherwise = optional_child(node, "Else")
    if otherwise is not None:
        yield from if_clause(otherwise, around, source)


def substitutions(
    node: Json,
    around: Simple,
    source: bytes,
    command_output: Sink = Sink.BARE_SUBSTITUTION,
) -> Iterator[Simple]:
    """The commands of each `$(...)`, backtick and `<(...)` anywhere under a node.

    `command_output` is the sink of a `$(...)` under this node.
    """
    match node:
        case {"Type": "ProcSubst"} | {"Type": "CmdSubst", "Backquotes": True}:
            yield from substitution_body(node, around, Sink.PIPE, source)
        case {"Type": "CmdSubst"}:
            yield from substitution_body(node, around, command_output, source)
        case {"Type": "DblQuoted"} | {"Hdoc": _}:
            for value in node.values():
                yield from substitutions(value, around, source, Sink.PIPE)
        case dict():
            for value in node.values():
                yield from substitutions(value, around, source, command_output)
        case list():
            for item in node:
                yield from substitutions(item, around, source, command_output)
        case _:
            pass


def substitution_body(
    node: Node, around: Simple, sink: Sink, source: bytes
) -> Iterator[Simple]:
    inner = replace(around, sink=sink, substituted=True)
    yield from statements(children(node, "Stmts"), inner, source)


def word_text(word: Node, source: bytes) -> str:
    return "".join(part_text(part, source) for part in children(word, "Parts"))


def part_text(part: Node, source: bytes) -> str:
    match part["Type"]:
        case "Lit":
            return UNQUOTED_ESCAPE.sub(r"\1", string(part, "Value"))
        case "SglQuoted":  # shfmt omits an empty string
            return cast("str", part.get("Value", ""))
        case "DblQuoted":
            return "".join(
                double_quoted_text(p, source) for p in children(part, "Parts")
            )
        case _:
            return raw_text(part, source)


def double_quoted_text(part: Node, source: bytes) -> str:
    match part["Type"]:
        case "Lit":
            return DOUBLE_QUOTED_ESCAPE.sub(r"\1", string(part, "Value"))
        case _:
            return raw_text(part, source)


def raw_text(node: Node, source: bytes) -> str:
    return source[offset(node, "Pos") : offset(node, "End")].decode()


def operator_at(node: Node, source: bytes) -> str:
    """Read from the source: shfmt 3.14 changed how its JSON encodes operators."""
    start = offset(node, "OpPos")
    text = source[start : start + 3].decode(errors="replace")
    return next(op for op in OPERATORS if text.startswith(op))


# These trust shfmt's shape. A renamed required field raises, and `parse` reports
# that. shfmt omits an empty list and an absent child, so a renamed one reads as
# empty: a `Parsed` of too little, seen by the corpus in CI and never at runtime.
def child(node: Node, key: str) -> Node:
    return cast("Node", node[key])


def optional_child(node: Node, key: str) -> Node | None:
    return cast("Node | None", node.get(key))


def children(node: Node, key: str) -> list[Node]:
    """shfmt omits an empty list."""
    return cast("list[Node]", node.get(key, []))


def string(node: Node, key: str) -> str:
    return cast("str", node[key])


def offset(node: Node, key: str) -> int:
    return cast("int", child(node, key)["Offset"])
