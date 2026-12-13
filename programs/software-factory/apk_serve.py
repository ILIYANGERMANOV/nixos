"""Serves one debug APK to the owner's phone over the tailnet: `apk-serve <apk>`.

Copies the APK into ~/.cache/apk-serve under a name made of its repository,
branch and commit, then restarts a transient user unit that serves that
directory with the stock http.server on PORT. One APK at a time: each call
replaces the file and the unit. Prints the URL on stdout, messages on stderr.
Stdlib only.
"""

import fcntl
import http.client
import json
import os
import re
import shutil
import subprocess
import sys
import time
from dataclasses import dataclass
from http import HTTPStatus
from pathlib import Path
from typing import NewType, cast

NAME = "apk-serve"
# The last port of the tailnet-only range 3000-3099; dev servers keep the rest.
PORT = 3099
# RuntimeMaxSec counts from the unit's start, which is the last call.
LIFETIME = "4h"
READY_SECONDS = 10.0
# NAME_MAX of every Linux filesystem the cache may sit on.
NAME_MAX_BYTES = 255
# RFC 3986 unreserved characters but `~`: the name is a URL path segment as is.
UNSAFE = re.compile(r"[^A-Za-z0-9._-]")
# A zip's local file header signature (APPNOTE.TXT 4.3.7): every APK opens with it.
ZIP_MAGIC = b"PK\x03\x04"

USAGE = f"""usage: {NAME} <path-to-apk>

Serves the APK at http://<host>:{PORT}/<repo>-<branch>-<sha>.apk and prints that
URL. The link lasts {LIFETIME} after the last call; each call replaces the last APK."""

RepoName = NewType("RepoName", str)
Branch = NewType("Branch", str)
Sha = NewType("Sha", str)
ApkFileName = NewType("ApkFileName", str)
# Tailscale's Self.DNSName, such as `box.tailnet.ts.net.`: never empty.
DnsName = NewType("DnsName", str)


@dataclass(frozen=True)
class Help:
    pass


@dataclass(frozen=True)
class Serve:
    apk: Path


@dataclass(frozen=True)
class UsageError:
    message: str


type Arguments = Help | Serve | UsageError


@dataclass(frozen=True)
class Served:
    pass


@dataclass(frozen=True)
class Foreign:
    """Something else answered on the port: another server, or ours failed to bind."""

    status: int


@dataclass(frozen=True)
class Failed:
    message: str


@dataclass(frozen=True)
class Urls:
    bare: str
    fqdn: str


def main(arguments: list[str]) -> int:
    match parse_arguments(arguments):
        case Help():
            print(USAGE)
            return 0
        case UsageError(message):
            _say(message)
            print(USAGE, file=sys.stderr)
            return 2
        case Serve(apk):
            match serve(apk):
                case Failed(message):
                    _say(message)
                    return 1
                case Urls(bare, full):
                    print(bare)
                    _say(f"or, if the bare host does not resolve: {full}")
                    return 0


def serve(apk: Path) -> Urls | Failed:
    if not apk.is_file():
        return Failed(f"{apk}: no such file")
    if isinstance(zipped := _read_zip_header(apk), Failed):
        return zipped
    if isinstance(file_name := _read_file_name(apk), Failed):
        return file_name
    if isinstance(dns := _read_dns_name(), Failed):
        return dns
    if isinstance(started := _restart(apk, file_name), Failed):
        return started
    return urls(dns, file_name)


def _read_zip_header(apk: Path) -> None | Failed:
    try:
        with apk.open("rb") as file:
            head = file.read(len(ZIP_MAGIC))
    except OSError as error:
        return Failed(f"{apk}: {error.strerror}")
    return zip_header(apk, head)


def _read_file_name(apk: Path) -> ApkFileName | Failed:
    """Any git failure fails: outside git, a detached HEAD or an unborn branch."""
    git = ["git", "-C", str(apk.parent)]
    if isinstance(branch := _run([*git, "symbolic-ref", "--short", "HEAD"]), Failed):
        return branch
    if isinstance(sha := _run([*git, "rev-parse", "--short", "HEAD"]), Failed):
        return sha
    if isinstance(
        common_dir := _run(
            [*git, "rev-parse", "--path-format=absolute", "--git-common-dir"]
        ),
        Failed,
    ):
        return common_dir
    return apk_file_name(
        repo_name(Path(common_dir.strip())), Branch(branch.strip()), Sha(sha.strip())
    )


def _read_dns_name() -> DnsName | Failed:
    """Read at runtime, never written down: this repository is public."""
    match _run(["tailscale", "status", "--json"]):
        case Failed() as failed:
            return failed
        case status:
            return dns_name(status)


def _restart(apk: Path, file_name: ApkFileName) -> None | Failed:
    """Replaces the served APK and the unit, one call at a time.

    No test runs two calls at once: it would need the user manager and the port,
    and would be flaky. The lock is the guard. It sits outside the cache, which
    every call empties.
    """
    cache = Path.home() / ".cache" / NAME
    lock = Path(os.environ["XDG_RUNTIME_DIR"]) / f"{NAME}.lock"
    with lock.open("w") as held:
        fcntl.flock(held, fcntl.LOCK_EX)
        # Exit 5 is "unit not loaded": nothing to stop. systemctl(1) documents
        # only 0-4; 5 is the LSB "not installed" code it returns here.
        if isinstance(
            stopped := _run(["systemctl", "--user", "stop", NAME], accepted=(0, 5)),
            Failed,
        ):
            return stopped
        # The server is stopped, so nobody downloads a partial copy.
        cache.mkdir(parents=True, exist_ok=True)
        for entry in cache.iterdir():
            entry.unlink()
        target = cache / file_name
        _ = shutil.copyfile(apk, target)
        if isinstance(
            started := _run(
                [
                    "systemd-run",
                    "--user",
                    f"--unit={NAME}",
                    "--collect",
                    "-p",
                    f"RuntimeMaxSec={LIFETIME}",
                    "-p",
                    "NoNewPrivileges=yes",
                    sys.executable,
                    "-I",
                    "-m",
                    "http.server",
                    str(PORT),
                    "--directory",
                    str(cache),
                ]
            ),
            Failed,
        ):
            return started
        return _await_served(file_name, target.stat().st_size)


def _await_served(file_name: ApkFileName, size: int) -> None | Failed:
    """systemd-run exits 0 even when the server then fails to bind, so ask it."""
    deadline = time.monotonic() + READY_SECONDS
    while time.monotonic() < deadline:
        connection = http.client.HTTPConnection("127.0.0.1", PORT, timeout=1)
        try:
            connection.request("HEAD", f"/{file_name}")
            response = connection.getresponse()
        except OSError:
            time.sleep(0.1)
            continue
        finally:
            connection.close()
        match served(response.status, response.getheader("Content-Length"), size):
            case Served():
                return None
            case Foreign(status):
                return Failed(
                    f"port {PORT} answered {status} without the APK: another server holds it? See journalctl --user -u {NAME}"
                )
    return Failed(
        f"nothing answered on port {PORT} within {READY_SECONDS:g} s: see journalctl --user -u {NAME}"
    )


def _run(argv: list[str], accepted: tuple[int, ...] = (0,)) -> str | Failed:
    try:
        done = subprocess.run(
            argv,
            capture_output=True,
            check=False,
            encoding="utf-8",
            errors="surrogateescape",
        )
    except OSError as error:
        return Failed(f"{argv[0]}: {error}")
    if done.returncode in accepted:
        return done.stdout
    return Failed(done.stderr.strip() or f"{' '.join(argv)} exited {done.returncode}")


def _say(message: str) -> None:
    print(f"{NAME}: {message}", file=sys.stderr)


def parse_arguments(arguments: list[str]) -> Arguments:
    match arguments:
        case ["--help" | "-h"]:
            return Help()
        case [path] if path.endswith(".apk"):
            return Serve(Path(path))
        case [path]:
            return UsageError(f"{path}: not an .apk file")
        case _:
            return UsageError("expects exactly one APK path")


def zip_header(apk: Path, head: bytes) -> None | Failed:
    """An APK is a zip archive: serving anything else hands the phone junk."""
    return (
        None
        if head == ZIP_MAGIC
        else Failed(f"{apk}: not an APK, it does not start with a zip header")
    )


def served(status: int, length: str | None, size: int) -> Served | Foreign:
    """Ours only when it returns exactly the bytes copied: a dev server's HTML fallback also says 200."""
    return (
        Served() if status == HTTPStatus.OK and length == str(size) else Foreign(status)
    )


def dns_name(status: str) -> DnsName | Failed:
    """Reads Self.DNSName from `tailscale status --json`; empty when logged out."""
    # Widens json's Any: the pattern below checks every part it reads.
    match cast("object", json.loads(status)):
        case {"Self": {"DNSName": str(name)}} if name:
            return DnsName(name)
        case _:
            return Failed(
                "tailscale reports no DNS name for this machine: is it logged in?"
            )


def repo_name(common_dir: Path) -> RepoName:
    """`~/repos/<name>/.git` -> `<name>`, from any worktree: never the worktree's own folder."""
    return RepoName(common_dir.parent.name)


def apk_file_name(repo: RepoName, branch: Branch, sha: Sha) -> ApkFileName:
    """`<repo>-<branch>-<sha>.apk`, one URL-safe path segment within NAME_MAX.

    The branch is cut first, then the repo; the sha, git's short hash, always stays.
    """
    tail = f"-{_url_safe(sha)}.apk"
    room = NAME_MAX_BYTES - len(tail) - 1
    kept_repo = _url_safe(repo)[:room]
    kept_branch = _url_safe(branch)[: room - len(kept_repo)]
    return ApkFileName(f"{kept_repo}-{kept_branch}{tail}")


def _url_safe(text: str) -> str:
    return UNSAFE.sub("-", text)


def urls(dns: DnsName, file_name: ApkFileName) -> Urls:
    """The bare host, as Chrome skips its HTTP warning for a single-label host.

    The FQDN drops its root dot, which a URL host must not carry.
    """
    return Urls(
        _url(dns.split(".", 1)[0], file_name),
        _url(dns.removesuffix("."), file_name),
    )


def _url(host: str, file_name: ApkFileName) -> str:
    return f"http://{host}:{PORT}/{file_name}"


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
