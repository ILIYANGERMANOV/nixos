"""The sandbox a dry run happens in, and the check that it left the caller's
config dir, `~/.10x` and `state` store alone."""

import os
import sqlite3
import subprocess
from pathlib import Path

import pytest
from claude import SessionId
from hypothesis import HealthCheck, given, settings
from hypothesis import strategies as st
from sandbox import (
    EXCLUDED,
    Bundle,
    Check,
    Guard,
    Real,
    Sandbox,
    check,
    create,
    diff,
    env,
    guard,
    snapshot,
)

ROOT_SESSION = SessionId("0b9c7a8e-0000-4000-8000-000000000001")


@pytest.fixture
def home(tmp_path: Path) -> Path:
    home = tmp_path / "real"
    (home / ".claude" / "skills" / "plan").mkdir(parents=True)
    (home / ".claude" / "agents").mkdir()
    (home / ".10x").mkdir()
    _ = (home / ".claude" / "settings.json").write_text("{}")
    _ = (home / ".claude" / "CLAUDE.md").write_text("# rules")
    _ = (home / ".claude" / "skills" / "plan" / "SKILL.md").write_text("plan")
    _ = (home / ".claude" / "agents" / "engineer.md").write_text("engineer")
    return home


def test_the_toy_repo_holds_its_files_on_main_pushed_to_origin(tmp_path: Path) -> None:
    sandbox = new_sandbox(tmp_path, {"toy/add.py": "def add(a, b): ...\n"})

    pushed = git(sandbox, "ls-tree", "-r", "--name-only", "origin/main")

    assert pushed.split() == ["toy/add.py"]
    assert git(sandbox, "branch", "--show-current").strip() == "main"


def test_the_bundled_tools_are_on_the_sandbox_path_first(tmp_path: Path) -> None:
    tools = Bundle(
        tmp_path / "bin", tmp_path / "files", tmp_path / "goldens", tmp_path / "gh"
    )
    sandbox = new_sandbox(tmp_path, {}, tools)

    run_env = env(sandbox, "/usr/bin", Path("/real/.claude"))

    assert {tool.name: tool.readlink() for tool in sandbox.bin.iterdir()} == {
        "state": tools.state_bin / "state",
        "state-hook": tools.state_bin / "state-hook",
        "gh": tools.gh,
    }
    assert run_env["PATH"] == f"{sandbox.bin}:/usr/bin"
    assert (
        f'export PATH="{sandbox.bin}:$PATH"'
        in Path(run_env["CLAUDE_ENV_FILE"]).read_text()
    )


def test_a_run_sees_the_sandbox_home_and_store_and_only_the_real_login(
    tmp_path: Path,
) -> None:
    sandbox = new_sandbox(tmp_path, {})

    run_env = env(sandbox, "/usr/bin", Path("/real/.claude"))

    assert run_env["HOME"] == str(sandbox.home)
    assert run_env["XDG_STATE_HOME"] == str(sandbox.state)
    assert run_env["CLAUDE_CONFIG_DIR"] == "/real/.claude"
    assert run_env["GIT_COMMITTER_NAME"] == "dryrun"
    assert "USER" not in run_env


def test_a_runs_temp_files_go_in_the_sandbox(tmp_path: Path) -> None:
    sandbox = new_sandbox(tmp_path, {})

    run_env = env(sandbox, "/usr/bin", Path("/real/.claude"))

    assert run_env["TMPDIR"] == run_env["CLAUDE_CODE_TMPDIR"] == str(sandbox.tmp)


def test_an_untouched_home_passes(home: Path, tmp_path: Path) -> None:
    before = guard(places(home, home / "no-store.db"))

    after = check_home(before, home, tmp_path / "sandbox")

    assert after.breaches == ()
    assert after.notices == ()


@pytest.mark.parametrize(
    ("change", "breach"),
    [
        ("settings.json", "changed settings.json"),
        ("skills/plan/extra.md", "added skills/plan/extra.md"),
    ],
)
def test_a_written_protected_file_is_a_breach(
    home: Path, tmp_path: Path, change: str, breach: str
) -> None:
    before = guard(places(home, home / "no-store.db"))
    _ = (home / ".claude" / change).write_text("changed")

    assert check_home(before, home, tmp_path / "sandbox").breaches == (breach,)


def test_a_removed_protected_file_is_a_breach(home: Path, tmp_path: Path) -> None:
    before = guard(places(home, home / "no-store.db"))
    (home / ".claude" / "agents" / "engineer.md").unlink()

    assert check_home(before, home, tmp_path / "sandbox").breaches == (
        "removed agents/engineer.md",
    )


def test_a_protected_file_rewritten_with_the_same_content_passes(
    home: Path, tmp_path: Path
) -> None:
    before = guard(places(home, home / "no-store.db"))
    _ = (home / ".claude" / "CLAUDE.md").write_text("# rules")
    os.utime(home / ".claude" / "CLAUDE.md", (0, 0))

    assert check_home(before, home, tmp_path / "sandbox").breaches == ()


def test_skills_behind_a_link_are_checked_by_content(tmp_path: Path) -> None:
    store = tmp_path / "store" / "plan"
    store.mkdir(parents=True)
    _ = (store / "SKILL.md").write_text("plan")
    config = tmp_path / ".claude"
    (config / "skills").mkdir(parents=True)
    (config / "skills" / "plan").symlink_to(store)
    before = snapshot(config)

    _ = (store / "SKILL.md").write_text("changed")

    assert diff(before, snapshot(config)).changed == ("skills/plan/SKILL.md",)


@settings(suppress_health_check=[HealthCheck.function_scoped_fixture], max_examples=25)
@given(st.sampled_from(EXCLUDED), st.text(max_size=20))
def test_a_write_to_an_excluded_path_is_never_a_breach(
    home: Path, excluded: str, text: str
) -> None:
    before = guard(places(home, home / "no-store.db"))
    written = (
        home / excluded if excluded.endswith(".json") else home / excluded / "file"
    )
    written.parent.mkdir(parents=True, exist_ok=True)
    _ = written.write_text(text)

    assert check_home(before, home, home / "sandbox").breaches == ()


@given(st.dictionaries(st.text(min_size=1), st.text()))
def test_a_snapshot_against_itself_has_no_diff(files: dict[str, str]) -> None:
    same = diff(files, dict(files))

    assert (same.changed, same.added, same.removed) == ((), (), ())


def test_a_new_tenx_run_of_the_sandbox_is_a_breach(home: Path, tmp_path: Path) -> None:
    root = tmp_path / "dryrun-abc"
    before = guard(places(home, home / "no-store.db"))
    (home / ".10x" / "2026-12-03-toy").mkdir()
    _ = (home / ".10x" / "2026-12-03-toy" / "notes.md").write_text(f"repo: {root}/repo")

    assert check_home(before, home, root).breaches == (
        f"new {home / '.10x' / '2026-12-03-toy'} names the sandbox",
    )


def test_another_sessions_new_tenx_run_is_only_a_notice(
    home: Path, tmp_path: Path
) -> None:
    before = guard(places(home, home / "no-store.db"))
    (home / ".10x" / "2026-12-03-other").mkdir()
    _ = (home / ".10x" / "2026-12-03-other" / "notes.md").write_text("elsewhere")

    after = check_home(before, home, tmp_path / "dryrun-abc")

    assert after.breaches == ()
    assert after.notices == (
        f"new {home / '.10x' / '2026-12-03-other'}, not the sandbox's",
    )


def test_a_sandbox_run_or_session_in_the_real_store_is_a_breach(
    home: Path, tmp_path: Path
) -> None:
    root = tmp_path / "dryrun-abc"
    store = real_store(
        tmp_path,
        runs=[("r1", f"{root}/notes"), ("r2", "/home/me/notes")],
        sessions=[ROOT_SESSION, "someone-else"],
    )
    before = guard(places(home, home / "no-store.db"))

    after = check(before, places(home, store), root, [ROOT_SESSION])

    assert after.breaches == (
        "real store holds run r1 of the sandbox",
        f"real store holds events of session {ROOT_SESSION}",
    )


def test_a_real_store_without_the_sandbox_passes(home: Path, tmp_path: Path) -> None:
    store = real_store(
        tmp_path, runs=[("r2", "/home/me/notes")], sessions=["someone-else"]
    )
    before = guard(places(home, home / "no-store.db"))

    after = check(before, places(home, store), tmp_path / "dryrun-abc", [ROOT_SESSION])

    assert after.breaches == ()


def check_home(before: Guard, home: Path, root: Path) -> Check:
    return check(before, places(home, home / "no-store.db"), root, [ROOT_SESSION])


def places(home: Path, store: Path) -> Real:
    return Real(home / ".claude", home / ".10x", store)


def real_store(
    directory: Path, runs: list[tuple[str, str]], sessions: list[str]
) -> Path:
    """The columns of the kernel's runs and events tables the check reads."""
    store = directory / "kernel-v2.db"
    with sqlite3.connect(store) as db:
        _ = db.execute(
            "CREATE TABLE runs (id TEXT PRIMARY KEY, notes_dir TEXT NOT NULL)"
        )
        _ = db.execute(
            "CREATE TABLE events (position INTEGER PRIMARY KEY, session_id TEXT)"
        )
        _ = db.executemany("INSERT INTO runs VALUES (?, ?)", runs)
        _ = db.executemany(
            "INSERT INTO events (session_id) VALUES (?)", [(s,) for s in sessions]
        )
    return store


def new_sandbox(
    tmp_path: Path, files: dict[str, str], tools: Bundle | None = None
) -> Sandbox:
    root = tmp_path / "dryrun-test"
    root.mkdir()
    nowhere = Path("/nowhere")
    return create(
        root,
        tools or Bundle(nowhere, nowhere, nowhere, nowhere / "gh"),
        files,
        os.environ["PATH"],
    )


def git(sandbox: Sandbox, *args: str) -> str:
    return subprocess.run(
        ["git", *args], cwd=sandbox.repo, capture_output=True, text=True, check=True
    ).stdout
