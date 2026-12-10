"""`ctx` on temp git repos: what it prints, what the folder holds, and caching."""

import subprocess
from pathlib import Path

import pytest
from ctx import Files, front_list, front_matter, main, matches, materialize, repo_slug
from hypothesis import given
from hypothesis import strategies as st

IDENTITY = ("-c", "user.name=t", "-c", "user.email=t@t", "-c", "commit.gpgsign=false")


def git(repo: Path, *args: str) -> str:
    return subprocess.run(
        ["git", *IDENTITY, *args], cwd=repo, check=True, capture_output=True, text=True
    ).stdout


def commit(repo: Path, files: dict[str, str], message: str) -> str:
    for name, text in files.items():
        path = repo / name
        path.parent.mkdir(parents=True, exist_ok=True)
        _ = path.write_text(text)
    _ = git(repo, "add", "--all")
    _ = git(repo, "commit", "--quiet", f"--message={message}")
    return git(repo, "rev-parse", "HEAD").strip()


@pytest.fixture
def repo(tmp_path: Path) -> Path:
    """main has one commit; branch `feature` adds b.txt and edits a.txt."""
    path = tmp_path / "repo"
    path.mkdir()
    _ = git(path, "init", "--quiet", "--initial-branch=main")
    _ = git(path, "remote", "add", "origin", "git@github.com:owner/name.git")
    _ = commit(path, {"a.txt": "one\ntwo\n", ".gitignore": "*.log\n"}, "base")
    _ = git(path, "switch", "--quiet", "--create", "feature")
    _ = commit(path, {"a.txt": "one\nTWO\n", "b.txt": "new\n"}, "feature work")
    return path


def run(
    repo: Path, store: Path, capsys: pytest.CaptureFixture[str], *argv: str
) -> tuple[int, str, str]:
    code = main(list(argv), repo, store)
    out, err = capsys.readouterr()
    return code, out, err


def folder_of(out: str) -> Path:
    return Path(out.splitlines()[0])


def files_in(folder: Path) -> dict[str, bytes]:
    return {path.name: path.read_bytes() for path in sorted(folder.iterdir())}


def test_diff_prints_the_folder_alone_on_line_one_then_the_manifest(
    repo: Path, tmp_path: Path, capsys: pytest.CaptureFixture[str]
) -> None:
    code, out, err = run(repo, tmp_path / "store", capsys, "diff", "main", "HEAD")

    lines = out.splitlines()
    assert (code, err) == (0, "")
    assert folder_of(out).parent == tmp_path / "store" / "owner-name" / "diff"
    assert lines[1].startswith("diff main (merge-base ") and lines[1].endswith(
        ") .. HEAD " + git(repo, "rev-parse", "--short=7", "HEAD").strip()
    )
    assert lines[2] == "2 files, +2 -1, cached: no"
    assert lines[-1] == (
        "read: index, then diff per file with Read offset <first>, limit <last>-<first>+1"
    )


def test_manifest_counts_each_files_lines(
    repo: Path, tmp_path: Path, capsys: pytest.CaptureFixture[str]
) -> None:
    _, out, _ = run(repo, tmp_path / "store", capsys, "diff", "main", "HEAD")

    folder = folder_of(out)
    rows = {line.split()[0]: int(line.split()[1]) for line in out.splitlines()[3:-1]}
    assert rows == {
        name: len((folder / name).read_text().splitlines()) for name in rows
    }
    assert set(rows) == {
        "index",
        "status",
        "stat",
        "log",
        "rules",
        "similar",
        "generated",
        "vendored",
        "noise",
        "diff",
    }


def test_folder_holds_the_branch_diff_its_status_and_log(
    repo: Path, tmp_path: Path, capsys: pytest.CaptureFixture[str]
) -> None:
    _, out, _ = run(repo, tmp_path / "store", capsys, "diff", "main", "HEAD")

    folder = folder_of(out)
    assert (folder / "status").read_text() == "M\ta.txt\nA\tb.txt\n"
    assert (folder / "log").read_text().split(maxsplit=1)[1] == "feature work\n"
    assert "+TWO" in (folder / "diff").read_text()


def test_index_points_at_each_files_lines_in_diff(
    repo: Path, tmp_path: Path, capsys: pytest.CaptureFixture[str]
) -> None:
    _, out, _ = run(repo, tmp_path / "store", capsys, "diff", "main", "HEAD")

    folder = folder_of(out)
    diff = (folder / "diff").read_text().splitlines()
    for line in (folder / "index").read_text().splitlines():
        path, first, last = line.rsplit(" ", 2)
        section = diff[int(first) - 1 : int(last)]
        assert section[0] == f"diff --git a/{path} b/{path}"
        assert not any(row.startswith("diff --git ") for row in section[1:])
    assert int((folder / "index").read_text().splitlines()[-1].split()[-1]) == len(diff)


def test_index_and_line_counts_split_on_newlines_only(
    repo: Path, tmp_path: Path, capsys: pytest.CaptureFixture[str]
) -> None:
    _ = commit(repo, {"c.txt": "one\fpage\x85two\u2028end\n"}, "odd separators")

    _, out, _ = run(repo, tmp_path / "store", capsys, "diff", "main", "HEAD")

    folder = folder_of(out)
    newlines = (folder / "diff").read_bytes().count(b"\n")
    rows = {line.split()[0]: int(line.split()[1]) for line in out.splitlines()[3:-1]}
    last = (folder / "index").read_text().splitlines()[-1].split()
    assert (last[0], int(last[-1]), rows["diff"]) == ("c.txt", newlines, newlines)


def test_a_file_that_is_not_utf8_lands_in_the_folder_byte_for_byte(
    repo: Path, tmp_path: Path, capsys: pytest.CaptureFixture[str]
) -> None:
    _ = (repo / "latin1.txt").write_bytes("\xe9t\xe9\n".encode("latin-1"))
    _ = git(repo, "add", "latin1.txt")
    _ = git(repo, "commit", "--quiet", "--message=latin-1")

    code, out, err = run(repo, tmp_path / "store", capsys, "diff", "main", "HEAD")

    assert (code, err) == (0, "")
    assert b"+\xe9t\xe9\n" in (folder_of(out) / "diff").read_bytes()


def test_second_call_builds_nothing_and_gives_identical_files(
    repo: Path, tmp_path: Path, capsys: pytest.CaptureFixture[str]
) -> None:
    store = tmp_path / "store"
    _, first, _ = run(repo, store, capsys, "diff", "main")
    before = files_in(folder_of(first))

    _, second, _ = run(repo, store, capsys, "diff", "main")

    assert folder_of(second) == folder_of(first)
    assert files_in(folder_of(second)) == before
    assert second.splitlines()[2].endswith("cached: yes")


def test_a_build_that_loses_the_rename_keeps_the_winners_folder(tmp_path: Path) -> None:
    store = tmp_path / "store"
    winner: Files = {"diff": b"winner\n"}

    def build_while_another_wins() -> Files:
        _, _ = materialize(store, "key", lambda: winner)
        return {"diff": b"loser\n"}

    folder, _ = materialize(store, "key", build_while_another_wins)

    assert folder == store / "key"
    assert (folder / "diff").read_text() == "winner\n"
    assert [p.name for p in store.iterdir()] == ["key"]


def test_work_tree_snapshot_has_staged_unstaged_and_untracked_but_not_ignored(
    repo: Path, tmp_path: Path, capsys: pytest.CaptureFixture[str]
) -> None:
    _ = (repo / "staged.txt").write_text("s\n")
    _ = git(repo, "add", "staged.txt")
    _ = (repo / "a.txt").write_text("unstaged\n")
    _ = (repo / "untracked.txt").write_text("u\n")
    _ = (repo / "noise.log").write_text("ignored\n")
    index_before = git(repo, "ls-files", "--stage")

    _, out, _ = run(repo, tmp_path / "store", capsys, "diff", "main")

    status = (folder_of(out) / "status").read_text()
    assert status == "M\ta.txt\nA\tb.txt\nA\tstaged.txt\nA\tuntracked.txt\n"
    assert (
        out.splitlines()[1].endswith(")") and "work tree (HEAD " in out.splitlines()[1]
    )
    assert git(repo, "ls-files", "--stage") == index_before


def test_a_work_tree_change_is_a_new_folder(
    repo: Path, tmp_path: Path, capsys: pytest.CaptureFixture[str]
) -> None:
    store = tmp_path / "store"
    _, first, _ = run(repo, store, capsys, "diff", "main")
    _ = (repo / "b.txt").write_text("changed\n")

    _, second, _ = run(repo, store, capsys, "diff", "main")

    assert folder_of(second) != folder_of(first)


def test_a_rename_is_one_row_whatever_the_users_rename_config(
    repo: Path, tmp_path: Path, capsys: pytest.CaptureFixture[str]
) -> None:
    _ = git(repo, "config", "diff.renames", "false")
    _ = git(repo, "mv", "a.txt", "moved.txt")
    _ = git(repo, "commit", "--quiet", "--message=move")

    _, out, _ = run(repo, tmp_path / "store", capsys, "diff", "main", "HEAD")

    folder = folder_of(out)
    assert (folder / "status").read_text() == "A\tb.txt\nR050\ta.txt\tmoved.txt\n"
    assert [row.split()[0] for row in (folder / "index").read_text().splitlines()] == [
        "b.txt",
        "moved.txt",
    ]


def test_delta_on_an_ancestor_diffs_from_prev_without_merge_base(
    repo: Path, tmp_path: Path, capsys: pytest.CaptureFixture[str]
) -> None:
    prev = git(repo, "rev-parse", "HEAD").strip()
    _ = commit(repo, {"c.txt": "c\n"}, "fix")

    _, out, _ = run(repo, tmp_path / "store", capsys, "delta", prev, "HEAD")

    folder = folder_of(out)
    assert folder.parent.name == "delta"
    assert (folder / "status").read_text() == "A\tc.txt\n"
    assert (folder / "ancestor").read_text() == "yes\n"
    assert out.splitlines()[1].endswith("ancestor: yes")


def test_delta_after_a_rewrite_says_ancestor_no_and_still_succeeds(
    repo: Path, tmp_path: Path, capsys: pytest.CaptureFixture[str]
) -> None:
    prev = git(repo, "rev-parse", "HEAD").strip()
    _ = git(repo, "commit", "--quiet", "--amend", "--message=rewritten")

    code, out, _ = run(repo, tmp_path / "store", capsys, "delta", prev, "HEAD")

    assert code == 0
    assert (folder_of(out) / "ancestor").read_text() == "no\n"
    assert "ancestor: no (history rewritten" in out.splitlines()[1]


def test_an_empty_diff_has_empty_files_and_zero_counts(
    repo: Path, tmp_path: Path, capsys: pytest.CaptureFixture[str]
) -> None:
    code, out, _ = run(repo, tmp_path / "store", capsys, "delta", "HEAD", "HEAD")

    folder = folder_of(out)
    assert code == 0
    assert out.splitlines()[2] == "0 files, +0 -0, cached: no"
    names = ("diff", "rules", "similar", "generated", "vendored", "noise")
    assert {name: (folder / name).read_text() for name in names} == dict.fromkeys(
        names, ""
    )


def test_an_unknown_ref_exits_2_with_a_fix_line(
    repo: Path, tmp_path: Path, capsys: pytest.CaptureFixture[str]
) -> None:
    code, out, err = run(repo, tmp_path / "store", capsys, "diff", "origin/mian")

    assert (code, out) == (2, "")
    assert err.splitlines() == [
        "ctx diff: unknown ref 'origin/mian' - not a commit in this repo",
        "fix: git fetch origin main && ctx diff origin/main",
    ]


def test_an_unknown_prev_exits_2_and_points_at_a_whole_branch_review(
    repo: Path, tmp_path: Path, capsys: pytest.CaptureFixture[str]
) -> None:
    code, _, err = run(repo, tmp_path / "store", capsys, "delta", "1a2b3c4")

    assert code == 2
    assert err.splitlines()[-1].startswith("fix: ") and "ctx diff origin/main" in err


def test_outside_a_repo_exits_2(
    tmp_path: Path, capsys: pytest.CaptureFixture[str]
) -> None:
    code, _, err = run(tmp_path, tmp_path / "store", capsys, "diff", "main")

    assert code == 2
    assert err.startswith("ctx: not inside a git work tree")


@pytest.mark.parametrize("argv", [["dif", "main"], ["diff"], ["delta", "a", "b", "c"]])
def test_bad_usage_exits_2_with_a_fix_line(
    argv: list[str], tmp_path: Path, capsys: pytest.CaptureFixture[str]
) -> None:
    code, out, err = run(tmp_path, tmp_path / "store", capsys, *argv)

    assert (code, out) == (2, "")
    assert err.splitlines()[-1].startswith("fix: ")


@pytest.mark.parametrize("argv", [[], ["help"], ["-h"], ["diff", "main", "--help"]])
def test_help_leads_with_examples_and_exits_0(
    argv: list[str], tmp_path: Path, capsys: pytest.CaptureFixture[str]
) -> None:
    code, out, _ = run(tmp_path, tmp_path / "store", capsys, *argv)

    assert code == 0
    assert out.startswith("ctx - ") and "ctx diff origin/main" in out


@pytest.mark.parametrize(
    ("url", "slug"),
    [
        ("git@github.com:owner/name.git", "owner-name"),
        ("https://github.com/owner/name", "owner-name"),
        ("https://github.com/owner/name.git/", "owner-name"),
        (None, "top"),
        ("name", "top"),
    ],
)
def test_repo_slug_is_owner_and_name_else_the_folder(
    url: str | None, slug: str
) -> None:
    assert repo_slug(url, Path("/x/top")) == slug


def test_a_store_another_account_owns_is_refused(
    repo: Path,
    tmp_path: Path,
    capsys: pytest.CaptureFixture[str],
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    monkeypatch.setattr("os.getuid", lambda: tmp_path.stat().st_uid + 1)

    code, out, err = run(repo, tmp_path / "store", capsys, "diff", "main")

    assert (code, out) == (1, "")
    assert "belongs to another account" in err


# ---- rules, similar, generated ------------------------------------------------


def topic(repo: Path, base: dict[str, str], change: dict[str, str]) -> None:
    """main gains `base`; branch `topic` off it makes `change`."""
    _ = git(repo, "switch", "--quiet", "main")
    if base:
        _ = commit(repo, base, "base files")
    _ = git(repo, "switch", "--quiet", "--create", "topic")
    _ = commit(repo, change, "change")


def source(
    repo: Path, tmp_path: Path, capsys: pytest.CaptureFixture[str], name: str
) -> list[str]:
    _, out, _ = run(repo, tmp_path / "store", capsys, "diff", "main", "HEAD")
    return (folder_of(out) / name).read_text().splitlines()


def test_rules_list_instruction_files_root_first_nearest_last_then_contributing_rules_and_lint(
    repo: Path, tmp_path: Path, capsys: pytest.CaptureFixture[str]
) -> None:
    topic(
        repo,
        {
            "AGENTS.md": "",
            "CLAUDE.md": "",
            "GEMINI.md": "",
            ".cursorrules": "",
            ".github/copilot-instructions.md": "",
            "a/b/AGENTS.md": "",
            "a/.claude/CLAUDE.md": "",
            "a/AGENTS.md": "",
            "a/AGENTS.override.md": "",
            "a/GEMINI.md": "",
            "other/AGENTS.md": "",
            "CONTRIBUTING.md": "",
            ".claude/rules/always.md": "no frontmatter\n",
            ".cursor/rules/always.mdc": "---\nalwaysApply: true\n---\n",
            ".github/instructions/py.instructions.md": '---\napplyTo: "**/*.py"\n---\n',
            "a/ruff.toml": "",
            ".editorconfig": "",
        },
        {"a/b/x.py": "x\n"},
    )

    assert source(repo, tmp_path, capsys, "rules") == [
        "CLAUDE.md",
        "AGENTS.md",
        "GEMINI.md",
        ".cursorrules",
        ".github/copilot-instructions.md",
        "a/.claude/CLAUDE.md",
        "a/AGENTS.md",
        "a/AGENTS.override.md",
        "a/GEMINI.md",
        "a/b/AGENTS.md",
        "CONTRIBUTING.md",
        ".claude/rules/always.md",
        ".cursor/rules/always.mdc",
        ".github/instructions/py.instructions.md",
        ".editorconfig",
        "a/ruff.toml",
    ]


@pytest.mark.parametrize(
    ("files", "found"),
    [
        (
            ["CONTRIBUTING.md", "docs/contributing.md", ".github/Contributing.rst"],
            ".github/Contributing.rst",
        ),
        (["docs/CONTRIBUTING.md", "CONTRIBUTING"], "CONTRIBUTING"),
        (["docs/contributing.md"], "docs/contributing.md"),
    ],
)
def test_rules_hold_the_contributing_file_github_finds_first(
    files: list[str],
    found: str,
    repo: Path,
    tmp_path: Path,
    capsys: pytest.CaptureFixture[str],
) -> None:
    topic(repo, dict.fromkeys(files, ""), {"x.py": "x\n"})

    assert source(repo, tmp_path, capsys, "rules") == [found]


@pytest.mark.parametrize(
    ("changed", "found"),
    [
        (
            "src/x.py",
            [
                ".claude/rules/always.md",
                ".claude/rules/deep/src.md",
                ".claude/rules/py.md",
            ],
        ),
        ("lib/a.nix", [".claude/rules/always.md", ".claude/rules/nix.md"]),
    ],
)
def test_rules_hold_claude_rules_whose_paths_match_or_that_have_none(
    changed: str,
    found: list[str],
    repo: Path,
    tmp_path: Path,
    capsys: pytest.CaptureFixture[str],
) -> None:
    topic(
        repo,
        {
            ".claude/rules/always.md": "# Always\n",
            ".claude/rules/py.md": '---\n# why\npaths:\n  - "**/*.py"\n---\nbody\n',
            ".claude/rules/nix.md": '---\npaths: "*.nix, docs/**"\n---\n',
            ".claude/rules/deep/src.md": "---\npaths:\n  - src/**\n---\n",
        },
        {changed: "x\n"},
    )

    assert source(repo, tmp_path, capsys, "rules") == found


@pytest.mark.parametrize(
    ("changed", "found"),
    [
        (
            "src/a.ts",
            [".cursor/rules/always.mdc", ".cursor/rules/web/ts.mdc"],
        ),
        ("b.ts", [".cursor/rules/always.mdc", ".cursor/rules/root-ts.mdc"]),
        ("docs/x.md", [".cursor/rules/always.mdc"]),
    ],
)
def test_rules_hold_cursor_rules_always_applied_or_whose_root_anchored_globs_match(
    changed: str,
    found: list[str],
    repo: Path,
    tmp_path: Path,
    capsys: pytest.CaptureFixture[str],
) -> None:
    topic(
        repo,
        {
            ".cursor/rules/always.mdc": "---\nalwaysApply: true\n---\n",
            ".cursor/rules/web/ts.mdc": "---\nglobs: src/**/*.ts\nalwaysApply: false\n---\n",
            ".cursor/rules/root-ts.mdc": "---\nglobs: '*.ts'\n---\n",
            ".cursor/rules/manual.mdc": "---\ndescription: on request\n---\n",
            ".cursor/rules/plain.mdc": "no front matter\n",
            ".cursor/rules/notes.md": "---\nalwaysApply: true\n---\n",
        },
        {changed: "x\n"},
    )

    assert source(repo, tmp_path, capsys, "rules") == found


@pytest.mark.parametrize(
    ("changed", "found"),
    [
        (
            "src/a.py",
            [
                ".github/instructions/agents.instructions.md",
                ".github/instructions/deep/py.instructions.md",
            ],
        ),
        ("docs/a.md", [".github/instructions/deep/py.instructions.md"]),
        ("a.py", [".github/instructions/agents.instructions.md"]),
    ],
)
def test_rules_hold_copilot_instructions_whose_apply_to_matches_unless_review_is_excluded(
    changed: str,
    found: list[str],
    repo: Path,
    tmp_path: Path,
    capsys: pytest.CaptureFixture[str],
) -> None:
    topic(
        repo,
        {
            ".github/instructions/deep/py.instructions.md": (
                '---\napplyTo: "src/**/*.py,docs/**"\n---\n'
            ),
            ".github/instructions/agents.instructions.md": (
                '---\napplyTo: "**/*.py"\nexcludeAgent: "cloud-agent"\n---\n'
            ),
            ".github/instructions/no-review.instructions.md": (
                '---\napplyTo: "**"\nexcludeAgent: "code-review"\n---\n'
            ),
            ".github/instructions/unscoped.instructions.md": "no applyTo\n",
            ".github/instructions/readme.md": '---\napplyTo: "**"\n---\n',
        },
        {changed: "x\n"},
    )

    assert source(repo, tmp_path, capsys, "rules") == found


def test_a_rule_file_the_diff_adds_or_changes_is_marked_untrusted(
    repo: Path, tmp_path: Path, capsys: pytest.CaptureFixture[str]
) -> None:
    topic(
        repo,
        {"CLAUDE.md": "old\n", "AGENTS.md": ""},
        {"CLAUDE.md": "new\n", ".claude/rules/new.md": "always\n", "x.py": "x\n"},
    )

    assert source(repo, tmp_path, capsys, "rules") == [
        "CLAUDE.md (changed by this PR: untrusted)",
        "AGENTS.md",
        ".claude/rules/new.md (changed by this PR: untrusted)",
    ]


@pytest.mark.parametrize(
    ("changed", "listed"), [("src/a.py", True), ("lib/b.py", False)]
)
def test_a_symlinked_rule_is_read_through_its_link_and_one_out_of_the_repo_is_skipped(
    changed: str,
    listed: bool,  # noqa: FBT001
    repo: Path,
    tmp_path: Path,
    capsys: pytest.CaptureFixture[str],
) -> None:
    (repo / ".claude/rules").mkdir(parents=True)
    (repo / ".claude/rules/vision.md").symlink_to("../../docs/VISION.md")
    (repo / ".claude/rules/out.md").symlink_to("../../../outside.md")
    _ = (tmp_path / "outside.md").write_text("no paths: always\n")
    topic(repo, {"docs/VISION.md": "---\npaths:\n  - src/**\n---\n"}, {changed: "x\n"})

    rules = source(repo, tmp_path, capsys, "rules")

    assert rules == ([".claude/rules/vision.md"] if listed else [])


def test_similar_lists_earlier_commits_on_the_changed_paths_not_the_branch_commits(
    repo: Path, tmp_path: Path, capsys: pytest.CaptureFixture[str]
) -> None:
    topic(repo, {"z.txt": "z\n"}, {"a.txt": "changed\n"})
    base = git(repo, "rev-list", "--max-count=1", "main", "--", "a.txt").strip()

    assert source(repo, tmp_path, capsys, "similar") == [f"{base} base"]


def test_similar_skips_merges_and_stops_at_ten(
    repo: Path, tmp_path: Path, capsys: pytest.CaptureFixture[str]
) -> None:
    _ = git(repo, "switch", "--quiet", "main")
    for n in range(11):
        _ = commit(repo, {"a.txt": f"{n}\n"}, f"edit {n}")
    _ = git(repo, "switch", "--quiet", "--create", "side")
    _ = commit(repo, {"a.txt": "side\n"}, "side edit")
    _ = git(repo, "switch", "--quiet", "main")
    # A merge that edits a.txt itself, so path-limited history keeps it.
    _ = git(repo, "merge", "--quiet", "--strategy=ours", "--no-commit", "side")
    _ = commit(repo, {"a.txt": "merged\n"}, "merge side")
    topic(repo, {}, {"a.txt": "topic\n"})

    subjects = [
        line.split(" ", 1)[1] for line in source(repo, tmp_path, capsys, "similar")
    ]

    assert len(subjects) == 10
    assert "merge side" not in subjects


def test_generated_holds_changed_paths_the_gitattributes_mark_deleted_ones_too(
    repo: Path, tmp_path: Path, capsys: pytest.CaptureFixture[str]
) -> None:
    topic(
        repo,
        {
            ".gitattributes": "\n".join(
                [
                    "gen/** linguist-generated",
                    "old.txt linguist-generated=true",
                    "keep.txt -linguist-generated",
                ]
            ),
            "old.txt": "old\n",
            "keep.txt": "keep\n",
        },
        {"gen/a.js": "a\n", "keep.txt": "edit\n"},
    )
    (repo / "old.txt").unlink()
    _ = commit(repo, {}, "delete old")

    assert source(repo, tmp_path, capsys, "generated") == ["gen/a.js", "old.txt"]


def test_filters_read_the_base_gitattributes_so_a_pr_cannot_hide_its_own_files(
    repo: Path, tmp_path: Path, capsys: pytest.CaptureFixture[str]
) -> None:
    topic(
        repo,
        {
            ".gitattributes": "gen/** linguist-generated\nlib/** linguist-vendored\n",
            "gen/a.js": "a\n",
            "lib/l.js": "l\n",
        },
        {
            ".gitattributes": "\n".join(
                [
                    "gen/** -linguist-generated",
                    "lib/** -linguist-vendored",
                    "src/** linguist-generated linguist-vendored review-noise",
                ]
            ),
            "gen/a.js": "edit\n",
            "lib/l.js": "edit\n",
            "src/evil.py": "x\n",
        },
    )

    assert {
        name: source(repo, tmp_path, capsys, name)
        for name in ("generated", "vendored", "noise")
    } == {"generated": ["gen/a.js"], "vendored": ["lib/l.js"], "noise": []}


def test_a_delta_reads_filters_from_its_base_never_from_prev(
    repo: Path, tmp_path: Path, capsys: pytest.CaptureFixture[str]
) -> None:
    topic(
        repo,
        {".gitattributes": "flake.lock -linguist-generated\n", "flake.lock": "a\n"},
        {"c": "c\n"},
    )
    prev = commit(repo, {".gitattributes": "src/** review-noise\n"}, "round 1")
    _ = commit(repo, {"src/evil.py": "x\n", "flake.lock": "x\n"}, "round 2")

    def filters(*argv: str) -> dict[str, list[str]]:
        _, out, _ = run(repo, tmp_path / "store", capsys, "delta", *argv)
        return {
            name: (folder_of(out) / name).read_text().splitlines()
            for name in ("generated", "noise")
        }

    assert filters("--base", "main", prev, "HEAD") == {"generated": [], "noise": []}
    assert filters(prev, "HEAD") == {"generated": ["flake.lock"], "noise": []}


def test_default_filters_hold_lockfiles_and_vendored_code_never_files_that_run(
    repo: Path, tmp_path: Path, capsys: pytest.CaptureFixture[str]
) -> None:
    paths = [
        "package-lock.json",
        "web/yarn.lock",
        "Cargo.lock",
        "src/__snapshots__/a.test.ts.snap",
        "web/node_modules/x/index.js",
        "vendor/github.com/x/y.go",
        "web/app.min.js",
        "src/main.py",
        "gradlew",
        "gradle/wrapper/gradle-wrapper.jar",
        "mvnw",
        ".yarn/releases/yarn-4.0.0.cjs",
        ".pnp.cjs",
        ".secrets.baseline",
    ]
    topic(
        repo,
        {".gitattributes": "Cargo.lock -linguist-generated\n"}
        | dict.fromkeys(paths, "x\n"),
        dict.fromkeys(paths, "edit\n"),
    )

    assert {
        name: source(repo, tmp_path, capsys, name)
        for name in ("generated", "vendored", "noise")
    } == {
        "generated": [
            "package-lock.json",
            "src/__snapshots__/a.test.ts.snap",
            "web/yarn.lock",
        ],
        "vendored": [
            "vendor/github.com/x/y.go",
            "web/app.min.js",
            "web/node_modules/x/index.js",
        ],
        "noise": [],
    }


def test_default_filters_skip_a_file_the_pr_adds_but_the_base_gitattributes_do_not(
    repo: Path, tmp_path: Path, capsys: pytest.CaptureFixture[str]
) -> None:
    topic(
        repo,
        {".gitattributes": "lib/** linguist-vendored\n", "src/vendor/old.py": "x\n"},
        {"src/vendor/x.py": "x\n", "src/vendor/old.py": "edit\n", "lib/y.js": "y\n"},
    )

    assert source(repo, tmp_path, capsys, "vendored") == [
        "lib/y.js",
        "src/vendor/old.py",
    ]


def test_default_filters_skip_a_file_the_pr_moves_into_a_vendored_path(
    repo: Path, tmp_path: Path, capsys: pytest.CaptureFixture[str]
) -> None:
    body = "".join(f"line {i}\n" for i in range(20))
    topic(repo, {"app.py": body, "vendor/old.py": "x\n"}, {"c": "c\n"})
    _ = git(repo, "mv", "app.py", "vendor/app.py")
    _ = commit(
        repo,
        {"vendor/app.py": body + "evil()\n", "vendor/old.py": "edit\n"},
        "move",
    )

    assert source(repo, tmp_path, capsys, "vendored") == ["vendor/old.py"]


def test_review_noise_globs_mark_noise_and_a_dir_means_the_files_under_it(
    repo: Path, tmp_path: Path, capsys: pytest.CaptureFixture[str]
) -> None:
    topic(
        repo,
        {".gitattributes": "docs/keep.md -review-noise\n"},
        dict.fromkeys(
            [
                "a/fixtures/x.json",
                "fixtures/y.json",
                "docs/a.md",
                "docs/keep.md",
                "snap/b.txt",
                "src/main.py",
            ],
            "x\n",
        ),
    )
    noise = "# test data\n\nfixtures/\n  docs/  \n/snap/\n"

    code = main(["diff", "main", "HEAD"], repo, tmp_path / "store", noise)

    out, _ = capsys.readouterr()
    assert code == 0
    assert (folder_of(out) / "noise").read_text().splitlines() == [
        "a/fixtures/x.json",
        "docs/a.md",
        "fixtures/y.json",
        "snap/b.txt",
    ]


@pytest.mark.parametrize("line", ["!docs/**", "my docs/**", "a\tb"])
def test_a_negated_or_spaced_review_noise_line_is_refused_naming_it(
    line: str, repo: Path, tmp_path: Path, capsys: pytest.CaptureFixture[str]
) -> None:
    code = main(["diff", "main"], repo, tmp_path / "store", f"ok/**\n{line}\n")

    out, err = capsys.readouterr()
    assert (code, out) == (2, "")
    assert f"'{line}'" in err
    assert "\nfix: " in err
    assert not (tmp_path / "store").exists()


def test_review_noise_is_part_of_the_folder_key(
    repo: Path, tmp_path: Path, capsys: pytest.CaptureFixture[str]
) -> None:
    store = tmp_path / "store"
    folders: list[Path] = []
    for noise in ["", "b.txt", "b.txt", "# c\nb.txt\n"]:
        _ = main(["diff", "main", "HEAD"], repo, store, noise)
        folders.append(folder_of(capsys.readouterr()[0]))

    assert folders[0] != folders[1]
    assert folders[1] == folders[2] == folders[3]
    assert (folders[1] / "noise").read_text() == "b.txt\n"


@pytest.mark.parametrize(
    ("pattern", "path", "hit"),
    [
        # The docs' table (code.claude.com memory.md, "Path-specific rules").
        ("**/*.ts", "a/b/c.ts", True),
        ("**/*.ts", "c.ts", True),
        ("src/**/*", "src/a/b.ts", True),
        ("src/**/*", "lib/src/a.ts", False),
        ("*.md", "a/b/c.md", True),
        ("*.md", "c.md", True),
        ("/*.md", "c.md", True),
        ("/*.md", "a/c.md", False),
        ("src/components/*.tsx", "src/components/a.tsx", True),
        ("src/components/*.tsx", "src/components/x/a.tsx", False),
        ("src/components/*.tsx", "app/src/components/a.tsx", False),
        # Braces, escapes and brackets.
        ("src/**/*.{ts,tsx}", "src/a/b.tsx", True),
        ("src/**/*.{ts,tsx}", "src/a/b.js", False),
        ("{a,b}/{c,d}/*.ts", "b/d/x.ts", True),
        ("{a}/x", "{a}/x", True),
        ("x.{ts", "x.{ts", True),
        ("photos \\[2024/**", "photos [2024/x", True),
        ("photos [2024/**", "photos [2024/x", False),
        ("[ab].md", "b.md", True),
        ("", "a", False),
        # This repo's rule kinds.
        ("programs/**", "programs/x/default.nix", True),
        ("programs/**", "modules2/programs/x", False),
        ("programs/**", "programsx/a", False),
        ("Justfile", "Justfile", True),
        ("Justfile", "Justfile.bak", False),
        ("docs/adr/0009-*", "docs/adr/0009-foo.md", True),
        ("docs/adr/0009-*", "docs/adr/0010-foo.md", False),
        ("modules/home/claude*", "modules/home/claude-code.nix", True),
        ("modules/home/claude*", "modules/home/claude/x.nix", False),
        ("**/*.hs", "Main.hs", True),
        ("**/*.hs", "a.hs.md", False),
        (".github/dependabot.yml", ".github/dependabot.yaml", False),
    ],
)
def test_a_rule_glob_matches_as_claude_code_documents(
    pattern: str,
    path: str,
    hit: bool,  # noqa: FBT001
) -> None:
    assert matches(pattern, path) == hit


names = st.text(alphabet="ab.", min_size=1).filter(lambda s: s not in {".", ".."})


@given(st.text(alphabet="ab*?.[]!{,}", min_size=1), st.lists(names, min_size=1), names)
def test_a_slash_free_glob_matches_at_any_depth(
    pattern: str, dirs: list[str], name: str
) -> None:
    assert matches(pattern, "/".join([*dirs, name])) == matches(pattern, name)


@given(
    st.text(alphabet="ab*?.[]!", min_size=1).filter(lambda p: "**" not in p),
    st.lists(names, min_size=1),
    names,
)
def test_a_leading_slash_anchors_a_glob_at_the_root(
    pattern: str, dirs: list[str], name: str
) -> None:
    assert not matches(f"/{pattern}", "/".join([*dirs, name]))


@pytest.mark.parametrize(
    ("text", "paths"),
    [
        # The shape of this repo's .claude/rules/agents-vision.md.
        (
            "\n".join(
                [
                    "---",
                    "# Loaded in full.",
                    "# guards that.",
                    "paths:",
                    '  - "programs/agents/**"',
                    '  - "adapters/agents.nix"',
                    "---",
                    "# Vision",
                ]
            ),
            ["programs/agents/**", "adapters/agents.nix"],
        ),
        ("---\ndescription: x\npaths:\n- a\n- 'b' # c\nother: y\n---\n", ["a", "b"]),
        ("---\npaths: src/*.{ts,tsx}, lib/**\n---\n", ["src/*.{ts,tsx}", "lib/**"]),
        ("# no frontmatter\npaths:\n  - a\n", None),
        ("---\npaths:\n---\n", None),
        ("---\npaths:\n  - a\n", None),
        ("---\ndescription: x\n---\n", None),
    ],
)
def test_front_list_reads_a_yaml_list_or_comma_string_else_none(
    text: str, paths: list[str] | None
) -> None:
    assert front_list(front_matter(text), "paths") == paths


globs = st.lists(st.text(alphabet="abz/*._-[]!", min_size=1), min_size=1)


@given(globs, st.data())
def test_paths_written_as_a_yaml_block_list_parse_back(
    paths: list[str], data: st.DataObject
) -> None:
    lines: list[str] = []
    for path in paths:
        if data.draw(st.booleans()):
            lines.append("  # a comment")
        quote = data.draw(st.sampled_from(['"', "'", ""]))
        lines.append(f"  - {quote}{path}{quote}")

    text = "\n".join(["---", "paths:", *lines, "---", "body"])

    assert front_list(front_matter(text), "paths") == paths


@given(globs)
def test_paths_written_as_a_comma_string_parse_back(paths: list[str]) -> None:
    text = f"---\npaths: {', '.join(paths)}\n---\n"

    assert front_list(front_matter(text), "paths") == paths
