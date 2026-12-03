"""beforeTool hook on shell and read: deny a read that puts over MAX_BYTES into context,
or a shell print of a file the agent may edit.

Reads a neutral event (agent_hook.py) on stdin. A shell command whose `cat` and
`git show rev:path` operands total over MAX_BYTES, or a read with no `limit` of
a text file over MAX_BYTES, is denied, the hint its reason. Only shell reads
whose output reaches the screen count: one redirected to a file or piped into another command dumps nothing into context,
and heredoc bodies are data, not commands. A bare `$(...)` counts as the screen.
A quoted one, backticks and `<(...)` do not: they feed an argument far more often
than they print, such as a PR body. Files agents are told to read in
full are exempt from the size rule: instruction files and anything in a skill. What is exempt is
decided on the path as typed, normalised but with links unfollowed: the guard
stops accidents, it is not a security boundary.

A `sed -n`, `head` or `tail` that prints a git-tracked file to the screen is
denied too, whatever its size, the hint the Read call to make instead: Edit
refuses a file the agent did not Read, and a shell print does not count. An
untracked file, such as a log or a note, stays allowed. So does a `sed` that
edits in place or prints every line, which Read cannot do, and a `tail -f`,
which wait-guard owns. GNU sed and coreutils option syntax decides which words
are files.

Everything else prints nothing, including any input this script does not
understand: the guard fails open.
"""

import glob
import os
import re
import subprocess
import sys
from collections.abc import Iterator
from dataclasses import dataclass
from itertools import pairwise
from pathlib import Path

from agent_hook import BeforeTool, Deny, Tool, emit_result, parse_event
from bash_commands import Parsed, Simple, Sink, Unparsable, is_tail_follow, parse

MAX_BYTES = 16 * 1024
SHOWN = {Sink.SCREEN, Sink.BARE_SUBSTITUTION}
BASH_HINT = (
    "Blocked: this reads {size} bytes in one command. "
    "rg -n first, then Read the range with offset and limit."
)
READ_HINT = (
    "Blocked: this Read takes the whole {size} byte file. "
    "rg -n first, then Read with offset and limit."
)
PRINT_HINT = (
    "Blocked: this prints a file git tracks. "
    "Read the file with the Read tool (offset and limit for a range): "
    "Edit refuses a file you did not Read, and a shell print does not count.\n"
    "fix: {fix}"
)
INSTRUCTIONS = {"AGENTS.md", "CLAUDE.md", "SKILL.md"}
# programs/agents' instruction prose, and each profile's.
INSTRUCTION_FILE = re.compile(
    r"(?:.*/)?(?:instructions|profiles/[^/]+)/(?:agent|lead)\.md"
)
SKILL_FILE = re.compile(r"(?:.*/)?skills/[^/]+/.+")
# The read tool renders these for the model: their bytes are not text in context.
MEDIA = {".gif", ".jpeg", ".jpg", ".pdf", ".png", ".webp"}
# GNU sed options by name: a short letter, or a long name without its dashes.
SED_QUIET = {"n", "quiet", "silent"}
SED_IN_PLACE = {"i", "in-place"}
SED_SCRIPT = {"e", "expression", "f", "file"}
SED_EXPRESSION = {"e", "expression"}
# Short letters that take a value: the rest of the cluster, else the next word.
# `i` takes only an attached one, its backup suffix.
SED_VALUE_LETTERS = {"e", "f", "l"}
SED_VALUE_NAMES = {"expression", "file", "line-length"}
# A sed script printing one line or a range of lines: `5p`, `10,20p`.
SED_RANGE = re.compile(r"([1-9]\d*)(?:,(\d+))?p")
# GNU head's line count in one word: `-5`, `-n5` or `--lines=5`.
HEAD_LINES = re.compile(r"-n?(\d+)|--lines=(\d+)")
HEAD_DEFAULT_LINES = 10


@dataclass(frozen=True, slots=True)
class Span:
    """The Read arguments for a range of lines: the first, 1-based, and a count."""

    offset: int
    limit: int


@dataclass(frozen=True, slots=True)
class TooBig:
    size: int


@dataclass(frozen=True, slots=True)
class TrackedPrint:
    """A shell print of a file git tracks. No span: Read the whole file."""

    path: str
    span: Span | None


type Verdict = TooBig | TrackedPrint
# What one shell read shows: a size, or a print of a tracked file.
type Shown = int | TrackedPrint


@dataclass(frozen=True, slots=True)
class SedPrint:
    """A `sed -n` printing to stdout. No script when a file or several give it."""

    script: str | None
    files: list[str]


def main() -> None:
    try:
        match parse_event(sys.stdin.read()):
            case BeforeTool(
                tool=Tool.READ, cwd=cwd, input={"file_path": str(path)} as read
            ):
                verdict = too_big(
                    read_tool_size(
                        path, bounded=read.get("limit") is not None, cwd=str(cwd)
                    )
                )
                size_hint = READ_HINT
            case BeforeTool(tool=Tool.SHELL, cwd=cwd, input={"command": str(command)}):
                verdict = shell_verdict(command, str(cwd))
                size_hint = BASH_HINT
            case _:
                return
    except Exception:  # noqa: BLE001 - any failure must let the call through
        sys.exit(0)

    match verdict:
        case TooBig(size):
            print(emit_result(Deny(size_hint.format(size=size))))
        case TrackedPrint(path, span):
            print(emit_result(Deny(PRINT_HINT.format(fix=read_fix(path, span)))))
        case None:
            pass


def too_big(size: int) -> TooBig | None:
    return TooBig(size) if size > MAX_BYTES else None


def read_fix(path: str, span: Span | None) -> str:
    match span:
        case Span(offset, limit):
            return f"Read {path} offset={offset} limit={limit}"
        case None:
            return f"Read {path}"


def read_tool_size(file_path: str, *, bounded: bool, cwd: str) -> int:
    """What a read call puts into context, 0 where it is bounded or exempt."""
    path = resolve(cwd, file_path)
    # Not Path.suffix: at Python 3.13 it calls a file named `..png` an image.
    media = os.path.splitext(path)[1].lower() in MEDIA  # noqa: PTH122
    if media or bounded or is_exempt(path) or not is_file(path):
        return 0
    return Path(path).stat().st_size


def resolve(cwd: str, path: str) -> str:
    """Normalised, with `..` collapsed lexically: links stay unfollowed."""
    return os.path.normpath(Path(cwd) / expand_home(path))


def expand_home(path: str) -> str:
    """An unknown `~name` stays as typed, one more path that names no file.

    Path.expanduser raises on it instead, and that would fail the call open.
    """
    return os.path.expanduser(path)  # noqa: PTH111


def is_file(path: str) -> bool:
    """False for any path that cannot be stat'ed.

    Path.is_file raises on a denied or over-long path, which would fail open.
    """
    return os.path.isfile(path)  # noqa: PTH113


def is_exempt(path: str) -> bool:
    """Whether agents are told to read this normalised path in full."""
    return (
        Path(path).name in INSTRUCTIONS
        or bool(INSTRUCTION_FILE.fullmatch(path))
        or bool(SKILL_FILE.fullmatch(path))
    )


def shell_verdict(command: str, cwd: str) -> Verdict | None:
    """None for a command that does not parse: the guard fails open."""
    match parse(command):
        case Parsed(commands):
            return verdict(list(reads(commands, cwd)))
        case Unparsable():
            return None


def verdict(seen: list[Shown]) -> Verdict | None:
    """A tracked print wins over a size: its Read fix also keeps the size down."""
    match [read for read in seen if isinstance(read, TrackedPrint)]:
        case [first, *_]:
            return first
        case _:
            return too_big(sum(read for read in seen if isinstance(read, int)))


def reads(commands: tuple[Simple, ...], cwd: str) -> Iterator[Shown]:
    """What these show, skipping unknown files and exempt sizes.

    A `cd` moves the directory for every later command, whatever operator
    joins them. A `cd` that would fail leaves a directory that does not exist,
    so nothing after it is found or counted: the guard fails open.
    """
    for simple in commands:
        match (simple.words, simple.sink in SHOWN):
            case (["cd"], _):
                cwd = expand_home("~")
            case (["cd", target], _):
                cwd = resolve(cwd, target)
            case ([*words], True):
                yield from shown(words, cwd)
            case _:
                pass


def shown(words: list[str], cwd: str) -> Iterator[Shown]:
    """What one command printing to the screen shows."""
    match words:
        case ["cat", *args]:
            for pattern in operands(args):
                yield from file_sizes(cwd, pattern)
        case ["git", "-C", repo, "show", *args]:
            yield from blob_sizes(str(Path(cwd) / repo), operands(args))
        case ["git", "show", *args]:
            yield from blob_sizes(cwd, operands(args))
        case ["sed", *args]:
            yield from sed_prints(cwd, args)
        case ["head", *args]:
            yield from tracked_prints(cwd, operands(args), head_span(args))
        case ["tail", *args] if not is_tail_follow(words):
            yield from tracked_prints(cwd, operands(args), None)
        case _:
            pass


def operands(args: list[str]) -> list[str]:
    return [a for a in args if not a.startswith("-")]


def file_sizes(cwd: str, pattern: str) -> Iterator[int]:
    for found in files(cwd, pattern):
        if not is_exempt(found):
            yield Path(found).stat().st_size


def files(cwd: str, pattern: str) -> list[str]:
    """The files an operand names: a glob may name several."""
    path = resolve(cwd, pattern)
    # Path.glob refuses the absolute pattern `resolve` returns.
    return [found for found in glob.glob(path) or [path] if is_file(found)]  # noqa: PTH207


def blob_sizes(repo: str, args: list[str]) -> Iterator[int]:
    for arg in args:
        match arg.partition(":"):
            case (rev, ":", path) if path and not is_exempt(os.path.normpath(path)):
                yield object_size(repo, f"{rev}:{path}")
            case _:
                pass


def object_size(repo: str, spec: str) -> int:
    """The blob's size, 0 for one git cannot find: the guard fails open."""
    result = git(repo, "cat-file", "-s", spec)
    return int(result.stdout) if result.returncode == 0 else 0


def sed_prints(cwd: str, args: list[str]) -> Iterator[TrackedPrint]:
    match sed_print(args):
        case SedPrint(script, inputs):
            span = None if script is None else sed_span(script)
            yield from tracked_prints(cwd, inputs, span)
        case None:
            pass


def sed_print(args: list[str]) -> SedPrint | None:
    """What a GNU sed prints by its script alone, None for one that edits in
    place or prints every line.

    Its usage: `sed [OPTION]... {script-only-if-no-other-script} [input-file]...`.
    """
    options = list(sed_options(args))
    given = {name for name, _ in options}
    if given & SED_IN_PLACE or not given & SED_QUIET:
        return None
    scripts = [(name, value) for name, value in options if name in SED_SCRIPT]
    words = [value for name, value in options if not name]
    match (scripts, words):
        case ([], [script, *inputs]):
            return SedPrint(script, inputs)
        case ([(name, script)], inputs) if name in SED_EXPRESSION:
            return SedPrint(script, inputs)
        case (_, inputs):
            return SedPrint(None, inputs)


def sed_options(args: list[str]) -> Iterator[tuple[str, str]]:
    """GNU sed's words as (option name, value) pairs, an operand named ""."""
    words = iter(args)
    for word in words:
        match word:
            case "--":
                yield from (("", rest) for rest in words)
            case _ if word.startswith("--"):
                name, equals, value = word[2:].partition("=")
                taken = not equals and name in SED_VALUE_NAMES
                yield name, next(words, "") if taken else value
            case _ if word.startswith("-") and word != "-":
                yield from short_options(word[1:], words)
            case _:
                yield "", word


def short_options(cluster: str, words: Iterator[str]) -> Iterator[tuple[str, str]]:
    """One pair per letter of `-nE`, up to the first that takes a value."""
    for at, letter in enumerate(cluster):
        rest = cluster[at + 1 :]
        match letter:
            case "i":
                yield letter, rest
                return
            case _ if letter in SED_VALUE_LETTERS:
                yield letter, rest or next(words, "")
                return
            case _:
                yield letter, ""


def sed_span(script: str) -> Span | None:
    """Past its end line, sed prints the start line alone."""
    match SED_RANGE.fullmatch(script):
        case None:
            return None
        case found:
            start = int(found[1])
            end = max(start, int(found[2] or start))
            return Span(start, end - start + 1)


def head_span(args: list[str]) -> Span | None:
    """The lines a GNU head prints, None for bytes or all but the last lines."""
    for flag, value in pairwise([*args, ""]):
        match flag:
            case "-n" | "--lines":
                return Span(1, int(value)) if value.isdigit() else None
            case _ if found := HEAD_LINES.fullmatch(flag):
                return Span(1, int(found[1] or found[2]))
            case _ if flag.startswith(("-n", "--lines", "-c", "--bytes")):
                return None
            case _:
                pass
    return Span(1, HEAD_DEFAULT_LINES)


def tracked_prints(
    cwd: str, patterns: list[str], span: Span | None
) -> Iterator[TrackedPrint]:
    for pattern in patterns:
        for found in files(cwd, pattern):
            if is_tracked(found):
                yield TrackedPrint(found, span)


def is_tracked(path: str) -> bool:
    """Whether git tracks the file, False outside a repository.

    Literal: a pathspec is a glob, and `a*b` would match a tracked `axb`.
    """
    file = Path(path)
    result = git(
        str(file.parent),
        "--literal-pathspecs",
        "ls-files",
        "--error-unmatch",
        "--",
        file.name,
    )
    return result.returncode == 0


def git(repo: str, *args: str) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        ["@git@", "-C", repo, *args],
        capture_output=True,
        text=True,
        check=False,
    )


if __name__ == "__main__":
    main()
