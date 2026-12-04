"""The dry run's command line: which binary it runs, which modes, where the
caller's own places are, and what it exits with."""

from pathlib import Path

import pytest
from dryrun import Args, Exit, Mode, Usage, binary, main, parse, real, verdict
from flow import Fuel
from sandbox import Check

CLEAN = Check(breaches=(), notices=())
BREACHED = Check(breaches=("changed settings.json",), notices=())


@pytest.fixture
def bin_dir(tmp_path: Path) -> Path:
    for name in ("claude-factory", "claude-other"):
        exe = tmp_path / name
        _ = exe.write_text("#!/bin/sh\n")
        exe.chmod(0o755)
    return tmp_path


def test_the_flag_beats_the_environment() -> None:
    assert binary("from-flag", {"DRYRUN_CLAUDE": "from-env"}) == "from-flag"


def test_the_environment_beats_the_default() -> None:
    assert binary(None, {"DRYRUN_CLAUDE": "from-env"}) == "from-env"


def test_the_default_is_claude_factory() -> None:
    assert binary(None, {}) == "claude-factory"


def test_no_mode_runs_both(bin_dir: Path) -> None:
    match parse(["baseline.json"], {"PATH": str(bin_dir)}):
        case Args(modes=modes, claude=claude):
            assert modes == (Mode.FIRST, Mode.FLOW)
            assert claude == str(bin_dir / "claude-factory")
        case Usage(message):
            raise AssertionError(message)


def test_a_named_mode_runs_alone_on_the_binary_named(bin_dir: Path) -> None:
    match parse(
        ["baseline.json", "flow", "--claude", "claude-other"], {"PATH": str(bin_dir)}
    ):
        case Args(modes=modes, claude=claude):
            assert modes == (Mode.FLOW,)
            assert claude == str(bin_dir / "claude-other")
        case Usage(message):
            raise AssertionError(message)


def test_flows_run_at_fuel_max_unless_told_low(bin_dir: Path) -> None:
    match (
        parse(["baseline.json"], {"PATH": str(bin_dir)}),
        parse(["baseline.json", "flow", "--fuel", "low"], {"PATH": str(bin_dir)}),
    ):
        case Args(fuel=default), Args(fuel=low):
            assert (default, low) == (Fuel.MAX, Fuel.LOW)
        case other:
            raise AssertionError(other)


def test_a_binary_missing_from_path_is_a_usage_error(
    tmp_path: Path, capsys: pytest.CaptureFixture[str]
) -> None:
    exit_code = main(
        ["baseline.json"], {"PATH": str(tmp_path), "DRYRUN_CLAUDE": "nowhere"}
    )

    assert exit_code is Exit.USAGE
    assert "'nowhere'" in capsys.readouterr().err


def test_an_unknown_mode_is_a_usage_error(bin_dir: Path) -> None:
    with pytest.raises(SystemExit) as exited:
        _ = parse(["baseline.json", "sideways"], {"PATH": str(bin_dir)})

    assert exited.value.code == Exit.USAGE


def test_the_real_places_follow_the_environment_as_claude_and_the_kernel_do() -> None:
    places = real({"HOME": "/h", "XDG_STATE_HOME": "/xdg", "CLAUDE_CONFIG_DIR": "/cfg"})

    assert places.config_dir == Path("/cfg")
    assert places.store == Path("/xdg/state/kernel-v2.db")
    assert places.tenx == Path("/h/.10x")


def test_the_real_places_default_under_home() -> None:
    places = real({"HOME": "/h"})

    assert places.config_dir == Path("/h/.claude")
    assert places.store == Path("/h/.local/state/state/kernel-v2.db")


@pytest.mark.parametrize(
    ("after", "failed", "exit_code"),
    [
        (CLEAN, False, Exit.OK),
        (CLEAN, True, Exit.HARNESS),
        (BREACHED, False, Exit.BREACH),
        (BREACHED, True, Exit.BREACH),
    ],
)
def test_a_breach_outranks_a_harness_error_which_outranks_a_finished_run(
    after: Check, *, failed: bool, exit_code: Exit
) -> None:
    assert verdict(after, failed=failed) is exit_code
