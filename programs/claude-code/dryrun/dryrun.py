"""`just dry-run [first|flow]`: Haiku on this branch's prose, in a sandbox,
and the stall list it finds. See the plan of #612 d1.

The binary is `--claude`, else `$DRYRUN_CLAUDE`, else `claude-factory`. The
stall list and summary go to stdout, progress to stderr. Exit 0 when the run
finishes, stalls included; 1 when the protected set changed; 2 on a usage
error; 3 on a harness error, and `--update` then writes nothing."""

import argparse
import json
import os
import shutil
import sys
import tempfile
import traceback
from collections.abc import Mapping, Sequence
from dataclasses import dataclass
from enum import IntEnum, StrEnum
from pathlib import Path
from typing import cast

import first
import flow
from advice import HarnessError
from claude import Result, RunFailed
from first import run_first
from flow import Fuel, run_flow
from sandbox import EXCLUDED, Bundle, Check, Real, bundle, check, guard


class Exit(IntEnum):
    OK = 0
    BREACH = 1
    USAGE = 2
    HARNESS = 3


class Mode(StrEnum):
    FIRST = "first"
    FLOW = "flow"


@dataclass(frozen=True)
class Args:
    baseline: Path
    modes: tuple[Mode, ...]
    claude: str
    update: bool
    fuel: Fuel
    # The system PATH the sandbox's own tools go in front of.
    path: str


@dataclass(frozen=True)
class ModeRun:
    """A mode's runs, the lines it prints and the facts the baseline keeps."""

    runs: tuple[Result | RunFailed, ...]
    lines: tuple[str, ...]
    facts: tuple[dict[str, object], ...]
    failed: bool


@dataclass(frozen=True)
class Usage:
    message: str


class Namespace(argparse.Namespace):
    baseline: Path = Path()
    mode: str | None = None
    claude: str | None = None
    update: bool = False
    fuel: str = Fuel.MAX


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
    _ = parser.add_argument(
        "--fuel",
        choices=list(Fuel),
        default=Fuel.MAX,
        help="the Fuel mode flow's leads run at (default: max)",
    )
    parsed = parser.parse_args(argv, namespace=Namespace())
    name = binary(parsed.claude, environ)
    path = environ.get("PATH", "")
    match shutil.which(name, path=path):
        case None:
            return Usage(f"no Claude binary {name!r} on PATH")
        case str(found):
            return Args(
                baseline=parsed.baseline,
                modes=(Mode(parsed.mode),) if parsed.mode else tuple(Mode),
                claude=found,
                update=parsed.update,
                fuel=Fuel(parsed.fuel),
                path=path,
            )


def binary(flag: str | None, environ: Mapping[str, str]) -> str:
    """The flag beats the environment beats the default."""
    return flag or environ.get("DRYRUN_CLAUDE") or "claude-factory"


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
    done: dict[Mode, ModeRun] = {}
    crash: Exception | None = None
    with tempfile.TemporaryDirectory(prefix="dryrun-") as root:
        try:
            for mode in args.modes:
                (Path(root) / mode).mkdir()
                done[mode] = run_mode(mode, args, tools, places, Path(root) / mode)
                print(*done[mode].lines, sep="\n")
        except Exception as error:  # noqa: BLE001 - a harness bug still gets the protected set checked
            crash = error
        sessions = [
            result.session_id
            for mode_run in done.values()
            for result in mode_run.runs
            if isinstance(result, Result)
        ]
        after = check(before, places, Path(root), sessions)
    report(after)
    if crash is not None:
        traceback.print_exception(crash)
    failed = crash is not None or any(mode_run.failed for mode_run in done.values())
    exit_code = verdict(after, failed=failed)
    if args.update and exit_code is Exit.OK:
        update(args.baseline, {mode: list(run.facts) for mode, run in done.items()})
    return exit_code


def run_mode(
    mode: Mode, args: Args, tools: Bundle, places: Real, root: Path
) -> ModeRun:
    """A mode's runs, in its own sandbox in the empty dir `root`."""
    match mode:
        case Mode.FIRST:
            trials = run_first(args.claude, tools, root, args.path, places.config_dir)
            return ModeRun(
                runs=tuple(trial.run for trial in trials),
                lines=tuple(first.lines(trials)),
                facts=tuple(first.facts(trials)),
                failed=any(isinstance(trial.verdict, HarnessError) for trial in trials),
            )
        case Mode.FLOW:
            flows = run_flow(
                args.claude, tools, root, args.path, places.config_dir, args.fuel
            )
            return ModeRun(
                runs=tuple(result for run in flows for result in run.results),
                lines=tuple(flow.lines(flows)),
                facts=tuple(flow.facts(flows)),
                failed=any(
                    isinstance(finding.verdict, HarnessError)
                    for run in flows
                    for finding in run.findings
                ),
            )


def update(baseline: Path, runs: Mapping[Mode, list[dict[str, object]]]) -> None:
    """Rewrites the modes run, keeping the others' facts."""
    old = (
        cast("dict[str, object]", json.loads(baseline.read_text()))
        if baseline.exists()
        else {}
    )
    new = {**old, **{str(mode): facts for mode, facts in runs.items()}}
    _ = baseline.write_text(json.dumps(new, indent=2) + "\n")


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
