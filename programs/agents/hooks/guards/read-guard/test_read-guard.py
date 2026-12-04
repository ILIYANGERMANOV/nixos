"""The read guard against real files and a real git repository.

`$DIR` in a table is the project, `$HOME` the home holding its skills.
"""

import os
import subprocess
import tempfile
from collections.abc import Iterator
from dataclasses import dataclass
from pathlib import Path

import bash_commands
import pytest
from agent_hook import Tool, Verdict
from guard_harness import (
    ALLOWED,
    BLOCKED,
    BROKEN_SHFMT,
    FAIL_OPEN_CASES,
    BrokenShfmt,
    Case,
    Decision,
    decision,
    guard_cases,
    guard_on,
    guard_on_broken,
    judge,
    reason,
    shell_event,
    tool_event,
)
from hypothesis import given, settings
from hypothesis import strategies as st

GUARD = os.environ["READ_GUARD"]
SOURCE = Path(__file__).with_name("read-guard.py")
LARGE = 9000  # Under the limit alone, over it together.
HUGE = 20000  # Over the limit alone.

type ToolInput = dict[str, int]

BASH_CASES: list[Case[str]] = [
    (BLOCKED, "a single large file is blocked", "cat huge"),
    (ALLOWED, "invalid Bash is allowed, whatever it names", "cat huge && ("),
    (ALLOWED, "a file under the limit is allowed", "cat big-a"),
    (ALLOWED, "small files read together are allowed", "cat small-a small-b"),
    (BLOCKED, "large files read together are blocked", "cat big-a big-b"),
    (BLOCKED, "a glob naming large files is blocked", "cat big-*"),
    (
        BLOCKED,
        "large files across chained cats are blocked",
        "cat big-a && cat -n big-b",
    ),
    (
        BLOCKED,
        "a large blob shown with another file is blocked",
        "git show HEAD:big-a; cat big-b",
    ),
    (
        BLOCKED,
        "git -C sizes blobs in that repository",
        "cd / && git -C $DIR show HEAD:big-a HEAD:big-a",
    ),
    (
        BLOCKED,
        "cd to an absolute path moves later reads",
        "cd $DIR/sub && cat big-c big-d",
    ),
    (
        BLOCKED,
        "cd to a relative path moves later reads",
        "cd sub && cat -n big-c; cat big-d",
    ),
    (
        ALLOWED,
        "small files after a relative cd are allowed",
        "cd sub && cat small-c small-d",
    ),
    (
        ALLOWED,
        "a cd to a missing directory is allowed",
        "cd nowhere && cat big-a big-b",
    ),
    (ALLOWED, "a commit without a path is not sized", "git show HEAD; cat big-b"),
    (
        BLOCKED,
        "missing files are skipped, the rest still count",
        "cat nope big-a big-b",
    ),
    (
        BLOCKED,
        "a path behind a denied directory is skipped, the rest still count",
        "cat big-a big-b locked/secret",
    ),
    (
        BLOCKED,
        "an over-long file name is skipped, the rest still count",
        "cat big-a big-b " + "x" * 300,
    ),
    (
        BLOCKED,
        "an unknown ~user is skipped, the rest still count",
        "cat big-a big-b ~nouser/file",
    ),
    (
        BLOCKED,
        "a ~name with no user is skipped, the rest still count",
        "cat big-a big-b ~backup.txt",
    ),
    (
        BLOCKED,
        "a cd to the previous directory keeps what was already sized",
        "cat big-a big-b; cd ~-",
    ),
    (BLOCKED, "a bare substitution is blocked", "echo $(cat huge)"),
    (BLOCKED, "a bare substitution in a word is blocked", "echo a$(cat huge)b"),
    (BLOCKED, "a bare substitution assigned is blocked", "x=$(cat huge)"),
    (BLOCKED, "a bare substitution exported is blocked", "export x=$(cat huge)"),
    (BLOCKED, "a bare substitution as a default is blocked", "echo ${x:-$(cat huge)}"),
    (BLOCKED, "a bare substitution as a here-string is blocked", "wc <<< $(cat huge)"),
    (BLOCKED, "a bare substitution in a pipeline is blocked", "echo $(cat huge) | wc"),
    (BLOCKED, "the last stage of a pipe in one is blocked", "echo $(ls | cat huge)"),
    (BLOCKED, "a nested bare substitution is blocked", "echo $(echo $(cat huge))"),
    (
        BLOCKED,
        "a blob in a bare substitution is blocked",
        "echo $(git show HEAD:big-a HEAD:big-a)",
    ),
    (
        BLOCKED,
        "a blob with git -C in a bare substitution is blocked",
        "echo $(git -C $DIR show HEAD:big-a HEAD:big-a)",
    ),
    (
        BLOCKED,
        "a cd in a bare substitution moves its reads",
        "echo $(cd sub && cat big-c big-d)",
    ),
    (ALLOWED, "a quoted substitution is allowed", 'gh pr edit --body "$(cat huge)"'),
    (ALLOWED, "a quoted substitution assigned is allowed", 'x="$(cat huge)"'),
    (ALLOWED, "a quoted default is allowed", 'echo "${x:-$(cat huge)}"'),
    (ALLOWED, "a backtick substitution is allowed", "x=`cat huge`"),
    (ALLOWED, "a process substitution is allowed", "diff <(cat huge) <(cat huge)"),
    (ALLOWED, "a substitution in a heredoc is allowed", "cat <<EOF\n$(cat huge)\nEOF"),
    (ALLOWED, "a pipe in a substitution is allowed", "x=$(cat huge | wc -l)"),
    (ALLOWED, "a redirect in a substitution is allowed", "x=$(cat huge > out)"),
    (ALLOWED, "other commands are allowed", "grep -n x big-a big-b huge"),
    (ALLOWED, "a heredoc write is allowed", "cat > out <<'EOF'\nbig-a big-b\nEOF"),
    (
        ALLOWED,
        "large files redirected to a file are allowed",
        "cat big-a big-b > combined",
    ),
    (
        ALLOWED,
        "large files appended to a file are allowed",
        "cat big-a big-b 2>/dev/null >> combined",
    ),
    (BLOCKED, "a stderr redirect still shows stdout", "cat big-a big-b 2>/dev/null"),
    (
        ALLOWED,
        "a heredoc body naming large reads is allowed",
        "cat <<EOF > notes\ncat big-a big-b\ngit show HEAD:big-a HEAD:big-a\nEOF\necho done",
    ),
    (
        BLOCKED,
        "reads after a heredoc body are still sized",
        "cat <<-EOF > notes\nbody\nEOF\ncat big-a big-b",
    ),
    (
        ALLOWED,
        "large files piped into a filter are allowed",
        "cat big-a big-b | grep -c x",
    ),
    (
        ALLOWED,
        "a blob piped into a filter is allowed",
        "git show HEAD:big-a HEAD:big-a | head",
    ),
    (
        ALLOWED,
        "large skill files read together are allowed",
        "cat ~/.claude/skills/big-skill/SKILL.md ~/.claude/skills/big-skill/references/ref.md",
    ),
    (
        ALLOWED,
        "a large skill reference is allowed",
        "cat ~/.claude/skills/big-skill/references/huge-ref.md",
    ),
    (
        ALLOWED,
        "a skill glob is allowed",
        "cd ~/.claude/skills/big-skill && cat SKILL.md references/*",
    ),
    (
        BLOCKED,
        "a skill file does not exempt another large file",
        "cat ~/.claude/skills/big-skill/SKILL.md big-a big-b",
    ),
    (
        BLOCKED,
        "a path that leaves the skills directory is sized",
        "cat ~/.claude/skills/../../work/big-a big-b",
    ),
    (
        ALLOWED,
        "instruction files read together are allowed",
        "cat AGENTS.md CLAUDE.md SKILL.md",
    ),
    (
        ALLOWED,
        "the agents' instruction prose is allowed",
        "cat repo-docs/instructions/agent.md repo-docs/instructions/lead.md",
    ),
    (
        ALLOWED,
        "a profile's instruction prose is allowed",
        "cat repo-docs/profiles/factory/agent.md repo-docs/profiles/factory/lead.md",
    ),
    (
        ALLOWED,
        "instruction files are exempt by basename anywhere",
        "cat repo-docs/CLAUDE.md repo-docs/SKILL.md",
    ),
    (
        ALLOWED,
        "skill references read together are allowed",
        "cat repo-docs/skills/custom/foo/references/a.md repo-docs/skills/bar/references/*.md",
    ),
    (ALLOWED, "a skill's source is allowed", "cat repo-docs/skills/bar/lib.py big-a"),
    (
        ALLOWED,
        "a nested skill file is allowed",
        "cat repo-docs/skills/bar/references/deep/nested.md big-a",
    ),
    (
        ALLOWED,
        "instruction blobs read together are allowed",
        "git show HEAD:repo-docs/CLAUDE.md HEAD:repo-docs/SKILL.md",
    ),
    (
        ALLOWED,
        "reference blobs read together are allowed",
        "git -C $DIR show HEAD:repo-docs/skills/custom/foo/references/a.md HEAD:repo-docs/skills/bar/references/b.md",
    ),
    (ALLOWED, "an exempt file leaves a small sibling allowed", "cat CLAUDE.md big-a"),
    (
        ALLOWED,
        "an instruction file is exempt by the name it was read under",
        "cat admin/CLAUDE.md big-a",
    ),
    (
        BLOCKED,
        "an exempt file does not exempt a source file over the limit",
        "cat CLAUDE.md huge",
    ),
    (BLOCKED, "a single large blob is blocked", "git show HEAD:huge"),
    (BLOCKED, "a cat after an assignment is blocked", "LC_ALL=C cat huge"),
    (ALLOWED, "a compound piped away is allowed", "{ cat huge; } | head"),
    (
        BLOCKED,
        "an exempt blob does not exempt a blob over the limit",
        "git show HEAD:repo-docs/CLAUDE.md HEAD:huge",
    ),
    (
        BLOCKED,
        "a skill file does not exempt a source file over the limit",
        "cat repo-docs/skills/bar/lib.py huge",
    ),
    (
        BLOCKED,
        "a file directly under skills is counted",
        "cat repo-docs/skills/default.nix big-a",
    ),
    (
        BLOCKED,
        "a directory that only ends in skills is counted",
        "cat repo-docs/notskills/bar/lib.py big-a",
    ),
    (
        BLOCKED,
        "a name that only ends like an instruction file is counted",
        "cat NOTCLAUDE.md big-a",
    ),
    (
        BLOCKED,
        "agent.md outside instructions or a profile is counted",
        "cat repo-docs/notes/agent.md big-a",
    ),
    (
        BLOCKED,
        "the retired factory-instructions.md is counted",
        "cat factory-instructions.md big-a",
    ),
]

# Shell prints of a tracked file, each to the screen at the top level.
TRACKED_PRINTS: list[tuple[str, str]] = [
    ("sed -n prints a tracked file", "sed -n 1,5p small-a"),
    ("sed --quiet prints a tracked file", "sed --quiet -e 1p small-a"),
    ("head prints a tracked file", "head small-a"),
    ("head -c prints a tracked file", "head -c 10 small-a"),
    ("tail prints a tracked file", "tail -n 5 small-a"),
    ("a cd moves where a print looks", "cd sub && head small-c"),
    ("a tracked file beside an untracked one is printed", "head small-b small-a"),
    ("sed -nf takes the next word as its script", "sed -nf x.sed small-a"),
    ("a tracked print is blocked whatever its size", "tail -n 1 huge"),
]

PRINT_CASES: list[Case[str]] = [
    *((BLOCKED, name, command) for name, command in TRACKED_PRINTS),
    (BLOCKED, "a print in a bare substitution is blocked", "echo $(head small-a)"),
    (ALLOWED, "sed without -n is allowed", "sed 's/a/b/' small-a"),
    (ALLOWED, "sed --in-place is allowed", "sed -n --in-place 1p small-a"),
    (ALLOWED, "sed -i with a suffix is allowed", "sed -n -i.bak 1p small-a"),
    (ALLOWED, "sed -ni edits in place", "sed -ni p small-a"),
    (ALLOWED, "sed's script word is no input file", "sed -n small-a small-b"),
    (ALLOWED, "a sed -f script file is no input", "sed -n -f script.sed small-b"),
    (ALLOWED, "a sed --file script is no input", "sed -n --file script.sed small-b"),
    (ALLOWED, "a print of an untracked file is allowed", "head small-b"),
    (ALLOWED, "an untracked log is allowed", "tail -n 50 build.log"),
    (ALLOWED, "a file outside any repository is allowed", "head $HOME/notes.md"),
    (ALLOWED, "tail -f is left to wait-guard", "tail -f small-a"),
    (ALLOWED, "a piped print is allowed", "sed -n 1,5p small-a | rg x"),
    (ALLOWED, "a redirected print is allowed", "head small-a > out"),
    (ALLOWED, "a quoted substitution of a print is allowed", 'x="$(head small-a)"'),
    (
        ALLOWED,
        "an untracked file named like a glob of a tracked one is allowed",
        "head 'a[*]b'",
    ),
]

READ_CASES: list[Case[tuple[str, ToolInput]]] = [
    (BLOCKED, "a whole Read of a large file is blocked", ("$DIR/huge", {})),
    (BLOCKED, "a relative Read resolves against cwd", ("huge", {})),
    (BLOCKED, "a dotfile named like an image is sized", ("..png", {})),
    (BLOCKED, "an offset alone does not bound a Read", ("huge", {"offset": 100})),
    (
        BLOCKED,
        "a Read that leaves a skill is sized",
        ("$DIR/repo-docs/skills/bar/../../../huge", {}),
    ),
    (
        ALLOWED,
        "a limited Read of a large file is allowed",
        ("$DIR/huge", {"limit": 100}),
    ),
    (ALLOWED, "a whole Read of a small file is allowed", ("$DIR/big-a", {})),
    (
        ALLOWED,
        "a Read of a large skill reference is allowed",
        ("$HOME/.claude/skills/big-skill/references/huge-ref.md", {}),
    ),
    (
        ALLOWED,
        "a Read of a large instruction file is allowed",
        ("$DIR/instructions/CLAUDE.md", {}),
    ),
    (ALLOWED, "a Read of an image is allowed", ("$DIR/huge.png", {})),
    (ALLOWED, "a Read of a PDF is allowed, in any case", ("$DIR/huge.PDF", {})),
    (ALLOWED, "a Read of a missing file is allowed", ("$DIR/nope", {})),
]

RAW_CASES: list[Case[str]] = [
    (ALLOWED, "a read without a path is allowed", tool_event(Tool.READ, {})),
]


@dataclass(frozen=True, slots=True)
class Project:
    home: Path
    root: Path

    def expand(self, text: str) -> str:
        return text.replace("$DIR", str(self.root)).replace("$HOME", str(self.home))

    def decide(self, event: str, guard: list[str] | None = None) -> Verdict:
        env = os.environ | {"HOME": str(self.home)}
        return judge([GUARD] if guard is None else guard, event, env)

    def shell(self, command: str, guard: list[str] | None = None) -> Verdict:
        return self.decide(shell_event(self.expand(command), cwd=str(self.root)), guard)

    def read(self, file_path: str, tool_input: ToolInput) -> Verdict:
        return self.decide(
            tool_event(
                Tool.READ,
                {"file_path": self.expand(file_path), **tool_input},
                cwd=str(self.root),
            )
        )


@guard_cases(BASH_CASES + PRINT_CASES)
def test_shell_call(project: Project, want: Decision, given: str) -> None:
    assert decision(project.shell(given)) == want


@settings(deadline=None)  # Each example runs the guard.
@given(
    st.sampled_from([command for _, command in TRACKED_PRINTS]),
    st.sampled_from(["| cat", "> out", "2>&1 | rg x"]),
)
def test_a_print_sent_elsewhere_is_allowed(
    project: Project, command: str, away: str
) -> None:
    assert decision(project.shell(f"{command} {away}")) == ALLOWED


@pytest.mark.parametrize(
    ("command", "fix"),
    [
        ("sed -n 3,7p small-a", "small-a offset=3 limit=5"),
        ("sed -n -e 4p small-a", "small-a offset=4 limit=1"),
        ("sed -n 7,3p small-a", "small-a offset=7 limit=1"),
        ("sed -n /x/p small-a", "small-a"),
        ("sed -n -f x.sed small-a", "small-a"),
        ("head small-a", "small-a offset=1 limit=10"),
        ("head -n 20 small-a", "small-a offset=1 limit=20"),
        ("head -n20 small-a", "small-a offset=1 limit=20"),
        ("head -20 small-a", "small-a offset=1 limit=20"),
        ("head --lines=20 small-a", "small-a offset=1 limit=20"),
        ("head -qn 3 small-a", "small-a offset=1 limit=3"),
        ("head -n -5 small-a", "small-a"),
        ("head -c 10 small-a", "small-a"),
        ("tail lines", "lines offset=21 limit=10"),
        ("tail -n 5 lines", "lines offset=26 limit=5"),
        ("tail -5 lines", "lines offset=26 limit=5"),
        ("tail --lines=5 lines", "lines offset=26 limit=5"),
        ("tail -qn 5 lines", "lines offset=26 limit=5"),
        ("tail -n +25 lines", "lines offset=25 limit=6"),
        ("tail -n 50 lines", "lines offset=1 limit=50"),
        ("sed -n '$p' lines", "lines offset=30 limit=1"),
        ("sed -n '28,$p' lines", "lines offset=28 limit=3"),
        ("cd sub && head -n 2 small-c", "sub/small-c offset=1 limit=2"),
    ],
)
def test_a_print_deny_names_the_read_to_make(
    project: Project, command: str, fix: str
) -> None:
    told = reason(project.shell(command))

    assert "Read tool" in told
    assert told.endswith(f"\nfix: Read {project.root}/{fix}")


@pytest.mark.parametrize(
    "command", ["sed -n /x/p huge", "head -n -5 huge", "tail -c 10 huge"]
)
def test_a_print_of_a_large_file_with_no_line_range_says_to_rg_first(
    project: Project, command: str
) -> None:
    huge = project.root / "huge"

    told = reason(project.shell(command))

    assert told.endswith(
        f"\nfix: rg -n <pattern> {huge}, then Read {huge} with offset and limit"
    )


def test_a_print_of_several_tracked_files_names_a_read_for_each(
    project: Project,
) -> None:
    told = reason(project.shell("sed -n 10,20p small-a small-b sub/small-c"))

    assert told.splitlines()[-2:] == [
        f"fix: Read {project.root}/small-a offset=10 limit=11",
        f"fix: Read {project.root}/sub/small-c offset=10 limit=11",
    ]


def test_a_print_deny_says_a_piped_print_is_no_read(project: Project) -> None:
    assert "piping" in reason(project.shell("head small-a"))


def test_a_print_of_a_note_under_tmp_is_allowed(project: Project) -> None:
    with tempfile.TemporaryDirectory(dir="/tmp") as tmp:
        note = Path(tmp) / "plan.md"
        _ = note.write_text("note\n")

        assert decision(project.shell(f"head {note}")) == ALLOWED


def test_a_print_check_runs_no_command_from_the_repository_config(
    project: Project, tmp_path: Path
) -> None:
    marker = tmp_path / "marker"
    repo = tmp_path / "repo"
    sized(1, repo, "tracked")
    commit(repo, "tracked")
    _ = subprocess.run(
        ["git", "config", "core.fsmonitor", f"touch {marker}"], cwd=repo, check=True
    )

    told = decision(project.shell(f"head {repo}/tracked"))

    assert (told, marker.exists()) == (BLOCKED, False)


@guard_cases(READ_CASES)
def test_read_call(
    project: Project, want: Decision, given: tuple[str, ToolInput]
) -> None:
    assert decision(project.read(*given)) == want


@guard_cases(RAW_CASES + FAIL_OPEN_CASES)
def test_raw_input(project: Project, want: Decision, given: str) -> None:
    assert decision(project.decide(given)) == want


def test_a_working_shfmt_blocks_on_the_runner_of_the_broken_ones(
    project: Project,
) -> None:
    verdict = project.shell("cat huge", guard_on(SOURCE, bash_commands.SHFMT))

    assert decision(verdict) == BLOCKED


@guard_cases(BROKEN_SHFMT)
def test_a_broken_shfmt_allows_a_large_read(
    project: Project, tmp_path: Path, want: Decision, given: BrokenShfmt
) -> None:
    verdict = project.shell("cat huge", guard_on_broken(SOURCE, given, tmp_path))

    assert decision(verdict) == want


def test_a_shell_deny_carries_the_hint(project: Project) -> None:
    assert "rg -n first" in reason(project.shell("cat big-a big-b"))


def test_a_read_deny_carries_the_hint(project: Project) -> None:
    assert "offset and limit" in reason(project.read("$DIR/huge", {}))


@pytest.fixture(scope="module")
def project(tmp_path_factory: pytest.TempPathFactory) -> Iterator[Project]:
    home = tmp_path_factory.mktemp("home")
    root = home / "work"
    sized(
        LARGE,
        root,
        "big-a",
        "big-b",
        "sub/big-c",
        "sub/big-d",
        "AGENTS.md",
        "CLAUDE.md",
        "SKILL.md",
        "factory-instructions.md",
        "NOTCLAUDE.md",
        "repo-docs/instructions/agent.md",
        "repo-docs/instructions/lead.md",
        "repo-docs/profiles/factory/agent.md",
        "repo-docs/profiles/factory/lead.md",
        "repo-docs/notes/agent.md",
        "admin/hm_CLAUDE.md",
        "skills-store/big-skill/SKILL.md",
        "skills-store/big-skill/references/ref.md",
        "repo-docs/AGENTS.md",
        "repo-docs/CLAUDE.md",
        "repo-docs/SKILL.md",
        "repo-docs/notskills/bar/lib.py",
        "repo-docs/skills/default.nix",
        "repo-docs/skills/custom/foo/references/a.md",
        "repo-docs/skills/bar/lib.py",
        "repo-docs/skills/bar/references/b.md",
        "repo-docs/skills/bar/references/deep/nested.md",
    )
    sized(
        HUGE,
        root,
        "huge",
        "huge.png",
        "huge.PDF",
        "..png",
        "instructions/CLAUDE.md",
        "skills-store/big-skill/references/huge-ref.md",
    )
    sized(1, root, "small-a", "small-b", "sub/small-c", "sub/small-d")
    sized(1, root, "script.sed", "axb", "a*b", "build.log")
    sized(1, home, "notes.md")
    _ = (root / "lines").write_text("line\n" * 30)
    (root / "admin/CLAUDE.md").symlink_to("hm_CLAUDE.md")
    skills = home / ".claude/skills"
    skills.mkdir(parents=True)
    (skills / "big-skill").symlink_to(root / "skills-store/big-skill")
    commit(
        root,
        "big-a",
        "small-a",
        "sub/small-c",
        "huge",
        "lines",
        "repo-docs",
        "script.sed",
        "axb",
    )
    locked = root / "locked"
    locked.mkdir(mode=0o000)
    yield Project(home, root)
    locked.chmod(0o755)


def sized(size: int, root: Path, *paths: str) -> None:
    for path in paths:
        file = root / path
        file.parent.mkdir(parents=True, exist_ok=True)
        _ = file.write_bytes(bytes(size))


def commit(root: Path, *paths: str) -> None:
    def git(*args: str) -> None:
        _ = subprocess.run(["git", *args], cwd=root, check=True)

    git("init", "--quiet")
    git("add", *paths)
    git(
        "-c",
        "user.name=check",
        "-c",
        "user.email=check@example.com",
        "commit",
        "--quiet",
        "-m",
        "init",
    )
