"""Where a dry run happens and what it must leave alone.

A sandbox is a directory holding the run's home, state store, tools, toy repo
and fake GitHub. Claude runs there with only its login dir real, since the
login lives nowhere else. The protected set is checked before and after: the
real config files by content hash, the real `~/.10x` by its top-level dirs,
and the real state store for any run or session of the sandbox."""

import hashlib
import sqlite3
import subprocess
from collections.abc import Collection, Iterable, Mapping, Sequence
from dataclasses import dataclass
from pathlib import Path
from typing import cast

from claude import SessionId

# What the dry run must never change in the real config dir, by content.
PROTECTED = ("settings.json", "CLAUDE.md", "skills", "agents", "hooks")
# What every Claude run changes in the real home, the login's own files, and so
# left out of the check: the PR lists them.
EXCLUDED = (
    ".claude.json",
    ".claude/.claude.json",
    ".claude/backups",
    ".claude/projects",
    ".claude/session-env",
    ".claude/sessions",
    ".claude/shell-snapshots",
    ".claude/plugins/store",
)
GIT_IDENTITY = {
    "GIT_AUTHOR_NAME": "dryrun",
    "GIT_AUTHOR_EMAIL": "dryrun@example.com",
    "GIT_COMMITTER_NAME": "dryrun",
    "GIT_COMMITTER_EMAIL": "dryrun@example.com",
}

# Relative path -> sha256 of its content.
type Snapshot = dict[str, str]


@dataclass(frozen=True)
class Sandbox:
    root: Path

    @property
    def home(self) -> Path:
        return self.root / "home"

    @property
    def state(self) -> Path:
        return self.root / "state"

    @property
    def bin(self) -> Path:
        return self.root / "bin"

    @property
    def repo(self) -> Path:
        return self.root / "repo"

    @property
    def origin(self) -> Path:
        return self.root / "origin.git"

    @property
    def gh(self) -> Path:
        return self.root / "gh"

    @property
    def tmp(self) -> Path:
        return self.root / "tmp"

    @property
    def env_file(self) -> Path:
        return self.root / "env.sh"


@dataclass(frozen=True)
class Bundle:
    """What the package bakes in from the branch build: its `state` and
    `state-hook`, rendered skills and agents, advice goldens and fake gh."""

    state_bin: Path
    files: Path
    goldens: Path
    gh: Path


def bundle(environ: Mapping[str, str]) -> Bundle:
    """Set by the package's wrapper: a missing one is a packaging bug."""
    return Bundle(
        state_bin=Path(environ["DRYRUN_STATE_BIN"]),
        files=Path(environ["DRYRUN_FILES"]),
        goldens=Path(environ["DRYRUN_GOLDENS"]),
        gh=Path(environ["DRYRUN_GH"]),
    )


@dataclass(frozen=True)
class Diff:
    changed: tuple[str, ...]
    added: tuple[str, ...]
    removed: tuple[str, ...]


@dataclass(frozen=True)
class Real:
    """The caller's own places the dry run must leave alone."""

    config_dir: Path
    tenx: Path
    store: Path


@dataclass(frozen=True)
class Guard:
    """The protected set as it stood before the run."""

    config: Snapshot
    runs: frozenset[str]


@dataclass(frozen=True)
class Check:
    """Breaches fail the dry run; notices are other sessions' work, printed."""

    breaches: tuple[str, ...]
    notices: tuple[str, ...]


def create(root: Path, tools: Bundle, files: Mapping[str, str], path: str) -> Sandbox:
    """A sandbox in the empty dir `root`: the bundle's `state`, `state-hook`
    and fake `gh` linked into its bin, so no mode reaches the system's, and a
    toy repo holding `files` on `main`, pushed to a bare origin. `path` is the
    system PATH the sandbox's own bin goes in front of."""
    sandbox = Sandbox(root)
    for directory in (
        sandbox.home,
        sandbox.state,
        sandbox.bin,
        sandbox.gh,
        sandbox.tmp,
        sandbox.repo,
    ):
        directory.mkdir()
    for name, target in linked(tools).items():
        (sandbox.bin / name).symlink_to(target)
    _ = sandbox.env_file.write_text(f'export PATH="{sandbox.bin}:$PATH"\n')
    git_env = env(sandbox, path, sandbox.home)
    _ = git(root, git_env, "init", "-q", "--bare", str(sandbox.origin))
    _ = git(sandbox.repo, git_env, "init", "-q", "-b", "main")
    for name, text in files.items():
        (sandbox.repo / name).parent.mkdir(parents=True, exist_ok=True)
        _ = (sandbox.repo / name).write_text(text)
    _ = git(sandbox.repo, git_env, "add", "-A")
    _ = git(sandbox.repo, git_env, "commit", "-q", "--allow-empty", "-m", "base")
    _ = git(sandbox.repo, git_env, "remote", "add", "origin", str(sandbox.origin))
    _ = git(sandbox.repo, git_env, "push", "-q", "-u", "origin", "main")
    return sandbox


def linked(tools: Bundle) -> dict[str, Path]:
    return {
        "state": tools.state_bin / "state",
        "state-hook": tools.state_bin / "state-hook",
        "gh": tools.gh,
    }


def env(sandbox: Sandbox, path: str, config_dir: Path) -> dict[str, str]:
    """The whole environment of a run in the sandbox, nothing inherited.

    `config_dir` is the real one: the login lives only there. `CLAUDE_ENV_FILE`
    puts the sandbox's tools first again in every Bash call, since the
    claude-factory wrapper prepends its installed `state` to PATH."""
    return {
        "HOME": str(sandbox.home),
        "XDG_STATE_HOME": str(sandbox.state),
        "CLAUDE_CONFIG_DIR": str(config_dir),
        "CLAUDE_CODE_DISABLE_AUTO_MEMORY": "1",
        "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC": "1",
        "CLAUDE_CODE_TMPDIR": str(sandbox.tmp),
        "TMPDIR": str(sandbox.tmp),
        "CLAUDE_ENV_FILE": str(sandbox.env_file),
        "DRYRUN_GH_DIR": str(sandbox.gh),
        "GIT_CONFIG_NOSYSTEM": "1",
        **GIT_IDENTITY,
        "PATH": f"{sandbox.bin}:{path}",
    }


def guard(real: Real) -> Guard:
    return Guard(snapshot(real.config_dir), run_dirs(real.tenx))


def check(
    before: Guard, real: Real, root: Path, sessions: Collection[SessionId]
) -> Check:
    """The protected set after a run against `before`. A new `~/.10x` dir is a
    breach only when it names the sandbox: live sessions write there too."""
    tenx = real.tenx
    config = diff(before.config, snapshot(real.config_dir))
    new_runs = sorted(run_dirs(tenx) - before.runs)
    ours = [name for name in new_runs if mentions(tenx / name, str(root))]
    return Check(
        breaches=(
            *(f"changed {path}" for path in config.changed),
            *(f"added {path}" for path in config.added),
            *(f"removed {path}" for path in config.removed),
            *(f"new {tenx / name} names the sandbox" for name in ours),
            *store_breaches(real.store, root, sessions),
        ),
        notices=tuple(
            f"new {tenx / name}, not the sandbox's"
            for name in new_runs
            if name not in ours
        ),
    )


def snapshot(config_dir: Path) -> Snapshot:
    """The protected files under `config_dir` by content, through links: the
    skills are links into the Nix store."""
    return {
        str(file.relative_to(config_dir)): hashlib.sha256(file.read_bytes()).hexdigest()
        for name in PROTECTED
        for file in files(config_dir / name)
    }


def diff(before: Snapshot, after: Snapshot) -> Diff:
    return Diff(
        changed=tuple(
            sorted(
                path
                for path in before.keys() & after.keys()
                if before[path] != after[path]
            )
        ),
        added=tuple(sorted(after.keys() - before.keys())),
        removed=tuple(sorted(before.keys() - after.keys())),
    )


def store_breaches(
    store: Path, root: Path, sessions: Collection[SessionId]
) -> Iterable[str]:
    """Runs with notes under the sandbox, and events of its sessions, in the
    real store. Read-only: the store belongs to live sessions."""
    if not store.exists():
        return ()
    with sqlite3.connect(f"{store.as_uri()}?mode=ro", uri=True) as db:
        runs = cast(
            "list[tuple[str]]",
            db.execute(
                "SELECT id FROM runs WHERE substr(notes_dir, 1, ?) = ?",
                (len(str(root)), str(root)),
            ).fetchall(),
        )
        marks = ",".join("?" * len(sessions))
        events = cast(
            "list[tuple[str]]",
            db.execute(
                f"SELECT DISTINCT session_id FROM events WHERE session_id IN ({marks})",  # noqa: S608 - only placeholders
                tuple(sessions),
            ).fetchall(),
        )
    return (
        *(f"real store holds run {run} of the sandbox" for (run,) in runs),
        *(f"real store holds events of session {session}" for (session,) in events),
    )


def files(path: Path) -> Iterable[Path]:
    if path.is_dir():
        return (
            folder / name
            for folder, _, names in path.walk(follow_symlinks=True)
            for name in names
        )
    return (path,) if path.is_file() else ()


def run_dirs(tenx: Path) -> frozenset[str]:
    return (
        frozenset(entry.name for entry in tenx.iterdir())
        if tenx.is_dir()
        else frozenset()
    )


def mentions(directory: Path, text: str) -> bool:
    return any(text in file.read_text(errors="replace") for file in files(directory))


def git(cwd: Path, git_env: Mapping[str, str], *args: str) -> str:
    return stdout(["git", *args], cwd, git_env)


def stdout(command: Sequence[str], cwd: Path, run_env: Mapping[str, str]) -> str:
    """A command's output; it failing is a harness bug, so it throws."""
    return subprocess.run(
        command, cwd=cwd, env=dict(run_env), capture_output=True, text=True, check=True
    ).stdout
