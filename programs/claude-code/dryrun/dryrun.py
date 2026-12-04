"""`just dry-run [first|flow]`: Haiku on this branch's prose, in a sandbox,
and the stall list it finds. See the plan of #612 d1.

The binary is `--claude`, else `$DRYRUN_CLAUDE`, else `claude-factory`. The
stall list and summary go to stdout, progress to stderr. Exit 0 when the run
finishes, stalls included; 1 when the protected set changed; 2 on a usage
error; 3 on a harness error, and `--update` then writes nothing."""

import argparse
import os
import shutil
import sys
import tempfile
import traceback
from collections.abc import Mapping, Sequence
from dataclasses import dataclass
from enum import IntEnum, StrEnum
from pathlib import Path

from claude import Result, RunFailed
from sandbox import EXCLUDED, Check, Real, check, guard


class Exit(IntEnum):
    OK = 0
    BREACH = 1
    USAGE = 2
    HARNESS = 3


class Mode(StrEnum):
    FIRST = "first"
    FLOW = "flow"


@dataclass(frozen=True)
class Bundle:
    """What the package bakes in from the branch build: its `state` and
    `state-hook`, rendered skills and agents, advice goldens and fake gh."""

    state_bin: Path
    files: Path
    goldens: Path
    gh: Path


@dataclass(frozen=True)
class Args:
    baseline: Path
    modes: tuple[Mode, ...]
    claude: str
    update: bool


@dataclass(frozen=True)
class Usage:
    message: str


class Namespace(argparse.Namespace):
    baseline: Path = Path()
    mode: str | None = None
    claude: str | None = None
    update: bool = False


def main(argv: Sequence[str], environ: Mapping[str, str]) -> Exit:
    match parse(argv, environ):
        case Usage(message):
            print(f"dryrun: {message}", file=sys.stderr)
            return Exit.USAGE
        case Args() as args:
            return dry_run(args, bundle(environ), real(environ))


def parse(argv: Sequence[str], environ: Mapping[str, str]) -> Args | Usage:
    """The arguments, with the binary found on PATH. argparse itself exits 2
    on a malformed command line."""
    parser = argparse.ArgumentParser(
        prog="dryrun", description="Haiku on this branch's prose, in a sandbox."
    )
    _ = parser.add_argument("baseline", type=Path, help="the committed baseline.json")
    _ = parser.add_argument(
        "mode", nargs="?", choices=list(Mode), help="one mode; both by default"
    )
    _ = parser.add_argument(
        "--claude",
        help="the Claude binary (default: $DRYRUN_CLAUDE, else claude-factory)",
    )
    _ = parser.add_argument(
        "--update", action="store_true", help="rewrite the baseline"
    )
    parsed = parser.parse_args(argv, namespace=Namespace())
    name = binary(parsed.claude, environ)
    match shutil.which(name, path=environ.get("PATH")):
        case None:
            return Usage(f"no Claude binary {name!r} on PATH")
        case str(found):
            return Args(
                baseline=parsed.baseline,
                modes=(Mode(parsed.mode),) if parsed.mode else tuple(Mode),
                claude=found,
                update=parsed.update,
            )


def binary(flag: str | None, environ: Mapping[str, str]) -> str:
    """The flag beats the environment beats the default."""
    return flag or environ.get("DRYRUN_CLAUDE") or "claude-factory"


def bundle(environ: Mapping[str, str]) -> Bundle:
    """Set by the package's wrapper: a missing one is a packaging bug."""
    return Bundle(
        state_bin=Path(environ["DRYRUN_STATE_BIN"]),
        files=Path(environ["DRYRUN_FILES"]),
        goldens=Path(environ["DRYRUN_GOLDENS"]),
        gh=Path(environ["DRYRUN_GH"]),
    )


def real(environ: Mapping[str, str]) -> Real:
    """Where the login, `~/.10x` and the `state` store live, as Claude Code
    and the kernel find them."""
    home = Path(environ["HOME"])
    state_home = Path(environ.get("XDG_STATE_HOME") or home / ".local" / "state")
    return Real(
        config_dir=Path(environ.get("CLAUDE_CONFIG_DIR") or home / ".claude"),
        tenx=home / ".10x",
        store=state_home / "state" / "kernel-v2.db",
    )


def dry_run(args: Args, tools: Bundle, places: Real) -> Exit:
    """Runs the modes in a fresh sandbox and checks the protected set after
    them, whether they finished or crashed."""
    before = guard(places)
    results: list[Result | RunFailed] = []
    crash: Exception | None = None
    with tempfile.TemporaryDirectory(prefix="dryrun-") as root:
        try:
            for mode in args.modes:
                results.extend(run_mode(mode, args, tools, Path(root)))
        except Exception as error:  # noqa: BLE001 - a harness bug still gets the protected set checked
            crash = error
        sessions = [
            result.session_id for result in results if isinstance(result, Result)
        ]
        after = check(before, places, Path(root), sessions)
    report(after)
    if crash is not None:
        traceback.print_exception(crash)
    failed = crash is not None or any(
        isinstance(result, RunFailed) for result in results
    )
    return verdict(after, failed=failed)


def run_mode(
    mode: Mode, args: Args, tools: Bundle, root: Path
) -> list[Result | RunFailed]:
    """Each mode's runs. The modes themselves are later slices of d1."""
    _ = (args, tools, root)
    match mode:
        case Mode.FIRST:
            raise NotImplementedError("mode first: a later slice of d1")
        case Mode.FLOW:
            raise NotImplementedError("mode flow: a later slice of d1")


def verdict(after: Check, *, failed: bool) -> Exit:
    """A breach outranks a harness error, which outranks stalls."""
    match after.breaches, failed:
        case (_, *_), _:
            return Exit.BREACH
        case (), True:
            return Exit.HARNESS
        case _:
            return Exit.OK


def report(after: Check) -> None:
    for notice in after.notices:
        print(f"sandbox check: {notice}", file=sys.stderr)
    for breach in after.breaches:
        print(f"sandbox check: BREACH {breach}")
    if not after.breaches:
        print("sandbox check: protected set unchanged")
    print(
        f"sandbox check: left out, as every Claude run writes them: {', '.join(EXCLUDED)}"
    )


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:], os.environ))
