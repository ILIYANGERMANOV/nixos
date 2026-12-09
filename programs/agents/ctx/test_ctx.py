"""`ctx` on temp git repos: what it prints, what the folder holds, and caching."""

import subprocess
from pathlib import Path

import pytest
from ctx import Files, main, matches, materialize, repo_slug, rule_paths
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
    assert {
        name: (folder / name).read_text()
        for name in ("diff", "rules", "similar", "generated")
    } == {"diff": "", "rules": "", "similar": "", "generated": ""}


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
            "a/b/AGENTS.md": "",
            "a/.claude/CLAUDE.md": "",
            "a/AGENTS.md": "",
            "other/AGENTS.md": "",
            "CONTRIBUTING.md": "",
            ".claude/rules/always.md": "no frontmatter\n",
            "a/ruff.toml": "",
            ".editorconfig": "",
        },
        {"a/b/x.py": "x\n"},
    )

    assert source(repo, tmp_path, capsys, "rules") == [
        "CLAUDE.md",
        "AGENTS.md",
        "a/.claude/CLAUDE.md",
        "a/AGENTS.md",
        "a/b/AGENTS.md",
        "CONTRIBUTING.md",
        ".claude/rules/always.md",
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


def test_generated_holds_changed_paths_the_head_gitattributes_mark_deleted_ones_too(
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
def test_rule_paths_reads_a_yaml_list_or_comma_string_else_none(
    text: str, paths: list[str] | None
) -> None:
    assert rule_paths(text) == paths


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

    assert rule_paths("\n".join(["---", "paths:", *lines, "---", "body"])) == paths


@given(globs)
def test_paths_written_as_a_comma_string_parse_back(paths: list[str]) -> None:
    assert rule_paths(f"---\npaths: {', '.join(paths)}\n---\n") == paths
