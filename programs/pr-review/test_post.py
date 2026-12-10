"""post.py: the review it posts, its 422 fallback, the provider table, redaction
and the already-posted check, in process; then whole posts against the fake gh.

The kernel's golden report is the fixture, so a change to its summary format
turns these red."""

import json
import os
import re
import shlex
import sqlite3
import subprocess
import tempfile
from collections.abc import Generator, Iterable, Iterator
from contextlib import closing, contextmanager
from dataclasses import dataclass
from datetime import datetime
from itertools import combinations
from pathlib import Path
from typing import cast

import pytest
from agent_hook import JsonObject
from hypothesis import assume, given, settings
from hypothesis import strategies as st
from plugin_envelopes import LEAD, after, answer, before, task_output
from post import (
    BODY_LIMIT,
    BOT,
    COUNT_SENTENCE,
    SUMMARY_MARKER,
    Comment,
    GhError,
    Report,
    Sha,
    Summary,
    UsageError,
    already_posted,
    fallback_payload,
    fallback_summary,
    fit,
    last_lines,
    main,
    parse_report,
    provider_key,
    redact,
    review_payload,
    reviews,
    secrets,
)

POST = Path(__file__).with_name("post.py")
GOLDEN_DIR = Path("programs/agents/kernel/test/golden/report")


def kernel_golden(name: str) -> str:
    """A kernel golden, found from the repository root or from the mutation
    scratch copy inside it."""
    relative = GOLDEN_DIR / name
    root = next(
        root for root in Path(__file__).resolve().parents if (root / relative).is_file()
    )
    return (root / relative).read_text(encoding="utf-8")


GOLDEN_TEXT = kernel_golden("review-report.json")
HEAD = Sha("0123456789abcdef0123456789abcdef01234567")


def golden() -> Report:
    """Parsed in each test that needs it, so a mutant of the parser meets it."""
    return parse_report(GOLDEN_TEXT)


def golden_json() -> dict[str, object]:
    return cast("dict[str, object]", json.loads(GOLDEN_TEXT))


def report_json(summary: str, inline: list[dict[str, object]]) -> str:
    """The golden report with its rendered summary and inline comments replaced."""
    return json.dumps(
        {**golden_json(), "rendered": {"summary": summary, "inline": inline}}
    )


def marker(round_: int) -> str:
    return f"<!-- review:summary round:{round_} -->"


MARKER = marker(1)


# The kernel's format


def test_the_marker_and_count_constants_match_the_kernels_summary() -> None:
    summary = kernel_golden("review-summary.md")

    assert summary.rstrip().splitlines()[-1].startswith(SUMMARY_MARKER)
    assert COUNT_SENTENCE.search(summary) is not None


def test_the_golden_report_parses_to_its_head_summary_and_inline_comment() -> None:
    assert golden().head_sha == HEAD
    assert golden().summary.head + golden().summary.marker == kernel_golden(
        "review-summary.md"
    ).rstrip("\n")
    assert golden().summary.marker == "<!-- review:summary round:2 -->"
    assert [(c.path, c.line) for c in golden().inline] == [("src/Api.hs", 12)]


# The review it posts


def test_the_payload_comments_on_the_head_with_the_summary_and_right_side_comments() -> (
    None
):
    payload = review_payload(golden())

    assert payload == {
        "commit_id": HEAD,
        "event": "COMMENT",
        "body": golden().summary.head + golden().summary.marker,
        "comments": [
            {
                "path": "src/Api.hs",
                "line": 12,
                "side": "RIGHT",
                "body": golden().inline[0].body,
            }
        ],
    }


def test_a_comment_over_lines_is_sent_from_its_start_line_on_the_new_side() -> None:
    report = Report(HEAD, Summary("s\n", MARKER), (Comment("a.py", 9, "b", 3),))

    assert review_payload(report)["comments"] == [
        {
            "path": "a.py",
            "start_line": 3,
            "start_side": "RIGHT",
            "line": 9,
            "side": "RIGHT",
            "body": "b",
        }
    ]


def test_the_retry_after_a_422_sends_each_comment_on_its_last_line_alone() -> None:
    report = Report(
        HEAD,
        Summary("s\n", MARKER),
        (Comment("a.py", 9, "b", 3), Comment("b.py", 4, "c")),
    )

    assert last_lines(report) == Report(
        HEAD, report.summary, (Comment("a.py", 9, "b"), Comment("b.py", 4, "c"))
    )


def test_a_comment_with_a_start_line_below_its_line_parses() -> None:
    report = report_json(
        MARKER, [{"path": "a.py", "line": 9, "startLine": 3, "body": "b"}]
    )

    assert parse_report(report).inline == (Comment("a.py", 9, "b", 3),)


@pytest.mark.parametrize("start", [9, 10, 0, True, "3"])
def test_a_start_line_not_below_its_line_is_malformed(start: object) -> None:
    report = report_json(
        MARKER, [{"path": "a.py", "line": 9, "startLine": start, "body": "b"}]
    )

    with pytest.raises(UsageError):
        _ = parse_report(report)


def test_the_422_fallback_names_a_comment_over_lines_by_its_range() -> None:
    report = Report(
        HEAD,
        Summary("## Verdict\n\nI left 1 comment on the diff.\n\n", MARKER),
        (Comment("a.py", 9, "first\n", 3),),
    )

    assert "**`a.py` lines 3-9**\n\nfirst\n" in str(fallback_payload(report)["body"])


def test_the_422_fallback_moves_the_inline_bodies_before_the_marker_and_counts_0() -> (
    None
):
    payload = fallback_payload(golden())
    body = str(payload["body"])

    assert payload["comments"] == []
    assert payload["commit_id"] == HEAD
    assert payload["event"] == "COMMENT"
    assert body.endswith(golden().summary.marker)
    assert golden().inline[0].body in body
    assert body.index(golden().inline[0].body) < body.index(golden().summary.marker)
    assert "I left 0 comments on the diff." in body
    assert "I left 1 comment on the diff." not in body
    assert (
        "<details><summary>1 comment GitHub could not place on the diff</summary>"
        in body
    )


def test_the_422_fallback_lists_each_comment_under_its_path_and_line() -> None:
    report = Report(
        HEAD,
        Summary("## Verdict\n\nI left 2 comments on the diff.\n\n", MARKER),
        (Comment("a.py", 3, "first\n"), Comment("b.py", 9, "second\n")),
    )

    body = fallback_payload(report)["body"]

    assert body == (
        "## Verdict\n\nI left 0 comments on the diff.\n\n"
        "<details><summary>2 comments GitHub could not place on the diff</summary>\n\n"
        "**`a.py` line 3**\n\nfirst\n\n\n"
        "**`b.py` line 9**\n\nsecond\n\n\n"
        f"</details>\n\n{MARKER}"
    )


def test_the_422_fallback_of_a_review_with_no_inline_comment_is_its_summary() -> None:
    summary = Summary("## Verdict\n\nI found nothing to change.\n\n", MARKER)

    body = fallback_payload(Report(HEAD, summary, ()))["body"]

    assert body == summary.head + summary.marker


def test_an_inline_comment_on_the_first_line_parses() -> None:
    report = report_json(MARKER, [{"path": "a.py", "line": 1, "body": "b"}])

    assert parse_report(report).inline == (Comment("a.py", 1, "b"),)


def test_a_summary_ending_in_a_newline_keeps_it_after_its_marker() -> None:
    report = report_json(f"text\n{MARKER}\n", [])

    parsed = parse_report(report)

    assert parsed.summary == Summary("text\n", f"{MARKER}\n")


def test_a_summary_past_the_limit_is_cut_with_a_note_and_keeps_its_marker() -> None:
    summary = Summary("x" * (BODY_LIMIT + 10) + "\n\n", MARKER)

    body = fit(summary)

    assert len(body) == BODY_LIMIT
    assert body.endswith("\n\n" + MARKER)
    assert "cut short" in body


def test_a_summary_at_the_limit_is_sent_whole() -> None:
    summary = Summary("x" * (BODY_LIMIT - len(MARKER)), MARKER)

    assert fit(summary) == summary.head + MARKER


@pytest.mark.parametrize(
    "report",
    [
        "not json",
        "[]",
        json.dumps({**golden_json(), "headSha": None}),
        json.dumps({**golden_json(), "headSha": "abc"}),
        json.dumps({**golden_json(), "headSha": HEAD.upper()}),
        json.dumps({k: v for k, v in golden_json().items() if k != "rendered"}),
        report_json("no marker", []),
        report_json(MARKER, [{"path": "a", "line": True, "body": "b"}]),
        report_json(MARKER, [{"path": "a", "line": 0, "body": "b"}]),
    ],
    ids=[
        "not-json",
        "array",
        "null-head",
        "short-head",
        "upper-case-head",
        "no-rendered",
        "no-marker",
        "bool-line",
        "line-0",
    ],
)
def test_a_malformed_report_exits_2_before_any_gh_call(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, report: str
) -> None:
    # No gh on PATH: a call would fail with another code.
    monkeypatch.setenv("PATH", str(tmp_path))
    monkeypatch.setenv("GH_REPO", "o/r")
    path = tmp_path / "review.json"
    _ = path.write_text(report)

    assert main(["post", "--pr", "1", "--report", str(path)]) == 2


@pytest.mark.parametrize("sha", ["abc", HEAD.upper(), HEAD + "0", ""])
def test_posted_with_a_bad_sha_exits_2_before_any_gh_call(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, sha: str
) -> None:
    monkeypatch.setenv("PATH", str(tmp_path))
    monkeypatch.setenv("GH_REPO", "o/r")

    assert main(["posted", "--pr", "1", "--sha", sha]) == 2


def test_a_missing_report_exits_2(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    monkeypatch.setenv("GH_REPO", "o/r")

    assert main(["post", "--pr", "1", "--report", str(tmp_path / "none.json")]) == 2


# The provider table


@pytest.mark.parametrize(
    ("model", "key"),
    [
        ("deepseek/deepseek-v4-pro", "DEEPSEEK_API_KEY"),
        ("anthropic/claude-sonnet", "ANTHROPIC_API_KEY"),
        ("openai/gpt-5", "OPENAI_API_KEY"),
        ("openrouter/anthropic/claude-sonnet", "OPENROUTER_API_KEY"),
    ],
)
def test_each_provider_reads_its_key_variable(model: str, key: str) -> None:
    assert provider_key(model, model) == key


def test_models_of_one_provider_share_its_key() -> None:
    assert (
        provider_key("deepseek/deepseek-v4-pro", "deepseek/deepseek-flash")
        == "DEEPSEEK_API_KEY"
    )


@pytest.mark.parametrize(
    ("lead", "worker", "error"),
    [
        ("mistral/large", "mistral/large", "unknown provider 'mistral'"),
        ("deepseek/deepseek-v4-pro", "openai/gpt-5", "differs"),
        ("deepseek", "deepseek", "is not provider/model"),
        ("/x", "/x", "is not provider/model"),
    ],
)
def test_an_unknown_provider_or_a_mismatch_exits_2(
    capsys: pytest.CaptureFixture[str], lead: str, worker: str, error: str
) -> None:
    assert main(["provider-env", "--lead", lead, "--worker", worker]) == 2
    captured = capsys.readouterr()
    assert captured.out == ""
    assert error in captured.err


def test_provider_env_prints_only_the_variable(
    capsys: pytest.CaptureFixture[str],
) -> None:
    assert main(["provider-env", "--lead", "openai/a", "--worker", "openai/b"]) == 0
    assert capsys.readouterr().out == "OPENAI_API_KEY\n"


# Already posted


def rest_review(login: str, commit: str, body: str) -> dict[str, object]:
    return {
        "id": 1,
        "user": {"login": login},
        "body": body,
        "state": "COMMENTED",
        "commit_id": commit,
    }


@pytest.mark.parametrize(
    ("review", "expected"),
    [
        (rest_review(BOT, HEAD, golden().summary.marker), True),
        (rest_review("someone", HEAD, golden().summary.marker), False),
        (rest_review(BOT, "f" * 40, golden().summary.marker), False),
        (rest_review(BOT, HEAD, "a comment of another workflow"), False),
        (
            {"id": 1, "user": None, "body": golden().summary.marker, "commit_id": HEAD},
            False,
        ),
    ],
    ids=["ours", "not-the-bot", "other-sha", "no-marker", "ghost-user"],
)
def test_posted_holds_only_for_the_bots_summary_on_the_sha(
    review: dict[str, object], *, expected: bool
) -> None:
    listed = reviews(json.dumps([review]))

    assert already_posted(listed, HEAD) is expected


def test_reviews_refuse_an_answer_that_is_no_list() -> None:
    with pytest.raises(GhError):
        _ = reviews('{"message": "Bad credentials"}')


def test_reviews_reads_every_page_gh_paginate_prints() -> None:
    first, second = (
        rest_review("a", HEAD, ""),
        rest_review(BOT, HEAD, golden().summary.marker),
    )

    listed = reviews(json.dumps([first]) + "\n" + json.dumps([second]) + "\n")

    assert len(listed) == 2
    assert already_posted(listed, HEAD)


# Redaction

KEY = "sk-live-0123456789abcdef"


def test_redact_blanks_a_value_in_a_text_file_with_as_many_stars(
    tmp_path: Path,
) -> None:
    source = tmp_path / "review.md"
    _ = source.write_text(f"the key {KEY} twice: {KEY}\n")

    leaked = redact([source], [KEY], tmp_path / "out")

    assert leaked == []
    assert (
        tmp_path / "out" / "review.md"
    ).read_text() == f"the key {'*' * len(KEY)} twice: {'*' * len(KEY)}\n"
    assert KEY in source.read_text()


def test_redact_copies_a_directory_whole_under_its_name(tmp_path: Path) -> None:
    notes = tmp_path / "review-o-r-1-abc" / ""
    (notes / "sub").mkdir(parents=True)
    _ = (notes / "plan.md").write_text("plain")
    _ = (notes / "sub" / "deep.md").write_text(KEY)

    leaked = redact([notes], [KEY], tmp_path / "out")

    assert leaked == []
    assert (tmp_path / "out" / "review-o-r-1-abc" / "plan.md").read_text() == "plain"
    assert (
        tmp_path / "out" / "review-o-r-1-abc" / "sub" / "deep.md"
    ).read_text() == "*" * len(KEY)


@contextmanager
def live_store(path: Path, rows: Iterable[str]) -> Generator[None]:
    """A store like the kernel's while its writer still runs: WAL, an
    append-only table, and every row still in the -wal file."""
    with closing(sqlite3.connect(path, isolation_level=None)) as db:
        _ = db.execute("PRAGMA journal_mode=WAL")
        _ = db.execute("PRAGMA wal_autocheckpoint=0")
        _ = db.execute(
            "CREATE TABLE events (seq INTEGER PRIMARY KEY, payload TEXT NOT NULL) STRICT"
        )
        _ = db.execute(
            "CREATE TRIGGER events_no_update BEFORE UPDATE ON events BEGIN SELECT RAISE(ABORT, 'events is append-only'); END"
        )
        for row in rows:
            _ = db.execute("INSERT INTO events (payload) VALUES (?)", (row,))
        yield


def payloads(path: Path) -> list[str]:
    with closing(sqlite3.connect(path)) as db:
        rows: list[tuple[str]] = db.execute(
            "SELECT payload FROM events ORDER BY seq"
        ).fetchall()
    return [payload for (payload,) in rows]


def test_redact_blanks_a_value_in_a_live_wal_store_and_keeps_it_append_only(
    tmp_path: Path,
) -> None:
    store = tmp_path / "kernel-v2.db"
    with live_store(store, [f'{{"token": "{KEY}"}}', "clean"]):
        assert KEY.encode() not in store.read_bytes()

        leaked = redact([store], [KEY], tmp_path / "out")

    copy = tmp_path / "out" / "kernel-v2.db"
    assert leaked == []
    assert payloads(copy) == [f'{{"token": "{"*" * len(KEY)}"}}', "clean"]
    assert sorted(path.name for path in (tmp_path / "out").iterdir()) == [
        "kernel-v2.db"
    ]
    with closing(sqlite3.connect(copy)) as db, pytest.raises(sqlite3.IntegrityError):
        _ = db.execute("UPDATE events SET payload = 'x'")


def test_a_copy_still_holding_a_value_is_deleted_and_fails_the_run(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, capsys: pytest.CaptureFixture[str]
) -> None:
    store = tmp_path / "kernel-v2.db"
    with closing(sqlite3.connect(store)) as db:
        _ = db.execute("CREATE TABLE blobs (data BLOB)")
        _ = db.execute("INSERT INTO blobs VALUES (?)", (KEY.encode(),))
        db.commit()
    _ = (tmp_path / "review.md").write_text(KEY)
    monkeypatch.setenv("API_KEY", KEY)
    out = tmp_path / "out"

    code = main(
        [
            "redact",
            "--env",
            "API_KEY",
            "--out",
            str(out),
            str(store),
            str(tmp_path / "review.md"),
        ]
    )

    assert code == 1
    assert sorted(path.name for path in out.iterdir()) == ["review.md"]
    assert KEY not in capsys.readouterr().err


def store_with_key_across_a_page(path: Path) -> None:
    """A store whose one blob holds KEY split across two overflow pages, so
    the file's raw bytes never hold it whole."""
    for offset in range(4000, 8200):
        path.unlink(missing_ok=True)
        data = bytearray(b"x" * 12000)
        data[offset : offset + len(KEY)] = KEY.encode()
        with closing(sqlite3.connect(path)) as db:
            _ = db.execute("CREATE TABLE blobs (data BLOB)")
            _ = db.execute("INSERT INTO blobs VALUES (?)", (bytes(data),))
            db.commit()
        if KEY.encode() not in path.read_bytes():
            return
    raise AssertionError("no offset splits KEY across a page")


def test_a_store_with_a_value_split_across_blob_pages_is_deleted(
    tmp_path: Path,
) -> None:
    store = tmp_path / "kernel-v2.db"
    store_with_key_across_a_page(store)

    leaked = redact([store], [KEY], tmp_path / "out")

    assert leaked == [tmp_path / "out" / "kernel-v2.db"]
    assert list((tmp_path / "out").iterdir()) == []


def test_redact_reaches_tables_and_columns_whose_names_hold_a_quote(
    tmp_path: Path,
) -> None:
    store = tmp_path / "odd.db"
    with closing(sqlite3.connect(store)) as db:
        _ = db.execute('CREATE TABLE "say ""hi""" ("the ""key""" TEXT)')
        _ = db.execute('INSERT INTO "say ""hi""" VALUES (?)', (KEY,))
        db.commit()

    leaked = redact([store], [KEY], tmp_path / "out")

    assert leaked == []
    with closing(sqlite3.connect(tmp_path / "out" / "odd.db")) as db:
        assert db.execute('SELECT * FROM "say ""hi"""').fetchall() == [
            ("*" * len(KEY),)
        ]


def test_secrets_skip_an_empty_value_and_put_the_longest_first() -> None:
    environ = {"API_KEY": "short", "GH_TOKEN": "a-longer-one", "EMPTY": ""}

    assert secrets(["API_KEY", "GH_TOKEN", "EMPTY"], environ) == (
        "a-longer-one",
        "short",
    )


def test_secrets_refuse_an_unset_name() -> None:
    with pytest.raises(UsageError):
        _ = secrets(["API_KEY"], {})


# Properties

comments = st.integers(min_value=1, max_value=10**6).flatmap(
    lambda line: st.builds(
        Comment,
        path=st.text(min_size=1, max_size=40),
        line=st.just(line),
        body=st.text(max_size=200),
        start_line=st.none()
        if line == 1
        else st.none() | st.integers(min_value=1, max_value=line - 1),
    )
)


def summary(head: str, count: int, marker: str) -> Summary:
    """A summary as the kernel lays it out: the count sentence, then the marker."""
    return Summary(f"{head}\n\nI left {count} comments on the diff.\n\n", marker)


def repeated(unit: str, times: int) -> str:
    return unit * times


markers = st.integers(min_value=1, max_value=999).map(marker)
summaries = st.builds(
    summary,
    # Short, or about the limit and past it, which a drawn text cannot reach.
    st.text(max_size=300)
    | st.builds(
        repeated,
        st.text(min_size=1, max_size=20),
        st.integers(min_value=BODY_LIMIT // 20, max_value=BODY_LIMIT),
    ),
    st.integers(min_value=0, max_value=99),
    markers,
)
reports = st.builds(
    Report,
    head_sha=st.just(HEAD),
    summary=summaries,
    inline=st.lists(comments, max_size=5).map(tuple),
)


@given(reports)
def test_both_bodies_end_with_the_marker_within_the_limit(report: Report) -> None:
    for payload in (review_payload(report), fallback_payload(report)):
        body = str(payload["body"])
        assert body.endswith(report.summary.marker)
        assert len(body) <= BODY_LIMIT


@given(reports)
def test_the_fallback_keeps_every_inline_body_when_it_fits(report: Report) -> None:
    fallback = fallback_summary(report)
    _ = assume(len(fallback.head + fallback.marker) <= BODY_LIMIT)

    body = str(fallback_payload(report)["body"])

    assert all(comment.body in body for comment in report.inline)


@given(reports)
def test_the_payload_keeps_each_comment_in_order_on_the_new_side_of_the_head(
    report: Report,
) -> None:
    payload = review_payload(report)
    sent = cast("list[dict[str, object]]", payload["comments"])

    assert payload["commit_id"] == report.head_sha
    assert [c["body"] for c in sent] == [c.body for c in report.inline]
    assert all(c["side"] == "RIGHT" for c in sent)
    assert [(c.get("start_line"), c.get("start_side")) for c in sent] == [
        (c.start_line, None if c.start_line is None else "RIGHT") for c in report.inline
    ]


key_like = st.text(
    alphabet="abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-",
    min_size=8,
    max_size=64,
)


@given(key_like, st.lists(st.text(max_size=50), min_size=1, max_size=5))
def test_a_redacted_text_file_never_holds_the_secret(
    secret: str, parts: list[str]
) -> None:
    with tempfile.TemporaryDirectory() as tmp:
        source = Path(tmp) / "notes.md"
        _ = source.write_text(secret.join(parts))

        leaked = redact([source], [secret], Path(tmp) / "out")

        assert leaked == []
        assert secret.encode() not in (Path(tmp) / "out" / "notes.md").read_bytes()


@given(
    key_like,
    st.lists(
        st.tuples(st.text(max_size=30), st.text(max_size=30)), min_size=1, max_size=5
    ),
)
# Each example writes and redacts a live SQLite store on disk: a loaded CI
# runner took 393ms against the 200ms default deadline.
@settings(deadline=None)
def test_a_redacted_store_never_holds_the_secret(
    secret: str, rows: list[tuple[str, str]]
) -> None:
    with tempfile.TemporaryDirectory() as tmp:
        store = Path(tmp) / "kernel-v2.db"
        with live_store(store, [before + secret + after for before, after in rows]):
            leaked = redact([store], [secret], Path(tmp) / "out")

        copy = Path(tmp) / "out" / "kernel-v2.db"
        assert leaked == []
        assert secret.encode() not in copy.read_bytes()
        assert len(payloads(copy)) == len(rows)


# End to end: post.py on the runner's python3, the fake gh on PATH

FAKE_GH = os.environ.get("FAKE_GH")
needs_fake_gh = pytest.mark.skipif(
    FAKE_GH is None,
    reason="python-tests sets FAKE_GH to the packaged fake gh; mutation-diff runs the in-process tests only",
)


@pytest.fixture
def github(tmp_path: Path) -> Iterator[dict[str, str]]:
    """The env of a post step against PR #1 of the fake GitHub: `feat`
    changes three files of `main`, both pushed to its origin, as gh.bats sets
    it up. The repo is `tmp_path / "repo"`, on `feat`."""
    assert FAKE_GH is not None
    bin_dir = tmp_path / "bin"
    bin_dir.mkdir()
    (bin_dir / "gh").symlink_to(FAKE_GH)
    state = tmp_path / "gh"
    state.mkdir()
    repo = tmp_path / "repo"
    origin = tmp_path / "origin.git"
    env = {
        **os.environ,
        "PATH": f"{bin_dir}{os.pathsep}{os.environ['PATH']}",
        "HARNESS_DRY_RUN_GH_STATE": str(state),
        "GH_REPO": "o/r",
        "GIT_AUTHOR_NAME": "t",
        "GIT_AUTHOR_EMAIL": "t@example.invalid",
        "GIT_COMMITTER_NAME": "t",
        "GIT_COMMITTER_EMAIL": "t@example.invalid",
    }

    def git(*args: str) -> None:
        _ = subprocess.run(["git", "-C", str(repo), *args], env=env, check=True)

    _ = subprocess.run(["git", "init", "-q", "--bare", str(origin)], check=True)
    _ = subprocess.run(["git", "init", "-q", "-b", "main", str(repo)], check=True)
    git("remote", "add", "origin", str(origin))
    # Three files, so a review run of the PR has a file for each of two
    # shards and one for its seams slot.
    write_files(repo, BASE_FILES)
    git("add", "-A")
    git("commit", "-q", "-m", "base")
    git("push", "-q", "origin", "main")
    git("checkout", "-q", "-b", "feat")
    write_files(repo, {path: text.upper() for path, text in BASE_FILES.items()})
    git("commit", "-q", "-a", "-m", "change")
    git("push", "-q", "origin", "feat")
    _ = subprocess.run(
        ["gh", "pr", "create", "--title", "t", "--body", "b"],
        cwd=repo,
        env=env,
        check=True,
        capture_output=True,
    )
    yield env


BASE_FILES = {"src/a.py": "a = 1\n", "src/b.py": "b = 1\n", "README.md": "hi\n"}


def write_files(repo: Path, files: dict[str, str]) -> None:
    for path, text in files.items():
        (repo / path).parent.mkdir(parents=True, exist_ok=True)
        _ = (repo / path).write_text(text)


def head_of(env: dict[str, str]) -> str:
    return gh_json(env, ["pr", "view", "1", "--json", "headRefOid"])["headRefOid"]


def gh_json(env: dict[str, str], args: list[str]) -> dict[str, str]:
    out = subprocess.run(
        ["gh", *args], env=env, check=True, capture_output=True, encoding="utf-8"
    ).stdout
    return cast("dict[str, str]", json.loads(out))


def run_post(
    env: dict[str, str], tmp_path: Path, inline: list[dict[str, object]] | None = None
) -> subprocess.CompletedProcess[str]:
    """Posts the golden report on the PR's head, its inline comments replaced
    when given."""
    golden_report = golden_json()
    rendered = cast("dict[str, object]", golden_report["rendered"])
    report = tmp_path / "review.json"
    _ = report.write_text(
        json.dumps(
            {
                **golden_report,
                "headSha": head_of(env),
                "rendered": rendered
                if inline is None
                else {**rendered, "inline": inline},
            }
        )
    )
    return post_py(env, ["post", "--pr", "1", "--report", str(report)])


def post_py(env: dict[str, str], args: list[str]) -> subprocess.CompletedProcess[str]:
    """post.py as the workflow runs it: the runner's python3, isolated."""
    return subprocess.run(
        [os.environ["STDLIB_PYTHON"], "-I", str(POST), *args],
        env=env,
        capture_output=True,
        encoding="utf-8",
        check=False,
    )


def stored_pr(env: dict[str, str]) -> dict[str, list[dict[str, object]]]:
    text = (Path(env["HARNESS_DRY_RUN_GH_STATE"]) / "prs" / "1.json").read_text()
    return cast("dict[str, list[dict[str, object]]]", json.loads(text))


def create_calls(env: dict[str, str]) -> int:
    log = (Path(env["HARNESS_DRY_RUN_GH_STATE"]) / "calls.log").read_text()
    return sum("--method POST" in line for line in log.splitlines())


@needs_fake_gh
def test_a_post_creates_one_review_with_the_summary_and_inline_comment(
    github: dict[str, str], tmp_path: Path
) -> None:
    result = run_post(github, tmp_path)

    assert result.returncode == 0, result.stderr
    pr = stored_pr(github)
    assert [
        (r["author"], r["body"], r["commit"], r["state"]) for r in pr["reviews"]
    ] == [
        (
            {"login": BOT},
            golden().summary.head + golden().summary.marker,
            {"oid": head_of(github)},
            "COMMENTED",
        )
    ]
    threads = pr["reviewThreads"]
    assert [(t["path"], t["line"], t["diffSide"]) for t in threads] == [
        ("src/Api.hs", 12, "RIGHT")
    ]
    assert create_calls(github) == 1


@needs_fake_gh
def test_a_second_post_on_the_same_head_posts_nothing(
    github: dict[str, str], tmp_path: Path
) -> None:
    _ = run_post(github, tmp_path)

    result = run_post(github, tmp_path)

    assert result.returncode == 0, result.stderr
    assert len(stored_pr(github)["reviews"]) == 1
    assert create_calls(github) == 1


@needs_fake_gh
def test_posted_finds_the_review_a_post_made(
    github: dict[str, str], tmp_path: Path
) -> None:
    _ = run_post(github, tmp_path)

    def posted(sha: str) -> str:
        result = post_py(github, ["posted", "--pr", "1", "--sha", sha])
        assert result.returncode == 0, result.stderr
        return result.stdout

    assert posted(head_of(github)) == "true\n"
    assert posted("f" * 40) == "false\n"


@needs_fake_gh
def test_after_a_422_one_retry_posts_every_inline_body_in_the_summary(
    github: dict[str, str], tmp_path: Path
) -> None:
    (Path(github["HARNESS_DRY_RUN_GH_STATE"]) / "review-422").touch()

    result = run_post(github, tmp_path)

    assert result.returncode == 0, result.stderr
    pr = stored_pr(github)
    assert [r["body"] for r in pr["reviews"]] == [
        str(fallback_payload(golden())["body"])
    ]
    assert golden().inline[0].body in str(pr["reviews"][0]["body"])
    assert pr.get("reviewThreads", []) == []
    assert create_calls(github) == 2


RANGED: list[dict[str, object]] = [
    {"path": "src/a.py", "startLine": 1, "line": 2, "body": "over two lines\n"}
]


@needs_fake_gh
def test_a_post_puts_a_comment_over_lines_on_one_thread_from_its_start_line(
    github: dict[str, str], tmp_path: Path
) -> None:
    result = run_post(github, tmp_path, RANGED)

    assert result.returncode == 0, result.stderr
    threads = stored_pr(github)["reviewThreads"]
    assert [(t["path"], t.get("startLine"), t["line"]) for t in threads] == [
        ("src/a.py", 1, 2)
    ]
    assert create_calls(github) == 1


@needs_fake_gh
def test_after_a_422_a_comment_over_lines_is_posted_on_its_last_line_first(
    github: dict[str, str], tmp_path: Path
) -> None:
    (Path(github["HARNESS_DRY_RUN_GH_STATE"]) / "review-422").touch()

    result = run_post(github, tmp_path, RANGED)

    assert result.returncode == 0, result.stderr
    pr = stored_pr(github)
    assert [r["body"] for r in pr["reviews"]] == [
        golden().summary.head + golden().summary.marker
    ]
    assert [
        (t["path"], t.get("startLine"), t["line"]) for t in pr["reviewThreads"]
    ] == [("src/a.py", None, 2)]
    assert create_calls(github) == 2


# A whole review run, then its post: the review flow driven as the pipeline's
# OpenCode drives it, the plugin's envelopes through the built adapter into the
# real kernel, offline against the fake gh. Its laws have their own unit and
# property tests in the kernel; this holds the pieces together.

PR_URL = "https://github.com/o/r/pull/1"
# Each shard the review plan adds, by the one file it assigns.
SHARDS = {"sa": "src/a.py", "sb": "src/b.py", "seams": "README.md"}
# What review_plan.done plants for them: the code tier locks house-rules and
# blockers, at balanced Fuel, on each shard; R1's group G1 reviews seams alone.
SHARD_SLOTS = {"house-rules@sa", "blockers@sa", "house-rules@sb", "blockers@sb"}
SEAMS_SLOTS = {"house-rules@seams", "blockers@seams", "G1@seams"}
# blockers@sa's one finding, by the id triage's `state next` lists it under.
FINDING = "1.blockers.1"
SPAWN = re.compile(r"^SPAWN (\S+) --reviewer (\S+) ", re.MULTILINE)


@dataclass(frozen=True)
class ReviewRun:
    env: dict[str, str]
    # Each batch of reviewers `state next` told the lead to spawn, slot to role.
    batches: list[dict[str, str]]
    # `state report review --json`, as the workflow writes it.
    report: Path


@pytest.fixture
def review_run(
    github: dict[str, str], tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> ReviewRun:
    """A finished review run of PR #1, with two file shards and seams after
    them, one finding kept. The lead's loop is `state next`, then its record;
    the hooks record each spawn and hand-back, in OpenCode's order."""
    repo = tmp_path / "repo"
    env = github | {
        # Where the pipeline's wrapper keeps the run store.
        "XDG_STATE_HOME": str(tmp_path / "xdg"),
        "CTX_STORE": str(tmp_path / "ctx"),
        # The plugin names the lead's session to every shell (kategory.js).
        "STATE_SESSION": LEAD,
    }
    # The adapter runs in this process's env, as the plugin's hooks run in
    # OpenCode's. The state wrapper appends gh, git and ctx to PATH, so the
    # fake gh before them wins; an older ctx earlier on a local PATH would break
    # gather, and python-tests' PATH has none.
    for name, value in env.items():
        monkeypatch.setenv(name, value)

    def state(*args: str) -> str:
        done = subprocess.run(
            [os.environ["STATE"], *args],
            cwd=repo,
            env=env,
            capture_output=True,
            encoding="utf-8",
            check=False,
        )
        assert done.returncode == 0, f"state {shlex.join(args)}: {done.stderr}"
        return done.stdout

    def step(*outcome: str) -> None:
        _ = state("next")
        _ = state("record", *outcome)

    init = ["init", "--notes", str(tmp_path / "notes"), "--flow", "review"]
    init += ["--pr", PR_URL]
    started = state(*init)
    # The lead's shell call that ran it binds the lead to its run.
    command: JsonObject = {"command": shlex.join(["state", *init])}
    _ = answer(after("bash", command, started, directory=repo))
    step("fuel.set", "balanced")
    # A strict run plans on research: each loop's agent hands back READY with facts.
    for loop, role in [("context", "researcher"), ("risk", "skeptic")]:
        step(f"{loop}.research")
        research(repo, role)
        step(f"{loop}.enough")
        step(f"{loop}/notes.done")
    _ = state("requirement", "add", "--source", "pr_body", "a is 2")
    for shard, path in SHARDS.items():
        add = ["shard", "add", shard, "--title", shard, "--why", shard]
        _ = state(*add, "--assign", path)
    step("review_plan.done", "code", "R1")
    batches: list[dict[str, str]] = []
    for _ in range(2):
        spawns = cast("list[tuple[str, str]]", SPAWN.findall(state("next")))
        batch = {slot: role for role, slot in spawns}
        review(repo, batch)
        batches.append(batch)
    step(
        "triage.done",
        "--decide",
        f"{FINDING}=kept:major:bug:confirmed",
        "--verdict",
        "R1=met",
    )
    step("handback.done", "--assessment", "a changed its value")
    report = tmp_path / "review.json"
    _ = report.write_text(state("report", "review", "--pr", PR_URL, "--json"))
    return ReviewRun(env, batches, report)


def research(repo: Path, role: str) -> None:
    """A research loop's agent of `role` spawned by its task call, then
    handing back READY with facts after its line 1."""
    args: JsonObject = {
        "description": role,
        "prompt": "Fuel: Balanced\nResearch the diff.",
        "subagent_type": role,
    }
    _ = answer(before("task", args, directory=repo, call=f"call_{role}"))
    text = task_output("completed", "READY\nThe facts.\n", child=f"ses_{role}")
    _ = answer(after("task", args, text, directory=repo, call=f"call_{role}"))


def review(repo: Path, batch: dict[str, str]) -> None:
    """Spawn every reviewer of `batch` at once, as parallel task calls, then
    take each one's hand-back: a task's end tells its hand-back, then its bind."""
    calls = {slot: reviewer_call(slot, role) for slot, role in batch.items()}
    for slot, args in calls.items():
        _ = answer(before("task", args, directory=repo, call=f"call_{slot}"))
    for slot, args in calls.items():
        text = task_output("completed", handback(slot), child=f"ses_{slot}")
        _ = answer(after("task", args, text, directory=repo, call=f"call_{slot}"))


def reviewer_call(slot: str, role: str) -> JsonObject:
    """A reviewer's task call: its brief's `Reviewer:` line names its slot."""
    return {
        "description": slot,
        "prompt": f"Fuel: Balanced\nReviewer: {slot}\nReview the diff.",
        "subagent_type": role,
    }


def handback(slot: str) -> str:
    """A reviewer's hand-back in the bar's shape: it covers its shard's file;
    blockers@sa finds one problem there, G1 settles R1."""
    path = SHARDS[slot.split("@")[1]]
    found = (
        f"F1 {path}:1 Major a changed its value\n   callers read 1\n   Fix: keep 1"
        if slot == "blockers@sa"
        else "none"
    )
    settled = "\n## Requirements\nR1 Met a is 2" if slot.startswith("G") else ""
    return f"READY\n## Coverage\n{path}\n## Findings\n{found}{settled}"


@needs_fake_gh
def test_a_review_run_posts_its_kept_finding_on_the_prs_head(
    review_run: ReviewRun,
) -> None:
    report = cast("dict[str, object]", json.loads(review_run.report.read_text()))

    result = post_py(
        review_run.env, ["post", "--pr", "1", "--report", str(review_run.report)]
    )

    assert result.returncode == 0, result.stderr
    findings = cast("list[dict[str, dict[str, str]]]", report["findings"])
    assert (report["verdict"], [f["properties"]["findingId"] for f in findings]) == (
        "changes_needed",
        [FINDING],
    )
    pr = stored_pr(review_run.env)
    assert [r["commit"] for r in pr["reviews"]] == [{"oid": head_of(review_run.env)}]
    assert [(t["path"], t["line"]) for t in pr["reviewThreads"]] == [("src/a.py", 1)]


@needs_fake_gh
def test_a_review_run_spawns_the_shards_reviewers_together_and_seams_after(
    review_run: ReviewRun,
) -> None:
    spans = reviewer_spans(Path(review_run.env["XDG_STATE_HOME"]))

    assert [set(batch) for batch in review_run.batches] == [SHARD_SLOTS, SEAMS_SLOTS]
    assert set(spans) == SHARD_SLOTS | SEAMS_SLOTS
    ended = {slot: end for slot, (_, end) in spans.items() if end is not None}
    assert set(ended) == set(spans)
    for a, b in combinations(sorted(SHARD_SLOTS), 2):
        assert spans[a][0] < ended[b] and spans[b][0] < ended[a], (a, b)
    last_shard_end = max(ended[slot] for slot in SHARD_SLOTS)
    assert all(spans[slot][0] >= last_shard_end for slot in SEAMS_SLOTS)


def reviewer_spans(
    state_home: Path,
) -> dict[str, tuple[datetime, datetime | None]]:
    """Each reviewer's span in the run store, by the slot its brief names:
    when it started, and when it ended if it did. The gather's researchers
    are no reviewer."""
    store = state_home / "state" / "kernel-v2.db"
    with closing(sqlite3.connect(store)) as db:
        rows = cast(
            "list[tuple[str, str, str | None]]",
            db.execute(
                "SELECT brief, started_at, ended_at FROM spans WHERE agent_role NOT IN ('researcher', 'skeptic')"
            ).fetchall(),
        )
    return {
        slot_of(brief): (
            datetime.fromisoformat(start),
            None if end is None else datetime.fromisoformat(end),
        )
        for brief, start, end in rows
    }


def slot_of(brief: str) -> str:
    match re.search(r"^Reviewer: (\S+)$", brief, re.MULTILINE):
        case None:
            raise AssertionError(f"a span's brief names no reviewer: {brief}")
        case found:
            return found[1]
