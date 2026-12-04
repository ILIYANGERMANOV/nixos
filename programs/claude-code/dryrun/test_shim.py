"""The sandbox's shims: the environment they read back, the run index they
keep, the system text each run gets, and their usage errors. test_flow.py replays them end to end."""

import tempfile
from pathlib import Path

import pytest
from claude import SessionId
from first import Skill
from hypothesis import given
from hypothesis import strategies as st
from sandbox import Bundle, Sandbox
from shim import (
    SPAWN_NOTE,
    BudgetSpent,
    Entry,
    HandbackRefused,
    Lead,
    LeadCall,
    Ran,
    Run,
    Shim,
    SpawnRefused,
    Took,
    Worker,
    WorkerSpawn,
    agent_of,
    append,
    main,
    read_entries,
    shim_env,
    shim_of,
    system_file,
)

WORDS = st.text(st.characters(categories=["L", "N"]), min_size=1, max_size=12)
SESSIONS = WORDS.map(SessionId)
RUNS = st.builds(Run, SESSIONS, WORDS)
ENTRIES: st.SearchStrategy[Entry] = st.builds(
    LeadCall, WORDS, st.text(), RUNS
) | st.builds(
    WorkerSpawn,
    WORDS,
    SESSIONS,
    st.text(),
    st.builds(Ran, RUNS, st.just(Took()) | st.builds(HandbackRefused, st.text()))
    | st.builds(SpawnRefused, st.text())
    | st.just(BudgetSpent()),
)


@given(st.lists(ENTRIES))
def test_the_run_index_reads_back_the_entries_appended_to_it(
    entries: list[Entry],
) -> None:
    with tempfile.TemporaryDirectory() as root:
        sandbox = Sandbox(Path(root))
        for entry in entries:
            append(sandbox, entry)

        assert read_entries(sandbox) == entries


@given(
    WORDS,
    st.just(Lead()) | st.builds(Worker, WORDS, WORDS),
    st.floats(0, 100, allow_nan=False),
)
def test_the_shims_read_back_the_environment_a_run_is_given(
    session: str, agent: Lead | Worker, cap: float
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


@pytest.mark.parametrize("text", ["a1", "a1 implementer extra"])
def test_an_agent_in_no_known_form_is_a_harness_bug(text: str) -> None:
    with pytest.raises(ValueError, match="DRYRUN_AGENT"):
        _ = agent_of(text)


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
