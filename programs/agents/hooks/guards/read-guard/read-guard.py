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
from collections.abc import Callable, Iterator
from dataclasses import dataclass
from pathlib import Path

from agent_hook import BeforeTool, Deny, Tool, emit_result, parse_event
from bash_commands import Parsed, Simple, Sink, Unparsable, is_tail_follow, parse

MAX_BYTES = int("@readBytes@")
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
    "Edit refuses a file you did not Read, and a shell print does not count. "
    "Nor does piping the file through sed or head: use Read.\n"
    "{fixes}"
)
INSTRUCTIONS = {"AGENTS.md", "CLAUDE.md", "SKILL.md"}
# programs/agents' instruction prose, and each profile's.
INSTRUCTION_FILE = re.compile(
    r"(?:.*/)?(?:instructions|profiles/[^/]+)/(?:agent|lead)\.md"
)
SKILL_FILE = re.compile(r"(?:.*/)?skills/[^/]+/.+")
# The read tool renders these for the model: their bytes are not text in context.
MEDIA = {".gif", ".jpeg", ".jpg", ".pdf", ".png", ".webp"}


@dataclass(frozen=True, slots=True)
class Syntax:
    """Which options take a value, by a short letter or a long name without its
    dashes. A short letter takes the rest of its cluster, else the next word;
    an `attached` one takes only the rest of its cluster."""

    letters: frozenset[str]
    names: frozenset[str]
    attached: frozenset[str] = frozenset()


# GNU sed options by name. `i` takes only its backup suffix.
SED = Syntax(
    frozenset({"e", "f", "l"}),
    frozenset({"expression", "file", "line-length"}),
    frozenset({"i"}),
)
SED_QUIET = {"n", "quiet", "silent"}
SED_IN_PLACE = {"i", "in-place"}
SED_SCRIPT = {"e", "expression", "f", "file"}
SED_EXPRESSION = {"e", "expression"}
# A sed script printing one line or a range of lines: `5p`, `10,20p`.
SED_RANGE = re.compile(r"([1-9]\d*)(?:,(\d+))?p")
# A sed script printing from a line to the last: `5,$p`.
SED_TO_END = re.compile(r"([1-9]\d*),\$p")
# GNU head's and tail's options; `s` is tail's sleep interval.
HEAD_TAIL = Syntax(
    frozenset({"c", "n", "s"}),
    frozenset({"bytes", "lines", "max-unchanged-stats", "pid", "sleep-interval"}),
)
HEAD_TAIL_LINES = {"n", "lines"}
HEAD_TAIL_BYTES = {"c", "bytes"}
# The obsolete `-5` for `-n 5`.
OBSOLETE_COUNT = re.compile(r"-(\d+)")


@dataclass(frozen=True, slots=True)
class Span:
    """The Read arguments for a range of lines: the first, 1-based, and a count."""

    offset: int
    limit: int


@dataclass(frozen=True, slots=True)
class Last:
    """The last `count` lines: `tail -n 5`, sed's `$p`."""

    count: int


@dataclass(frozen=True, slots=True)
class From:
    """From line `start`, 1-based, to the last: `tail -n +5`, sed's `5,$p`."""

    start: int


@dataclass(frozen=True, slots=True)
class NoRange:
    """No line range says what prints: a regex, a byte count, all but the last lines."""


# The lines a print shows.
type Lines = Span | Last | From | NoRange


@dataclass(frozen=True, slots=True)
class LineCount:
    """A head or tail line count as typed: `5`, `+5`, `-5`."""

    count: str


@dataclass(frozen=True, slots=True)
class Bytes:
    """A head or tail byte count, `-c`: it says no lines."""


# The count a head or tail print takes, the last one given winning.
type Count = LineCount | Bytes
DEFAULT_COUNT = LineCount("10")


@dataclass(frozen=True, slots=True)
class TooBig:
    size: int


@dataclass(frozen=True, slots=True)
class TrackedPrint:
    """A shell print of a file git tracks."""

    path: str
    lines: Lines


# Tracked prints come non-empty, in the order the command prints them.
type Verdict = TooBig | list[TrackedPrint]
# What one shell read shows: a size, or a print of a tracked file.
type Shown = int | TrackedPrint


@dataclass(frozen=True, slots=True)
class SedPrint:
    """A `sed -n` printing to stdout. No script when a file or several give it."""

    script: str | None
    files: list[str]


def main() -> None:
    try:
        reason = deny_reason(sys.stdin.read())
    except Exception:  # noqa: BLE001 - any failure must let the call through
        sys.exit(0)
    match reason:
        case str():
            print(emit_result(Deny(reason)))
        case None:
            pass


def deny_reason(event: str) -> str | None:
    match parse_event(event):
        case BeforeTool(
            tool=Tool.READ, cwd=cwd, input={"file_path": str(path)} as read
        ):
            bounded = read.get("limit") is not None
            size = read_tool_size(path, bounded=bounded, cwd=str(cwd))
            return explain(too_big(size), READ_HINT)
        case BeforeTool(tool=Tool.SHELL, cwd=cwd, input={"command": str(command)}):
            return explain(shell_verdict(command, str(cwd)), BASH_HINT)
        case _:
            return None


def explain(verdict: Verdict | None, size_hint: str) -> str | None:
    match verdict:
        case TooBig(size):
            return size_hint.format(size=size)
        case [*prints]:
            fixes = (f"fix: {read_fix(read.path, read.lines)}" for read in prints)
            return PRINT_HINT.format(fixes="\n".join(dict.fromkeys(fixes)))
        case None:
            return None


def too_big(size: int) -> TooBig | None:
    return TooBig(size) if size > MAX_BYTES else None


def read_fix(path: str, lines: Lines) -> str:
    """The Read to make: never a whole one the size rule would deny."""
    match span(path, lines):
        case Span(offset, limit):
            return f"Read {path} offset={offset} limit={limit}"
        case NoRange() if whole_read_size(path) > MAX_BYTES:
            return f"rg -n <pattern> {path}, then Read {path} with offset and limit"
        case NoRange():
            return f"Read {path}"


def span(path: str, lines: Lines) -> Span | NoRange:
    match lines:
        case Last(count):
            return Span(max(1, line_count(path) - count + 1), count)
        case From(start):
            return Span(start, max(1, line_count(path) - start + 1))
        case Span() | NoRange():
            return lines


def line_count(path: str) -> int:
    """The lines as tail counts them: a last one without a newline counts too."""
    data = Path(path).read_bytes()
    unterminated = 1 if data and not data.endswith(b"\n") else 0
    return data.count(b"\n") + unterminated


def read_tool_size(file_path: str, *, bounded: bool, cwd: str) -> int:
    """What a read call puts into context, 0 where it is bounded or exempt."""
    return 0 if bounded else whole_read_size(resolve(cwd, file_path))


def whole_read_size(path: str) -> int:
    """What a Read of this normalised path with no limit puts into context, 0
    where it is exempt."""
    # Not Path.suffix: at Python 3.13 it calls a file named `..png` an image.
    media = os.path.splitext(path)[1].lower() in MEDIA  # noqa: PTH122
    if media or is_exempt(path) or not is_file(path):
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
        case []:
            return too_big(sum(read for read in seen if isinstance(read, int)))
        case prints:
            return prints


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
            yield from count_prints(cwd, args, head_lines)
        case ["tail", *args] if not is_tail_follow(words):
            yield from count_prints(cwd, args, tail_lines)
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
            lines = NoRange() if script is None else sed_lines(script)
            yield from tracked_prints(cwd, inputs, lines)
        case None:
            pass


def sed_print(args: list[str]) -> SedPrint | None:
    """What a GNU sed prints by its script alone, None for one that edits in
    place or prints every line.

    Its usage: `sed [OPTION]... {script-only-if-no-other-script} [input-file]...`.
    """
    options = list(parse_options(SED, args))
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


def parse_options(syntax: Syntax, args: list[str]) -> Iterator[tuple[str, str]]:
    """GNU-style words as (option name, value) pairs, an operand named ""."""
    words = iter(args)
    for word in words:
        match word:
            case "--":
                yield from (("", rest) for rest in words)
            case _ if word.startswith("--"):
                name, equals, value = word[2:].partition("=")
                taken = not equals and name in syntax.names
                yield name, next(words, "") if taken else value
            case _ if word.startswith("-") and word != "-":
                yield from short_options(syntax, word[1:], words)
            case _:
                yield "", word


def short_options(
    syntax: Syntax, cluster: str, words: Iterator[str]
) -> Iterator[tuple[str, str]]:
    """One pair per letter of `-nE`, up to the first that takes a value."""
    for at, letter in enumerate(cluster):
        rest = cluster[at + 1 :]
        match letter:
            case _ if letter in syntax.attached:
                yield letter, rest
                return
            case _ if letter in syntax.letters:
                yield letter, rest or next(words, "")
                return
            case _:
                yield letter, ""


def sed_lines(script: str) -> Lines:
    """Past its end line, sed prints the start line alone."""
    match script:
        case "$p":
            return Last(1)
        case _ if found := SED_TO_END.fullmatch(script):
            return From(int(found[1]))
        case _ if found := SED_RANGE.fullmatch(script):
            start = int(found[1])
            end = max(start, int(found[2] or start))
            return Span(start, end - start + 1)
        case _:
            return NoRange()


def count_prints(
    cwd: str, args: list[str], lines: Callable[[Count], Lines]
) -> Iterator[TrackedPrint]:
    """A head or tail print, `lines` reading its count."""
    words = [f"-n{w[1:]}" if OBSOLETE_COUNT.fullmatch(w) else w for w in args]
    options = list(parse_options(HEAD_TAIL, words))
    inputs = [value for name, value in options if not name]
    yield from tracked_prints(cwd, inputs, lines(count_given(options)))


def count_given(options: list[tuple[str, str]]) -> Count:
    counts = [
        LineCount(value) if name in HEAD_TAIL_LINES else Bytes()
        for name, value in options
        if name in HEAD_TAIL_LINES | HEAD_TAIL_BYTES
    ]
    return counts[-1] if counts else DEFAULT_COUNT


def head_lines(count: Count) -> Lines:
    """`-n -5`, all but the last 5, is no range Read takes."""
    match count:
        case LineCount(typed) if typed.isdigit():
            return Span(1, int(typed))
        case LineCount() | Bytes():
            return NoRange()


def tail_lines(count: Count) -> Lines:
    match count:
        case LineCount(typed) if typed.isdigit():
            return Last(int(typed))
        case LineCount(typed) if typed.startswith("+") and typed[1:].isdigit():
            return From(max(1, int(typed[1:])))
        case LineCount() | Bytes():
            return NoRange()


def tracked_prints(
    cwd: str, patterns: list[str], lines: Lines
) -> Iterator[TrackedPrint]:
    for pattern in patterns:
        for found in files(cwd, pattern):
            if is_tracked(found):
                yield TrackedPrint(found, lines)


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
    """Git in a repository the agent may not trust, running none of its commands.

    `core.fsmonitor` is the one config ls-files and cat-file run: hooks, pagers,
    textconv and filters do not apply to them. A partial clone's lazy fetch
    could run a remote helper or `core.sshCommand`, so it is off too.
    """
    return subprocess.run(
        ["@git@", "-c", "core.fsmonitor=false", "-C", repo, *args],
        capture_output=True,
        text=True,
        check=False,
        env=os.environ | {"GIT_NO_LAZY_FETCH": "1"},
    )


if __name__ == "__main__":
    main()
