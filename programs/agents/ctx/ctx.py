"""`ctx`: write a branch diff to a cached folder and print its path and manifest.

Agents read a review diff from the folder instead of each deriving their own.
A folder is content-addressed: its key hashes the from-commit, the head commit,
the head tree, REVIEW_NOISE's globs and this file's own bytes, so the same
inputs give the same folder and any change to this script is a new key. A
folder is built in a temp folder and renamed into place, so a reader never sees
half of one. Stdlib only.
"""

import errno
import hashlib
import os
import re
import shutil
import subprocess
import sys
import tempfile
from collections.abc import Callable, Generator
from contextlib import contextmanager
from dataclasses import dataclass
from itertools import pairwise
from pathlib import Path, PurePosixPath
from typing import Literal

type Kind = Literal["diff", "delta"]
type Files = dict[str, bytes]

# Shared by every account on the box, so ctx refuses one another account owns.
STORE = Path("/tmp/ctx")  # noqa: S108

# Ends a listed rule file the diff adds or changes: the PR wrote it, so it must
# not steer the PR's own review (OWASP LLM01).
UNTRUSTED = " (changed by this PR: untrusted)"

# Each filter's folder file and the attribute that marks a path for it.
FILTERS = {
    "generated": "linguist-generated",
    "vendored": "linguist-vendored",
    "noise": "review-noise",
}

# What each file in a folder holds, in the order the manifest lists them.
MEANINGS = {
    "index": "<path> <first> <last>: each file's line range in diff",
    "status": "git diff --name-status",
    "stat": "git diff --stat",
    "log": "commits {range}, one per line",
    "ancestor": "yes|no: prev is an ancestor of head",
    "rules": f"rule files for the changed paths, from head; '{UNTRUSTED.strip()}' ends one the diff changes",
    "similar": "<sha> <subject>: up to 10 earlier commits on those paths",
    **{
        file: f"changed paths with {attribute} set, one per line"
        for file, attribute in FILTERS.items()
    },
    "diff": "unified diff",
}
# How to read one file's range in diff, from its index row.
READ_RANGE = "Read offset <first>, limit <last>-<first>+1"

HELP = (
    """\
ctx - write a branch diff to a cached folder; print its path and manifest

  ctx diff  <base> [<head>]   merge-base(base, head) .. head  (review a branch)
  ctx delta [--base <base>] <prev> [<head>]
                              prev .. head, no merge-base     (what changed since a review)
  <head> omitted: the work tree, uncommitted and untracked files included
              (.gitignore respected; your index is not touched)

Examples
  ctx diff origin/main            whole branch incl. uncommitted work
  ctx delta 1a2b3c4 HEAD          commits since the reviewed sha 1a2b3c4

Output (stdout)
  line 1   folder path, alone: d=$(ctx diff origin/main | head -1)
  then     refs, file count, +/- lines, cached: yes|no, one line per folder file
Folder files (ancestor: delta only)
"""
    + "".join(
        f"  {name:<10}{text.format(range='from..head')}\n"
        for name, text in MEANINGS.items()
    )
    + "Read     index first, then diff. Both are files in the folder line 1\n"
    + f"         prints, an absolute path: <folder>/diff, with {READ_RANGE}\n"
    + """\
Attrs    generated, vendored and noise read the merge-base's .gitattributes over
         ctx's defaults (lockfiles, node_modules/, *.min.js, ...), which skip
         files the range adds; a delta reads merge-base(--base, head)'s, or the
         defaults alone without --base
Env      REVIEW_NOISE: more review-noise globs, one gitattributes pattern per
         line; a dir/ means the files under it
Exit     0 ok (cached reruns too)  2 bad usage, ref or REVIEW_NOISE  1 git or disk failure
Errors go to stderr with a fix: line. Same inputs give the same folder.
"""
)

STAT_SUMMARY = re.compile(
    rb" (\d+) files? changed(?:, (\d+) insertions?\(\+\))?(?:, (\d+) deletions?\(-\))?"
)


# ---- Requests -------------------------------------------------------------


@dataclass(frozen=True)
class Help:
    """`ctx`, `ctx help` or `-h`/`--help` anywhere."""


@dataclass(frozen=True)
class HeadRef:
    """A head named on the command line."""

    ref: str


@dataclass(frozen=True)
class WorkTreeHead:
    """No head on the command line: the work tree."""


@dataclass(frozen=True)
class Request:
    """A diff or delta from `ref` to `head`. A delta's `base` is the branch the
    reviewed work forks from: its filter attributes come from there."""

    kind: Kind
    ref: str
    head: HeadRef | WorkTreeHead
    base: str | None = None


@dataclass(frozen=True)
class Failure:
    """Something the caller can fix: a `what - why` line, a fix, an exit code."""

    message: str
    fix: str
    code: int


def parse_args(argv: list[str]) -> Help | Request | Failure:
    """Read the command line; never touches git."""
    match argv:
        case [] | ["help"]:
            return Help()
        case _ if "-h" in argv or "--help" in argv:
            return Help()
        case ["delta", "--base", base, ref, *head] if len(head) <= 1:
            return Request("delta", ref, head_of(head), base)
        case ["diff" | "delta" as kind, ref, *head] if len(head) <= 1:
            return Request(kind, ref, head_of(head))
        case ["diff" | "delta" as kind, *_]:
            return Failure(
                f"ctx {kind}: takes <ref> [<head>], got {len(argv) - 1} arguments",
                f"ctx {kind} origin/main",
                2,
            )
        case _:
            return Failure(
                f"ctx: unknown command '{argv[0]}'. Commands: diff, delta. See ctx --help",
                "ctx --help",
                2,
            )


def head_of(given: list[str]) -> HeadRef | WorkTreeHead:
    """The head named after the ref, else the work tree."""
    match given:
        case [ref]:
            return HeadRef(ref)
        case _:
            return WorkTreeHead()


@dataclass(frozen=True)
class NoiseGlobs:
    """REVIEW_NOISE's globs, each a gitattributes(5) pattern that is neither
    negated nor holds whitespace, so one line in an attributes file each."""

    globs: tuple[str, ...]


def parse_noise(text: str) -> NoiseGlobs | Failure:
    """REVIEW_NOISE: one glob per line; blank and `#` lines skipped. A `!` is
    refused, as attributes take no negation, and so is whitespace, which would
    split the pattern into attributes."""
    globs: list[str] = []
    for line in text.splitlines():
        match line.strip():
            case "":
                continue
            case comment if comment.startswith("#"):
                continue
            case bad if bad.startswith("!") or any(c.isspace() for c in bad):
                return Failure(
                    f"ctx: REVIEW_NOISE line '{bad}' is negated or holds whitespace",
                    "one gitattributes pattern per line, no spaces; to exempt a path, unset it in .gitattributes",
                    2,
                )
            case glob:
                globs.append(files_under(glob))
    return NoiseGlobs(tuple(globs))


def files_under(glob: str) -> str:
    """A gitignore-style `dir/` as the files under it: an attribute pattern
    ending in `/` matches no file. As in gitignore, a pattern whose only `/`
    is that last one matches at any depth."""
    match glob.removesuffix("/"):
        case body if body == glob:
            return glob
        case body if "/" in body:
            return f"{body}/**"
        case body:
            return f"**/{body}/**"


# ---- Resolving refs ---------------------------------------------------------


@dataclass(frozen=True)
class Committed:
    """A head given as a ref: its commit and that commit's tree."""

    ref: str
    commit: str
    tree: str


@dataclass(frozen=True)
class WorkTree:
    """The work tree, snapshot to a tree object on top of the HEAD commit."""

    commit: str
    tree: str


type Head = Committed | WorkTree


@dataclass(frozen=True)
class DiffRange:
    """merge-base(base, head) .. head."""

    base: str
    merge_base: str
    head: Head


@dataclass(frozen=True)
class DeltaRange:
    """prev .. head, and whether prev is an ancestor of head.

    `attributes_from` is merge-base(base, head), else the empty tree: never
    prev, a commit the reviewed work wrote, so it cannot hide its own files.
    """

    prev: str
    prev_commit: str
    head: Head
    ancestor: bool
    attributes_from: str


type Range = DiffRange | DeltaRange


def resolve(repo: Path, request: Request) -> Range | Failure:
    """Turn the refs into commits and a head tree; snapshots the work tree."""
    head = resolve_head(repo, request)
    match head:
        case Failure():
            return head
        case Committed() | WorkTree():
            pass
    match request.kind:
        case "diff":
            return resolve_diff(repo, request.ref, head)
        case "delta":
            return resolve_delta(repo, request.ref, head, request.base)


def resolve_head(repo: Path, request: Request) -> Head | Failure:
    match request.head:
        case WorkTreeHead():
            commit = rev_parse(repo, "HEAD")
            match commit:
                case None:
                    return Failure(
                        f"ctx {request.kind}: HEAD is not a commit - the repo has no commits yet",
                        "git commit, then rerun",
                        2,
                    )
                case str():
                    return WorkTree(commit, snapshot(repo))
        case HeadRef(ref=ref):
            commit = rev_parse(repo, ref)
            match commit:
                case None:
                    return Failure(
                        f"ctx {request.kind}: unknown ref '{ref}' - not a commit in this repo",
                        f"git fetch origin && ctx {request.kind} {request.ref} {ref}",
                        2,
                    )
                case str():
                    return Committed(
                        ref,
                        commit,
                        decoded(git(repo, "rev-parse", f"{commit}^{{tree}}")),
                    )


def resolve_diff(repo: Path, base: str, head: Head) -> DiffRange | Failure:
    base_commit = rev_parse(repo, base)
    if base_commit is None:
        return Failure(
            f"ctx diff: unknown ref '{base}' - not a commit in this repo",
            "git fetch origin main && ctx diff origin/main",
            2,
        )
    found = run_git(repo, "merge-base", base_commit, head.commit)
    match found.returncode:
        case 0:
            return DiffRange(base, decoded(found.stdout), head)
        case _:
            return Failure(
                f"ctx diff: no merge-base between '{base}' and the head - unrelated histories",
                f"ctx delta {base}",
                2,
            )


def resolve_delta(
    repo: Path, prev: str, head: Head, base: str | None
) -> DeltaRange | Failure:
    prev_commit = rev_parse(repo, prev)
    if prev_commit is None:
        return Failure(
            f"ctx delta: {prev} is not a commit here - pruned or never fetched",
            "git fetch origin <branch>, or review the whole branch: ctx diff origin/main",
            2,
        )
    attributes_from = delta_attributes(repo, base, head)
    match attributes_from:
        case Failure():
            return attributes_from
        case str():
            ancestor = run_git(
                repo, "merge-base", "--is-ancestor", prev_commit, head.commit
            )
            return DeltaRange(
                prev, prev_commit, head, ancestor.returncode == 0, attributes_from
            )


def delta_attributes(repo: Path, base: str | None, head: Head) -> str | Failure:
    """merge-base(base, head); with no base, the empty tree, so only ctx's
    defaults and REVIEW_NOISE apply."""
    match base:
        case None:
            return decoded(git(repo, "mktree", input=b""))
        case str():
            found = run_git(repo, "merge-base", base, head.commit)
            match found.returncode:
                case 0:
                    return decoded(found.stdout)
                case _:
                    return Failure(
                        f"ctx delta: no merge-base between --base '{base}' and the head",
                        "git fetch origin && ctx delta --base origin/main <prev>",
                        2,
                    )


def snapshot(repo: Path) -> str:
    """The work tree as a tree object, through a temp index.

    The temp index starts as a copy of the real one, so git's stat cache keeps
    `add -A` fast; the real index is never written. The new blobs land in the
    object store, the only write outside the ctx store.
    """
    real_index = repo / decoded(git(repo, "rev-parse", "--git-path", "index"))
    with temp_index() as (index, env):
        if real_index.exists():
            _ = shutil.copyfile(real_index, index)
        _ = git(repo, "add", "--all", env=env)
        return decoded(git(repo, "write-tree", env=env))


@contextmanager
def temp_index() -> Generator[tuple[Path, dict[str, str]]]:
    """A path for an index of our own, and the git env that points at it."""
    with tempfile.TemporaryDirectory(prefix="ctx-index-") as tmp:
        index = Path(tmp) / "index"
        yield index, {**os.environ, "GIT_INDEX_FILE": str(index)}


# ---- Building a folder ------------------------------------------------------


def from_commit(target: Range) -> str:
    match target:
        case DiffRange(merge_base=sha) | DeltaRange(prev_commit=sha):
            return sha


def attributes_commit(target: Range) -> str:
    """The tree whose .gitattributes the filters read: one the reviewed work
    did not write."""
    match target:
        case DiffRange(merge_base=sha) | DeltaRange(attributes_from=sha):
            return sha


def kind_of(target: Range) -> Kind:
    match target:
        case DiffRange():
            return "diff"
        case DeltaRange():
            return "delta"


def key(target: Range, version: str, noise: NoiseGlobs) -> str:
    """Every input the folder depends on; the refs' names are not among them."""
    parts = [
        kind_of(target),
        from_commit(target),
        attributes_commit(target),
        target.head.commit,
        target.head.tree,
        version,
        "\n".join(noise.globs),
    ]
    return hashlib.sha256("\0".join(parts).encode()).hexdigest()[:16]


def build(repo: Path, target: Range, noise: NoiseGlobs) -> Files:
    """The folder's files. Every diff is from a commit to a tree, so committed
    heads and work tree snapshots take the same path."""
    start, tree = from_commit(target), target.head.tree
    patch = git(repo, "diff", *DIFF_FLAGS, start, tree)
    names = nul_split(git(repo, "diff", *DIFF_FLAGS, "--name-only", "-z", start, tree))
    files: Files = {
        "index": index_of(patch, names),
        "status": git(repo, "diff", *DIFF_FLAGS, "--name-status", start, tree),
        "stat": git(
            repo,
            "diff",
            *DIFF_FLAGS,
            "--stat=200",
            "--stat-graph-width=40",
            start,
            tree,
        ),
        "log": git(
            repo, "log", "--oneline", "--no-decorate", f"{start}..{target.head.commit}"
        ),
        "diff": patch,
    } | sources(repo, target, names, noise)
    match target:
        case DeltaRange(ancestor=ancestor):
            return files | {"ancestor": b"yes\n" if ancestor else b"no\n"}
        case DiffRange():
            return files


# The user's git config must not change what a folder holds. `-M` finds
# renames at git's default 50% similarity, as GitHub's PR diff does.
DIFF_FLAGS = (
    "-M",
    "--no-color",
    "--no-ext-diff",
    "--no-textconv",
    "--src-prefix=a/",
    "--dst-prefix=b/",
)


def index_of(patch: bytes, names: list[bytes]) -> bytes:
    """`<path> <first> <last>` per file: its 1-based line range in `patch`.

    `names` come from `--name-only -z`, which lists the files in the order the
    patch does, so paths need no parsing out of the headers.
    """
    lines = split_lines(patch)
    starts = [i + 1 for i, line in enumerate(lines) if line.startswith(b"diff --git ")]
    if len(starts) != len(names):
        raise RuntimeError(
            f"{len(names)} names for {len(starts)} file sections in the diff"
        )
    ends = [start - 1 for start in starts[1:]] + ([len(lines)] if starts else [])
    return b"".join(
        name + f" {first} {last}\n".encode()
        for name, first, last in zip(names, starts, ends, strict=True)
    )


def split_lines(data: bytes) -> list[bytes]:
    """Lines as `sed -n` counts them: split on `\\n` only, unlike `splitlines`,
    which also splits on form feeds and Unicode separators."""
    lines = data.split(b"\n")
    return lines[:-1] if lines[-1] == b"" else lines


def nul_split(data: bytes) -> list[bytes]:
    """The names in git's `-z` output, which ends each in a NUL."""
    return [name for name in data.split(b"\0") if name]


# ---- Rules, similar commits and filtered paths ------------------------------


def sources(repo: Path, target: Range, names: list[bytes], noise: NoiseGlobs) -> Files:
    """What a reviewer reads beside the diff, for the changed paths `names`.
    Each file is always there, empty when nothing applies."""
    match names:
        case []:
            # `git log` with no paths would list the whole history.
            return {"rules": b"", "similar": b""} | dict.fromkeys(FILTERS, b"")
        case _:
            touched = [PurePosixPath(os.fsdecode(n)) for n in names]
            changed = set(touched)
            return {
                "rules": b"".join(
                    os.fsencode(f"{path}{UNTRUSTED if path in changed else ''}\n")
                    for path in rules(repo, target.head.tree, touched)
                ),
                "similar": similar(repo, from_commit(target), names),
            } | filtered(
                repo, attributes_commit(target), names, added(repo, target), noise
            )


def added(repo: Path, target: Range) -> set[bytes]:
    """The paths the from commit lacks. A file renamed or copied into a path
    counts, so a PR cannot hide new code by moving it under vendor/. A
    delta's are those absent at prev: one the PR added in an earlier round
    was added in that round's diff.

    `--no-renames` makes every new path an A row, whatever `-M` or the
    user's config would pair it with."""
    return set(
        nul_split(
            git(
                repo,
                "diff",
                "--no-renames",
                "--name-only",
                "-z",
                "--diff-filter=A",
                from_commit(target),
                target.head.tree,
            )
        )
    )


# Instruction files in each directory: Claude Code's in the order it reads
# them, then Codex's, Gemini's, Cursor's legacy one and Copilot's repo-wide one.
INSTRUCTIONS = (
    "CLAUDE.md",
    ".claude/CLAUDE.md",
    "AGENTS.md",
    "AGENTS.override.md",
    ".claude/AGENTS.md",
    "GEMINI.md",
    ".cursorrules",
    ".github/copilot-instructions.md",
)
# Where GitHub looks for CONTRIBUTING, first found wins.
CONTRIBUTING_DIRS = (".github", ".", "docs")


# A rule file's front matter lines, None when it has none.
type Front = list[str] | None


@dataclass(frozen=True)
class Scoped:
    """Rule files under `folder` at the repo root, at any depth, named
    `*<suffix>`; each listed when `applies(its front matter, touched)`."""

    folder: str
    suffix: str
    applies: Callable[[Front, list[PurePosixPath]], bool]


def claude_rule(front: Front, touched: list[PurePosixPath]) -> bool:
    """A rule with no `paths:` always loads, as in Claude Code."""
    match front_list(front, "paths"):
        case None:
            return True
        case globs:
            return any(matches(g, str(path)) for g in globs for path in touched)


def cursor_rule(front: Front, touched: list[PurePosixPath]) -> bool:
    """Cursor applies a rule always (`alwaysApply: true`) or to the files its
    `globs` match. Any other rule loads only when a model or the user picks
    it, which a review never does."""
    match (front_list(front, "alwaysApply"), front_list(front, "globs")):
        case ([flag], _) if flag.lower() == "true":
            return True
        case (_, None):
            return False
        case (_, globs):
            return anchored_hit(globs, touched)


def copilot_instructions(front: Front, touched: list[PurePosixPath]) -> bool:
    """Copilot code review applies a file to the paths its `applyTo` matches,
    unless `excludeAgent: code-review` keeps it out of review."""
    match (front_list(front, "excludeAgent"), front_list(front, "applyTo")):
        case (agents, _) if agents is not None and "code-review" in agents:
            return False
        case (_, None):
            return False
        case (_, globs):
            return anchored_hit(globs, touched)


def anchored_hit(globs: list[str], touched: list[PurePosixPath]) -> bool:
    """Cursor's `globs` and Copilot's `applyTo` match from the repo root:
    `*.ts` is a root file only, `**/*.ts` any."""
    return any(
        matches(f"/{g.removeprefix('/')}", str(path)) for g in globs for path in touched
    )


SCOPED = (
    Scoped(".claude/rules/", ".md", claude_rule),
    Scoped(".cursor/rules/", ".mdc", cursor_rule),
    Scoped(".github/instructions/", ".instructions.md", copilot_instructions),
)
# Lint and format configs, by file name, in the dialect `matches` takes.
LINT_CONFIGS = (
    ".editorconfig",
    ".pre-commit-config.yaml",
    "pyproject.toml",
    "ruff.toml",
    ".ruff.toml",
    "eslint.config.{js,mjs,cjs,ts}",
    ".eslintrc*",
    "biome.json",
    ".prettierrc*",
    ".golangci.y{a,}ml",
    ".hlint.yaml",
    "rustfmt.toml",
    "clippy.toml",
    ".shellcheckrc",
    ".typos.toml",
    "treefmt.toml",
    ".markdownlint*",
)


def rules(repo: Path, tree: str, touched: list[PurePosixPath]) -> list[PurePosixPath]:
    """The rule files in `tree` that apply to `touched`, each once: instruction
    files root first and nearest last (agents.md: the nearest wins), then
    CONTRIBUTING, then scoped rules in `SCOPED` order, then lint configs."""
    listed = nul_split(git(repo, "ls-tree", "-r", "-z", "--name-only", tree))
    by_dir: dict[PurePosixPath, list[PurePosixPath]] = {}
    for path in sorted(PurePosixPath(os.fsdecode(p)) for p in listed):
        by_dir.setdefault(path.parent, []).append(path)
    present = {path for paths in by_dir.values() for path in paths}
    dirs = sorted(
        {d for path in touched for d in path.parents},
        key=lambda d: (len(d.parts), d),
    )
    scoped = [
        (kind, p)
        for kind in SCOPED
        for p in sorted(present)
        if str(p).startswith(kind.folder) and str(p).endswith(kind.suffix)
    ]
    texts = blobs(repo, tree, [p for _, p in scoped])
    found = [
        *[d / name for d in dirs for name in INSTRUCTIONS if d / name in present],
        *contributing(by_dir),
        *[
            p
            for kind, p in scoped
            if p in texts
            and kind.applies(front_matter(texts[p].decode(errors="replace")), touched)
        ],
        *[
            p
            for d in dirs
            for p in by_dir.get(d, [])
            if any(matches(config, p.name) for config in LINT_CONFIGS)
        ],
    ]
    return list(dict.fromkeys(found))


def contributing(
    by_dir: dict[PurePosixPath, list[PurePosixPath]],
) -> list[PurePosixPath]:
    """The CONTRIBUTING file GitHub shows, if any: the first found in its order,
    any case, any or no extension."""
    return [
        p
        for d in CONTRIBUTING_DIRS
        for p in by_dir.get(PurePosixPath(d), [])
        if p.name.partition(".")[0].lower() == "contributing"
    ][:1]


def blobs(
    repo: Path, tree: str, paths: list[PurePosixPath]
) -> dict[PurePosixPath, bytes]:
    """Each path's bytes in `tree`, a symlink inside the repo followed. A path
    git answers with no blob (missing, a link out of the repo, dangling, a loop,
    notdir, a tree) is left out."""
    out = git(
        repo,
        "cat-file",
        "--batch",
        "--follow-symlinks",
        input=b"".join(f"{tree}:".encode() + os.fsencode(p) + b"\n" for p in paths),
    )
    found: dict[PurePosixPath, bytes] = {}
    for path in paths:
        header, _, out = out.partition(b"\n")
        # Replies per git-cat-file(1) BATCH OUTPUT; a body ends in one newline.
        match header.split(b" "):
            case [*_, b"missing" | b"ambiguous"]:
                pass
            case [_, b"blob", size]:
                found[path] = out[: int(size)]
                out = out[int(size) + 1 :]
            case [*_, size]:
                out = out[int(size) + 1 :]
            case _:
                raise GitError("git cat-file --batch: an empty reply")
    return found


def front_matter(text: str) -> Front:
    """The lines of a rule's leading `---` block; None when it has none or the
    block never closes."""
    match text.splitlines():
        case ["---", *rest] if "---" in rest:
            return rest[: rest.index("---")]
        case _:
            return None


def front_list(front: Front, name: str) -> list[str] | None:
    """The values of top-level key `name`: a YAML block list or a comma string;
    a scalar is a one-item list. None when there are none, which Claude Code
    reads as "always load" for `paths`."""
    lines = front or []
    for i, line in enumerate(lines):
        key, colon, value = line.partition(":")
        match (key == name, colon, uncommented(value)):
            case (True, ":", ""):
                return block_list(lines[i + 1 :]) or None
            case (True, ":", inline):
                return comma_list(inline) or None
            case _:
                pass
    return None


def block_list(lines: list[str]) -> list[str]:
    """`- item` lines up to the first line that is none, skipping blanks and
    `#` comments."""
    items: list[str] = []
    for line in lines:
        match line.strip():
            case "" | "-":
                continue
            case comment if comment.startswith("#"):
                continue
            case item if item.startswith("- "):
                items.append(scalar(item[2:]))
            case _:
                break
    return [item for item in items if item]


def comma_list(value: str) -> list[str]:
    """`a, b` or `"a, b"`; a comma inside `{}` is a brace group's, not a
    separator."""
    parts = [p.strip() for p in top_level_split(scalar(value))]
    return [part for part in parts if part]


def top_level_split(text: str) -> list[str]:
    parts: list[str] = []
    depth, begin = 0, 0
    for i, char in enumerate(text):
        match char:
            case "{":
                depth += 1
            case "}":
                depth = max(depth - 1, 0)
            case "," if depth == 0:
                parts.append(text[begin:i])
                begin = i + 1
            case _:
                pass
    return [*parts, text[begin:]]


def scalar(text: str) -> str:
    """A YAML scalar's text: quotes dropped, a bare one's ` #` comment cut.
    Escapes are not decoded."""
    text = text.strip()
    match text[:1]:
        case '"' | "'" as quote if quote in text[1:]:
            return text[1 : text.index(quote, 1)]
        case _:
            return uncommented(text)


def uncommented(text: str) -> str:
    stripped = text.strip()
    return "" if stripped.startswith("#") else stripped.partition(" #")[0].strip()


def matches(pattern: str, path: str) -> bool:
    """Whether a Claude Code rule's `paths:` glob matches a repo path, per the
    "Path-specific rules" docs: `{a,b}` expands; a pattern holding a `/`
    anywhere is anchored at the root (as in gitignore), else it matches at any
    depth; `\\[` is a literal `[`; an unclosed `[` matches nothing."""
    return any(matches_one(p, PurePosixPath(path)) for p in expand_braces(pattern))


def matches_one(pattern: str, path: PurePosixPath) -> bool:
    glob = pattern.removeprefix("/").replace("\\[", "[[]")
    match (glob, "/" in pattern):
        case ("", _):
            return False
        case (_, _) if unclosed_bracket(glob):
            return False
        case (_, True):
            return path.full_match(glob)
        case (_, False):
            return path.full_match(glob) or path.full_match(f"**/{glob}")


def unclosed_bracket(glob: str) -> bool:
    """A `[` with no `]` after it; `[]...]` and `[!]...]` hold a literal `]`."""
    i = glob.find("[")
    while i != -1:
        body = i + 1
        body += glob[body : body + 1] in {"!", "^"}
        body += glob[body : body + 1] == "]"
        close = glob.find("]", body)
        if close == -1:
            return True
        i = glob.find("[", close + 1)
    return False


def expand_braces(pattern: str) -> list[str]:
    """Bash brace expansion: `{a,b}` gives one pattern per item, groups
    multiply; a group with no comma, or unclosed, stays literal."""
    depth, begin, commas = 0, 0, list[int]()
    for i, char in enumerate(pattern):
        match char:
            case "{":
                if depth == 0:
                    begin, commas = i, []
                depth += 1
            case "," if depth == 1:
                commas.append(i)
            case "}" if depth > 0:
                depth -= 1
                if depth == 0 and commas:
                    head, tail = pattern[:begin], pattern[i + 1 :]
                    return [
                        expanded
                        for a, b in pairwise([begin, *commas, i])
                        for expanded in expand_braces(head + pattern[a + 1 : b] + tail)
                    ]
            case _:
                pass
    return [pattern]


def similar(repo: Path, start: str, names: list[bytes]) -> bytes:
    """Up to 10 commits on `names` from `start` back: the PR's own are not
    among them. Paths go on stdin after a `--` line (git-rev-list `--stdin`),
    clear of the argv limit, and literal, never pathspec magic."""
    return git(
        repo,
        "--literal-pathspecs",
        "log",
        "-n10",
        "--no-merges",
        "--no-show-signature",
        "--format=%H %s",
        start,
        "--stdin",
        input=b"--\n" + b"".join(name + b"\n" for name in names),
    )


def filtered(
    repo: Path,
    attributes_from: str,
    names: list[bytes],
    added: set[bytes],
    noise: NoiseGlobs,
) -> Files:
    """Per filter, the paths of `names` whose attribute is set or true.

    Read from `attributes_from`, a tree the reviewed work did not write, so a
    PR that edits `.gitattributes` cannot hide its own files. Its
    `.gitattributes` override the defaults and REVIEW_NOISE, which sit in
    `core.attributesFile`, as on GitHub. The defaults skip the `added`
    paths: a guess must never hide a file the PR adds, such as its own
    `vendor/` code. The repo's `.gitattributes` and REVIEW_NOISE, its
    owner's word, still filter them. A path may land in more than one filter.
    """
    own = "".join(f"{glob} review-noise\n" for glob in noise.globs)
    hits = set_attributes(
        repo,
        attributes_from,
        [n for n in names if n not in added],
        NOISE_DEFAULTS + own,
    ) | set_attributes(repo, attributes_from, [n for n in names if n in added], own)
    return {
        file: b"".join(
            path + b"\n" for path in names if (path, attribute.encode()) in hits
        )
        for file, attribute in FILTERS.items()
    }


def set_attributes(
    repo: Path, attributes_from: str, names: list[bytes], defaults: str
) -> set[tuple[bytes, bytes]]:
    """The (path, attribute) pairs of FILTERS set or true on `names`, with
    `defaults` as `core.attributesFile`. Read through a temp index:
    `check-attr --source` needs git 2.40, and ctx runs the session's git."""
    with temp_index() as (index, env):
        attributes = index.parent / "attributes"
        _ = attributes.write_text(defaults)
        _ = git(repo, "read-tree", attributes_from, env=env)
        out = git(
            repo,
            "-c",
            f"core.attributesFile={attributes}",
            "check-attr",
            "--cached",
            "--stdin",
            "-z",
            *FILTERS.values(),
            env=env,
            input=b"".join(name + b"\0" for name in names),
        )
    fields = out.split(b"\0")
    return {
        (path, attribute)
        for path, attribute, value in zip(
            fields[0::3], fields[1::3], fields[2::3], strict=False
        )
        if value in {b"set", b"true"}
    }


# Linguist's path-only generated.rb and vendor.yml rules, plus lockfiles and
# snapshots it misses, as gitattributes(5) lines. Content checks (minified,
# "Code generated") are left out. Lockfiles and vendored code are filtered,
# though they pin or hold what builds run: a repo that reviews one opts it back
# in with `-linguist-generated` or `-linguist-vendored` in its .gitattributes,
# as this repo does for flake.lock. Never a script or allowlist that runs or
# vets what runs (gradlew, mvnw, gradle/wrapper, .yarn/releases, .pnp.*,
# .secrets.baseline): no repo would think to opt one back in. They never apply
# to a file the PR adds (see `filtered`): a large vendor import is the review
# lead's to defer, with a reason.
NOISE_DEFAULTS = """\
package-lock.json linguist-generated
npm-shrinkwrap.json linguist-generated
pnpm-lock.yaml linguist-generated
yarn.lock linguist-generated
bun.lock linguist-generated
bun.lockb linguist-generated
deno.lock linguist-generated
composer.lock linguist-generated
Gemfile.lock linguist-generated
Cargo.lock linguist-generated
Cargo.toml.orig linguist-generated
go.sum linguist-generated
Gopkg.lock linguist-generated
glide.lock linguist-generated
poetry.lock linguist-generated
pdm.lock linguist-generated
uv.lock linguist-generated
pixi.lock linguist-generated
Pipfile.lock linguist-generated
flake.lock linguist-generated
MODULE.bazel.lock linguist-generated
Package.resolved linguist-generated
.terraform.lock.hcl linguist-generated
Manifest.toml linguist-generated
JuliaManifest.toml linguist-generated
*.js.map linguist-generated
*.css.map linguist-generated
**/__snapshots__/** linguist-generated
**/.idea/** linguist-generated
**/Pods/** linguist-generated
**/Carthage/Build/** linguist-generated
**/node_modules/** linguist-vendored
**/bower_components/** linguist-vendored
**/vendor/** linguist-vendored
**/vendors/** linguist-vendored
**/third_party/** linguist-vendored
**/third-party/** linguist-vendored
*.min.js linguist-vendored
*.min.css linguist-vendored
*-min.js linguist-vendored
*-min.css linguist-vendored
"""


def materialize(store: Path, name: str, make: Callable[[], Files]) -> tuple[Path, bool]:
    """The folder `store/name` and whether it was there already.

    Builds into a temp folder and renames it into place. When another build
    won the rename, its folder stays and this one's temp folder goes.
    """
    final = store / name
    if final.is_dir():
        return final, True
    store.mkdir(parents=True, exist_ok=True)
    tmp = Path(tempfile.mkdtemp(prefix=".tmp-", dir=store))
    for file, data in make().items():
        _ = (tmp / file).write_bytes(data)
    try:
        _ = tmp.rename(final)
    except OSError as error:
        match error.errno:
            case errno.EEXIST | errno.ENOTEMPTY:
                shutil.rmtree(tmp)
            case _:
                raise
    return final, False


# ---- The manifest -----------------------------------------------------------


def manifest(folder: Path, target: Range, *, cached: bool) -> str:
    """What stdout says: the folder alone on line 1, then facts about it."""
    stat = (folder / "stat").read_bytes()
    count, added, deleted = stat_totals(stat)
    rows = [
        f"  {name:<10}{line_count(folder / name):>4}  {meaning(name, target)}"
        for name in MEANINGS
        if (folder / name).exists()
    ]
    return "\n".join(
        [
            str(folder),
            describe(target),
            f"{count} files, +{added} -{deleted}, cached: {'yes' if cached else 'no'}",
            *rows,
            f"read: index, then diff per file with {READ_RANGE}",
            "",
        ]
    )


def describe(target: Range) -> str:
    match target:
        case DiffRange(base=base, merge_base=merge_base, head=head):
            return f"diff {base} (merge-base {merge_base[:7]}) .. {head_label(head)}"
        case DeltaRange(prev=prev, head=head, ancestor=ancestor):
            fact = (
                "yes"
                if ancestor
                else "no (history rewritten: delta includes rebase changes)"
            )
            return f"delta {prev} .. {head_label(head)}, ancestor: {fact}"


def head_label(head: Head) -> str:
    match head:
        case Committed(ref=ref, commit=commit):
            return f"{ref} {commit[:7]}"
        case WorkTree(commit=commit, tree=tree):
            return f"work tree (HEAD {commit[:7]}, tree {tree[:7]})"


def meaning(name: str, target: Range) -> str:
    match target:
        case DiffRange():
            span = "merge-base..head"
        case DeltaRange():
            span = "prev..head"
    return MEANINGS[name].format(range=span)


def stat_totals(stat: bytes) -> tuple[int, int, int]:
    """Files, insertions and deletions from `git diff --stat`'s summary line."""
    found = STAT_SUMMARY.search(stat)
    match found:
        case None:
            return 0, 0, 0
        case re.Match():
            return tuple(int(group or 0) for group in found.groups())  # pyright: ignore[reportReturnType]


def line_count(path: Path) -> int:
    return len(split_lines(path.read_bytes()))


# ---- The shell --------------------------------------------------------------


def repo_slug(origin_url: str | None, toplevel: Path) -> str:
    """`<owner>-<repo>` from the origin URL, else the top-level folder's name."""
    match origin_url:
        case None:
            return toplevel.name
        case str(url):
            parts = [
                p
                for p in re.split(
                    r"[/:]", url.strip().removesuffix("/").removesuffix(".git")
                )
                if p
            ]
            return "-".join(parts[-2:]) if len(parts) >= 2 else toplevel.name  # noqa: PLR2004


def ctx(
    cwd: Path, request: Request, store: Path, version: str, noise: NoiseGlobs
) -> str | Failure:
    """Resolve, build on a miss, and return the manifest, or the failure."""
    top = run_git(cwd, "rev-parse", "--show-toplevel")
    if top.returncode != 0:
        return Failure(
            f"ctx: not inside a git work tree (cwd {cwd})",
            "cd <repo> or git -C <repo> ... ; ctx runs in the current repo",
            2,
        )
    repo = Path(decoded(top.stdout))
    target = resolve(repo, request)
    match target:
        case Failure():
            return target
        case DiffRange() | DeltaRange():
            store.mkdir(parents=True, exist_ok=True)
            if store.stat().st_uid != os.getuid():
                return Failure(
                    f"ctx: {store} belongs to another account - its folders cannot be trusted",
                    f"sudo rm -rf {store}, then rerun",
                    1,
                )
            origin = run_git(repo, "config", "--get", "remote.origin.url")
            slug = repo_slug(
                decoded(origin.stdout) if origin.returncode == 0 else None, repo
            )
            folder, cached = materialize(
                store / slug / request.kind,
                key(target, version, noise),
                lambda: build(repo, target, noise),
            )
            return manifest(folder, target, cached=cached)


def main(argv: list[str], cwd: Path, store: Path = STORE, noise: str = "") -> int:
    """`noise` is REVIEW_NOISE's text."""
    match (parse_args(argv), parse_noise(noise)):
        case (Help(), _):
            _ = sys.stdout.write(HELP)
            return 0
        case (Failure() as failure, _) | (Request(), Failure() as failure):
            return report(failure)
        case (Request() as parsed, NoiseGlobs() as globs):
            version = hashlib.sha256(Path(__file__).read_bytes()).hexdigest()
            try:
                result = ctx(cwd, parsed, store, version, globs)
            except GitError as error:
                return report(
                    Failure(
                        f"ctx {parsed.kind}: git failed - {error}",
                        "run that git command in the repo to see why",
                        1,
                    )
                )
            except OSError as error:
                return report(
                    Failure(
                        f"ctx {parsed.kind}: cannot build the folder - {error}",
                        f"df -h {store.parent}; check write access to {store}",
                        1,
                    )
                )
            match result:
                case str():
                    _ = sys.stdout.write(result)
                    return 0
                case Failure():
                    return report(result)


def report(failure: Failure) -> int:
    _ = sys.stderr.write(f"{failure.message}\nfix: {failure.fix}\n")
    return failure.code


def rev_parse(repo: Path, ref: str) -> str | None:
    found = run_git(
        repo,
        "rev-parse",
        "--verify",
        "--quiet",
        "--end-of-options",
        f"{ref}^{{commit}}",
    )
    return decoded(found.stdout) if found.returncode == 0 else None


class GitError(Exception):
    """A git command that should not fail did: an outage, not a bad ref."""


def git(
    repo: Path,
    *args: str,
    env: dict[str, str] | None = None,
    input: bytes | None = None,  # noqa: A002 - subprocess.run's own name
) -> bytes:
    done = run_git(repo, *args, env=env, input=input)
    if done.returncode != 0:
        raise GitError(f"git {' '.join(args)}: {decoded(done.stderr)}")
    return done.stdout


def run_git(
    repo: Path,
    *args: str,
    env: dict[str, str] | None = None,
    input: bytes | None = None,  # noqa: A002 - subprocess.run's own name
) -> subprocess.CompletedProcess[bytes]:
    """Bytes, never text: a diff holds whatever encoding the files use."""
    return subprocess.run(
        ["git", *args],
        cwd=repo,
        env=env,
        input=input,
        check=False,
        capture_output=True,
    )


def decoded(raw: bytes) -> str:
    """A ref, sha, path or message from git; bytes that are not UTF-8 survive
    as surrogates, as in `os.fsdecode`."""
    return os.fsdecode(raw).strip()


if __name__ == "__main__":
    # CTX_STORE moves the store for a test that runs the built ctx: a darwin
    # nix build shares the host's /tmp, so /tmp/ctx would end up owned by a
    # build user, which every other account then refuses.
    store = os.environ.get("CTX_STORE")
    sys.exit(
        main(
            sys.argv[1:],
            Path.cwd(),
            Path(store) if store else STORE,
            os.environ.get("REVIEW_NOISE", ""),
        )
    )
