"""The sandbox's shims: the environment they read back, the system text each
run gets, and their usage errors. test_flow.py replays them end to end."""

from pathlib import Path

import pytest
from claude import SessionId
from first import Skill
from hypothesis import given
from hypothesis import strategies as st
from sandbox import Bundle, Sandbox
from shim import SPAWN_NOTE, Shim, Worker, main, shim_env, shim_of, system_file

WORDS = st.text(st.characters(categories=["L", "N"]), min_size=1, max_size=12)


@given(
    WORDS,
    st.none() | st.builds(Worker, WORDS, WORDS),
    st.floats(0, 100, allow_nan=False),
)
def test_the_shims_read_back_the_environment_a_run_is_given(
    session: str, agent: Worker | None, cap: float
) -> None:
    shim = Shim(
        claude="/bin/claude",
        tools=Bundle(Path("/s/bin"), Path("/files"), Path("/goldens"), Path("/gh")),
        sandbox=Sandbox(Path("/sandbox/engineer")),
        path="/usr/bin",
        config_dir=Path("/home/u/.claude"),
        session=SessionId(session),
        caller=SessionId(session + "c"),
        agent=agent,
        cap=cap,
    )

    assert shim_of(shim_env(shim)) == shim


def test_a_run_is_told_to_spawn_by_the_shim_and_keep_tmp_in_its_sandbox(
    tmp_path: Path,
) -> None:
    claude_dir = tmp_path / ".claude"
    (claude_dir / "skills" / "engineer").mkdir(parents=True)
    _ = (claude_dir / "CLAUDE.md").write_text("instructions")
    _ = (claude_dir / "skills" / "engineer" / "SKILL.md").write_text("the skill")
    sandbox = Sandbox(tmp_path / "sandbox")
    sandbox.root.mkdir()

    text = system_file(sandbox, claude_dir, Skill("engineer")).read_text()

    assert text.startswith("instructions\n\nthe skill")
    assert SPAWN_NOTE in text
    assert f"In this sandbox /tmp is {sandbox.tmp}:" in text


@pytest.mark.parametrize("argv", [["spawn", "researcher"], ["other"], []])
def test_a_call_in_no_known_form_is_a_usage_error(argv: list[str]) -> None:
    assert main(argv, {}) == 2
