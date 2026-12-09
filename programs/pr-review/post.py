"""The pr-review workflow's helper: one subcommand per step that needs one.

- provider-env --lead M --worker M: prints the env var the models' provider
  reads its key from.
- posted --pr N --sha S: prints `true` when our review of commit S is on PR N,
  else `false`.
- redact --env NAME... --out DIR PATH...: copies each PATH into the new DIR
  with every named env value blanked, and fails closed: a copy that still
  holds a value is deleted.
- post --pr N --report FILE: posts the kernel's review report as one review,
  once per head commit.

`posted` and `post` call `gh`, which reads GH_TOKEN; they read the repository
from GH_REPO. Exits 2 on a usage error or a malformed report, 1 on a failure.

Runs on the GitHub runner's python3, 3.12, as `python3 -I`: stdlib only, and no
API newer than 3.12.
"""

import argparse
import json
import os
import re
import shutil
import sqlite3
import subprocess
import sys
from collections.abc import Iterable, Mapping, Sequence
from contextlib import closing
from dataclasses import dataclass, replace
from pathlib import Path
from typing import NewType, cast

type Json = None | bool | int | float | str | list[Json] | dict[str, Json]

# The prefix of the marker line the kernel ends every review summary with, such
# as `<!-- review:summary round:2 -->`. Its format is the kernel's:
# programs/agents/kernel/src/State/Review/Render.hs.
SUMMARY_MARKER = "<!-- review:summary"
# The summary's count of inline comments, as Render.hs words it. It writes the
# sentence only when it placed at least one comment.
COUNT_SENTENCE = re.compile(r"I left \d+ comments? on the diff\.")
NO_COMMENTS = "I left 0 comments on the diff."

# GitHub's limit on a review body is undocumented: reports say 65535 or 65536
# characters, so this keeps a margin.
BODY_LIMIT = 65000
TRUNCATED = "\n\n_This review is cut short here: GitHub refuses a longer one._\n\n"

# The author of every review GITHUB_TOKEN posts.
BOT = "github-actions[bot]"
SHA = re.compile(r"[0-9a-f]{40}")

# The env var each provider's key lives in, as OpenCode reads it.
PROVIDER_KEYS = {
    "deepseek": "DEEPSEEK_API_KEY",
    "anthropic": "ANTHROPIC_API_KEY",
    "openai": "OPENAI_API_KEY",
    "openrouter": "OPENROUTER_API_KEY",
}

SQLITE_HEADER = b"SQLite format 3\x00"

# A commit's full id, as `sha` parses it: 40 lowercase hex digits.
Sha = NewType("Sha", str)


class UsageError(Exception):
    """A wrong argument or a malformed input: exit 2."""


class GhError(Exception):
    """gh failed for a reason no retry here handles: exit 1."""


@dataclass(frozen=True)
class ProviderEnv:
    lead: str
    worker: str


@dataclass(frozen=True)
class Posted:
    pr: int
    sha: Sha


@dataclass(frozen=True)
class Redact:
    names: tuple[str, ...]
    out: Path
    paths: tuple[Path, ...]


@dataclass(frozen=True)
class Post:
    pr: int
    report: Path


type Command = ProviderEnv | Posted | Redact | Post


@dataclass(frozen=True)
class Comment:
    """An inline comment on lines of the diff's new side: GitHub's `line`, the
    last, and its optional `start_line`, always below `line` when given."""

    path: str
    line: int
    body: str
    start_line: int | None = None


@dataclass(frozen=True)
class Summary:
    """A review summary split before its marker line: `head + marker` is the
    whole text, so a body built from it keeps the marker last, where the
    kernel's next round reads it."""

    head: str
    marker: str


@dataclass(frozen=True)
class Report:
    head_sha: Sha
    summary: Summary
    inline: tuple[Comment, ...]


@dataclass(frozen=True)
class Created:
    pass


@dataclass(frozen=True)
class Unprocessable:
    """GitHub's 422: as reported, one comment it cannot place on the diff
    refuses the whole review."""

    message: str


def main(argv: Sequence[str] | None = None) -> int:
    try:
        match parse_command(argv):
            case ProviderEnv(lead, worker):
                print(provider_key(lead, worker))
            case Posted(pr, head):
                print("true" if posted(gh_repo(), pr, head) else "false")
            case Redact(names, out, paths):
                return redact_command(names, out, paths)
            case Post(pr, report_path):
                post(gh_repo(), pr, read_report(report_path))
    except UsageError as error:
        print(f"post.py: {error}", file=sys.stderr)
        return 2
    except GhError as error:
        print(f"post.py: gh failed: {error}", file=sys.stderr)
        return 1
    return 0


class Args(argparse.Namespace):
    command: str = ""
    lead: str = ""
    worker: str = ""
    pr: int = 0
    sha: Sha = Sha("")
    env: list[str] | None = None
    out: Path = Path()
    paths: list[Path] | None = None
    report: Path = Path()


def parse_command(argv: Sequence[str] | None) -> Command:
    parser = argparse.ArgumentParser(
        prog="post.py",
        description=__doc__,
        formatter_class=argparse.RawDescriptionHelpFormatter,
    )
    commands = parser.add_subparsers(dest="command", required=True)
    provider = commands.add_parser("provider-env")
    _ = provider.add_argument("--lead", required=True)
    _ = provider.add_argument("--worker", required=True)
    posted_ = commands.add_parser("posted")
    _ = posted_.add_argument("--pr", type=pr_number, required=True)
    _ = posted_.add_argument("--sha", type=sha, required=True)
    redact_ = commands.add_parser("redact")
    _ = redact_.add_argument("--env", action="append", required=True)
    _ = redact_.add_argument("--out", type=Path, required=True)
    _ = redact_.add_argument("paths", type=Path, nargs="+")
    post_ = commands.add_parser("post")
    _ = post_.add_argument("--pr", type=pr_number, required=True)
    _ = post_.add_argument("--report", type=Path, required=True)
    args = parser.parse_args(argv, namespace=Args())
    match args.command:
        case "provider-env":
            return ProviderEnv(args.lead, args.worker)
        case "posted":
            return Posted(args.pr, args.sha)
        case "redact":
            return Redact(tuple(args.env or ()), args.out, tuple(args.paths or ()))
        case "post":
            return Post(args.pr, args.report)
        case other:
            raise AssertionError(f"argparse knows no subcommand {other!r}")


def pr_number(text: str) -> int:
    if not re.fullmatch(r"[1-9][0-9]*", text):
        raise argparse.ArgumentTypeError(f"not a pull request number: {text!r}")
    return int(text)


def sha(text: str) -> Sha:
    """A UsageError, not argparse's error, so a bad `--sha` exits 2 the way a
    bad report's headSha does."""
    if not SHA.fullmatch(text):
        raise UsageError(f"not a 40-hex commit sha: {text!r}")
    return Sha(text)


def gh_repo() -> str:
    match os.environ.get("GH_REPO", ""):
        case "":
            raise UsageError("GH_REPO must name the repository, as owner/name")
        case repo:
            return repo


# provider-env


def provider_key(lead: str, worker: str) -> str:
    """The env var both models' provider reads its key from. One key serves
    both, so their providers must match."""
    lead_provider, worker_provider = provider(lead), provider(worker)
    if lead_provider != worker_provider:
        raise UsageError(
            f"the lead model's provider {lead_provider!r} differs from the worker model's {worker_provider!r}: one api-key serves both"
        )
    match PROVIDER_KEYS.get(lead_provider):
        case None:
            raise UsageError(
                f"unknown provider {lead_provider!r}: use one of {', '.join(PROVIDER_KEYS)}"
            )
        case key:
            return key


def provider(model: str) -> str:
    """The text before the first `/`: openrouter's ids hold two."""
    match model.split("/", 1):
        case [name, _] if name:
            return name
        case _:
            raise UsageError(f"model {model!r} is not provider/model")


# posted and post


def post(repo: str, pr: int, report: Report) -> None:
    """Posts the report as one review on its head commit, unless ours is there.
    After a 422 a review with a comment over lines posts once more with each
    comment on its last line alone, as GitHub's rule for a range is not
    documented; after a 422 on that, the inline comments go in the body."""
    if posted(repo, pr, report.head_sha):
        print(f"PR #{pr} already has our review of {report.head_sha}.", file=sys.stderr)
        return
    singled = last_lines(report)
    tries = [report] if singled == report else [report, singled]
    for attempt in tries:
        match create_review(repo, pr, review_payload(attempt)):
            case Created():
                return
            case Unprocessable(message):
                print(f"GitHub refused the review ({message}).", file=sys.stderr)
    print("Posting the inline comments in the review's body.", file=sys.stderr)
    match create_review(repo, pr, fallback_payload(report)):
        case Created():
            return
        case Unprocessable(message):
            raise GhError(message)


def posted(repo: str, pr: int, head: Sha) -> bool:
    result = gh(["api", "--paginate", f"repos/{repo}/pulls/{pr}/reviews"])
    if result.returncode != 0:
        raise GhError(result.stderr.strip())
    return already_posted(reviews(result.stdout), head)


def already_posted(reviews: Iterable[Json], head: Sha) -> bool:
    """Whether one of `reviews`, in GitHub's REST shape, is ours on `head`."""
    return any(is_ours(review, head) for review in reviews)


def is_ours(review: Json, head: Sha) -> bool:
    match review:
        case {
            "user": {"login": str() as login},
            "commit_id": str() as commit,
            "body": str() as body,
        }:
            return login == BOT and commit == head and SUMMARY_MARKER in body
        case _:
            return False


def reviews(text: str) -> list[Json]:
    """The reviews `gh api --paginate` printed: one JSON array per page."""
    decoder = json.JSONDecoder()
    found: list[Json] = []
    index = 0
    while (index := skip_space(text, index)) < len(text):
        page, index = cast("tuple[Json, int]", decoder.raw_decode(text, index))
        match page:
            case list():
                found.extend(cast("list[Json]", page))
            case _:
                raise GhError(f"a page of reviews is not a JSON array: {text[:200]!r}")
    return found


def skip_space(text: str, index: int) -> int:
    return len(text) - len(text[index:].lstrip())


def create_review(
    repo: str, pr: int, payload: dict[str, Json]
) -> Created | Unprocessable:
    result = gh(
        ["api", "--method", "POST", f"repos/{repo}/pulls/{pr}/reviews", "--input", "-"],
        json.dumps(payload),
    )
    if result.returncode == 0:
        return Created()
    message = result.stderr.strip()
    if "(HTTP 422)" in message:
        return Unprocessable(message)
    raise GhError(message)


def gh(args: list[str], stdin: str | None = None) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        ["gh", *args],
        input=stdin,
        capture_output=True,
        encoding="utf-8",
        check=False,
    )


def review_payload(report: Report) -> dict[str, Json]:
    """The create-review request: the kernel's summary and inline comments as
    its report gives them. The kernel already anchors a comment only on a line
    of the diff."""
    return payload(report.head_sha, fit(report.summary), report.inline)


def last_lines(report: Report) -> Report:
    """The report with each comment on its last line alone."""
    return replace(
        report, inline=tuple(replace(c, start_line=None) for c in report.inline)
    )


def fallback_payload(report: Report) -> dict[str, Json]:
    """The request after a 422: no inline comments, each one in the body."""
    return payload(report.head_sha, fit(fallback_summary(report)), ())


def payload(head_sha: Sha, body: str, comments: Iterable[Comment]) -> dict[str, Json]:
    return {
        "commit_id": head_sha,
        "event": "COMMENT",
        "body": body,
        "comments": [comment_json(comment) for comment in comments],
    }


def comment_json(comment: Comment) -> dict[str, Json]:
    """A review comment as GitHub's REST API takes one, its start on the same
    side as its line when it spans lines."""
    start: dict[str, Json] = (
        {}
        if comment.start_line is None
        else {"start_line": comment.start_line, "start_side": "RIGHT"}
    )
    return {
        "path": comment.path,
        **start,
        "line": comment.line,
        "side": "RIGHT",
        "body": comment.body,
    }


def fallback_summary(report: Report) -> Summary:
    """The summary with the inline comments in a block before its marker, and
    their count 0, since none is on the diff any more."""
    head = COUNT_SENTENCE.sub(NO_COMMENTS, report.summary.head, count=1)
    return Summary(head + unplaced(report.inline), report.summary.marker)


def unplaced(comments: Sequence[Comment]) -> str:
    if not comments:
        return ""
    count = f"{len(comments)} comment{'' if len(comments) == 1 else 's'}"
    items = "\n\n".join(
        f"**`{comment.path}` {lines_text(comment)}**\n\n{comment.body}"
        for comment in comments
    )
    return (
        f"<details><summary>{count} GitHub could not place on the diff</summary>\n\n"
        f"{items}\n\n</details>\n\n"
    )


def lines_text(comment: Comment) -> str:
    match comment.start_line:
        case None:
            return f"line {comment.line}"
        case start:
            return f"lines {start}-{comment.line}"


def fit(summary: Summary) -> str:
    """The summary within BODY_LIMIT code points, cut before its marker."""
    whole = summary.head + summary.marker
    if len(whole) <= BODY_LIMIT:
        return whole
    room = max(BODY_LIMIT - len(TRUNCATED) - len(summary.marker), 0)
    return summary.head[:room] + TRUNCATED + summary.marker


def read_report(path: Path) -> Report:
    try:
        text = path.read_text(encoding="utf-8")
    except (OSError, UnicodeDecodeError) as error:
        raise UsageError(f"cannot read the report {path}: {error}") from error
    return parse_report(text)


def parse_report(text: str) -> Report:
    """The fields a review needs from `state report review --json`
    (programs/agents/kernel/schema/review-report.v1.schema.json)."""
    try:
        data = cast("Json", json.loads(text))
    except json.JSONDecodeError as error:
        raise UsageError(f"malformed report: {error}") from error
    match data:
        case {
            "headSha": str() as head_sha,
            "rendered": {"summary": str() as summary, "inline": list() as inline},
        }:
            return Report(
                sha(head_sha), parse_summary(summary), tuple(map(parse_comment, inline))
            )
        case _:
            raise UsageError(
                "malformed report: it needs headSha and rendered.summary and .inline"
            )


def parse_summary(text: str) -> Summary:
    start = text.rstrip().rfind("\n") + 1
    summary = Summary(text[:start], text[start:])
    if not summary.marker.startswith(SUMMARY_MARKER):
        raise UsageError(
            f"malformed report: the summary's last line is not {SUMMARY_MARKER} ..."
        )
    return summary


def parse_comment(item: Json) -> Comment:
    """An inline comment, its `startLine` present only below its `line`."""
    match item:
        # bool is an int to Python, never a line.
        case {
            "path": str() as path,
            "line": int() as line,
            "body": str() as body,
            **rest,
        } if path and type(line) is int and line >= 1:
            match rest.get("startLine"):
                case None:
                    return Comment(path, line, body)
                case int() as start if type(start) is int and 1 <= start < line:
                    return Comment(path, line, body, start)
                case _:
                    pass
        case _:
            pass
    raise UsageError(
        f"malformed report: an inline comment is not path, line, body and a startLine below its line: {item!r}"
    )


# redact


def redact_command(names: Sequence[str], out: Path, paths: Sequence[Path]) -> int:
    leaked = redact(paths, secrets(names, os.environ), out)
    if not leaked:
        return 0
    print(
        "post.py: a secret is still in these copies, now deleted: "
        + ", ".join(str(path) for path in leaked),
        file=sys.stderr,
    )
    return 1


def secrets(names: Iterable[str], environ: Mapping[str, str]) -> tuple[str, ...]:
    """The named env values, longest first so none is cut inside another. An
    unset name is a usage error, never skipped: a typo would leak its value."""
    missing = [name for name in names if name not in environ]
    if missing:
        raise UsageError(f"no env var {', '.join(missing)} to redact")
    return tuple(
        sorted({environ[name] for name in names} - {""}, key=len, reverse=True)
    )


def redact(paths: Sequence[Path], values: Sequence[str], out: Path) -> list[Path]:
    """Copies each path, a file or a directory, to `out`/<its name>, and
    replaces every value in the copies with as many `*`. Returns the copies a
    value is still in, each deleted."""
    out.mkdir()
    for path in paths:
        stage(path, out / path.name)
    for file in files(out):
        scrub(file, values)
    # After every connection closed: a -wal or -shm still beside a database
    # is scanned too.
    leaked = [file for file in files(out) if holds(file, values)]
    for file in leaked:
        file.unlink()
    return leaked


def stage(source: Path, target: Path) -> None:
    if source.is_dir():
        _ = shutil.copytree(source, target, copy_function=copy_file)
    else:
        _ = copy_file(source, target)


def copy_file(source: str | Path, target: str | Path) -> Path:
    """A database by SQLite's backup, which reads its -wal as well; any other
    file byte for byte."""
    if is_sqlite(Path(source)):
        uri = f"{Path(source).absolute().as_uri()}?mode=ro"
        with (
            closing(sqlite3.connect(uri, uri=True)) as live,
            closing(sqlite3.connect(target)) as copy,
        ):
            live.backup(copy)
    else:
        _ = shutil.copyfile(source, target)
    return Path(target)


def files(directory: Path) -> list[Path]:
    return sorted(path for path in directory.rglob("*") if path.is_file())


def is_sqlite(path: Path) -> bool:
    with path.open("rb") as file:
        return file.read(len(SQLITE_HEADER)) == SQLITE_HEADER


def scrub(file: Path, values: Sequence[str]) -> None:
    if is_sqlite(file):
        scrub_sqlite(file, values)
    else:
        scrub_bytes(file, values)


def scrub_bytes(file: Path, values: Sequence[str]) -> None:
    data = file.read_bytes()
    redacted = data
    for value in values:
        encoded = value.encode()
        redacted = redacted.replace(encoded, b"*" * len(encoded))
    if redacted != data:
        _ = file.write_bytes(redacted)


def scrub_sqlite(file: Path, values: Sequence[str]) -> None:
    """Replaces each value in every text cell of every table. A backup of a
    WAL database stays WAL, so the copy leaves it first: its pages then reach
    the file itself, and VACUUM rewrites the freed ones. The triggers are
    dropped meanwhile, since the kernel's append-only tables abort an UPDATE.
    A value in a blob, a number or the schema is left for `holds`."""
    with closing(sqlite3.connect(file, isolation_level=None)) as db:
        _ = db.execute("PRAGMA journal_mode=DELETE")
        triggers: list[tuple[str, str]] = db.execute(
            "SELECT name, sql FROM sqlite_master WHERE type = 'trigger'"
        ).fetchall()
        tables: list[tuple[str]] = db.execute(
            "SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite\\_%' ESCAPE '\\'"
        ).fetchall()
        _ = db.execute("BEGIN")
        for name, _sql in triggers:
            _ = db.execute(f"DROP TRIGGER {quoted(name)}")
        for (table,) in tables:
            columns: list[tuple[int, str, str, int, object, int]] = db.execute(
                f"PRAGMA table_info({quoted(table)})"
            ).fetchall()
            for _cid, column, *_ in columns:
                cell = quoted(column)
                for value in values:
                    _ = db.execute(
                        # Identifiers from the file's own schema, quoted; the value is bound.
                        # Plain `?` alone: some Python 3.12 releases warn on `?1` given a sequence.
                        f"UPDATE {quoted(table)} SET {cell} = replace({cell}, ?, ?) WHERE typeof({cell}) = 'text' AND instr({cell}, ?) > 0",  # noqa: S608
                        (value, "*" * len(value), value),
                    )
        for _name, sql in triggers:
            _ = db.execute(sql)
        _ = db.execute("COMMIT")
        _ = db.execute("VACUUM")


def quoted(identifier: str) -> str:
    return '"' + identifier.replace('"', '""') + '"'


def holds(file: Path, values: Sequence[str]) -> bool:
    """Whether the file still holds a value. SQLite splits a long cell
    across overflow pages, so a value cut at a page edge is in no run of the
    file's bytes: a database is queried cell by cell as well."""
    return holds_any(file.read_bytes(), values) or (
        is_sqlite(file) and cells_hold_any(file, values)
    )


def holds_any(data: bytes, values: Iterable[str]) -> bool:
    return any(value.encode() in data for value in values)


def cells_hold_any(file: Path, values: Sequence[str]) -> bool:
    """Whether a cell of any type, in any table or the schema, holds a value."""
    uri = f"{file.absolute().as_uri()}?mode=ro"
    with closing(sqlite3.connect(uri, uri=True)) as db:
        tables: list[tuple[str]] = db.execute(
            "SELECT name FROM sqlite_master WHERE type = 'table' UNION ALL SELECT 'sqlite_master'"
        ).fetchall()
        for (table,) in tables:
            columns: list[tuple[int, str, str, int, object, int]] = db.execute(
                f"PRAGMA table_info({quoted(table)})"
            ).fetchall()
            for _cid, column, *_ in columns:
                cell = quoted(column)
                for value in values:
                    # Identifiers from the file's own schema, quoted; the value is bound.
                    query = f"SELECT 1 FROM {quoted(table)} WHERE instr(CAST({cell} AS BLOB), CAST(? AS BLOB)) > 0 LIMIT 1"  # noqa: S608
                    if db.execute(query, (value,)).fetchone() is not None:
                        return True
    return False


if __name__ == "__main__":
    sys.exit(main())
