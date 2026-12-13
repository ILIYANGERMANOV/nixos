"""apk-serve's pure core: arguments, the zip header, the served check, the file name and the URLs."""

import json
import re
from pathlib import Path

import pytest
from apk_serve import (
    NAME_MAX_BYTES,
    ApkFileName,
    Branch,
    DnsName,
    Failed,
    Foreign,
    Help,
    RepoName,
    Serve,
    Served,
    Sha,
    Urls,
    UsageError,
    apk_file_name,
    dns_name,
    main,
    parse_arguments,
    repo_name,
    served,
    urls,
    zip_header,
)
from hypothesis import given
from hypothesis import strategies as st

DNS = DnsName("box.example.ts.net.")
SAFE_NAME = re.compile(r"[A-Za-z0-9._-]+\.apk")


def test_help_flags_ask_for_usage() -> None:
    assert parse_arguments(["--help"]) == Help()
    assert parse_arguments(["-h"]) == Help()


def test_one_apk_path_is_served() -> None:
    assert parse_arguments(["out/app-debug.apk"]) == Serve(Path("out/app-debug.apk"))


@pytest.mark.parametrize(
    "arguments",
    [[], ["app.zip"], ["app.apk", "other.apk"], ["--help", "app.apk"]],
)
def test_anything_but_one_apk_path_is_a_usage_error(arguments: list[str]) -> None:
    assert isinstance(parse_arguments(arguments), UsageError)


def test_help_prints_usage_on_stdout_and_succeeds(
    capsys: pytest.CaptureFixture[str],
) -> None:
    assert main(["--help"]) == 0
    assert capsys.readouterr().out.startswith("usage: apk-serve")


def test_a_non_apk_exits_2_with_usage_on_stderr_only(
    capsys: pytest.CaptureFixture[str],
) -> None:
    assert main(["app.zip"]) == 2
    output = capsys.readouterr()
    assert output.out == ""
    assert "not an .apk file" in output.err
    assert "usage: apk-serve" in output.err


def test_a_missing_apk_exits_1_with_nothing_on_stdout(
    tmp_path: Path, capsys: pytest.CaptureFixture[str]
) -> None:
    missing = tmp_path / "app.apk"

    assert main([str(missing)]) == 1
    output = capsys.readouterr()
    assert output.out == ""
    assert f"{missing}: no such file" in output.err


def test_a_non_zip_apk_exits_1_before_reading_git(
    tmp_path: Path, capsys: pytest.CaptureFixture[str]
) -> None:
    # Outside any repository: a git call would fail with git's own message.
    text = tmp_path / "app.apk"
    _ = text.write_text("not a zip")

    assert main([str(text)]) == 1
    output = capsys.readouterr()
    assert output.out == ""
    assert (
        output.err
        == f"apk-serve: {text}: not an APK, it does not start with a zip header\n"
    )


def test_a_zip_header_passes() -> None:
    assert zip_header(Path("app.apk"), b"PK\x03\x04") is None


@pytest.mark.parametrize("head", [b"", b"PK\x03", b"PK\x05\x06", b"<htm"])
def test_anything_but_a_zip_header_fails(head: bytes) -> None:
    assert isinstance(zip_header(Path("app.apk"), head), Failed)


def test_ok_with_the_copied_size_is_ours() -> None:
    assert served(200, "1234", 1234) == Served()


def test_ok_with_another_size_is_foreign() -> None:
    assert served(200, "512", 1234) == Foreign(200)


def test_ok_without_a_length_is_foreign() -> None:
    assert served(200, None, 1234) == Foreign(200)


def test_not_found_is_foreign() -> None:
    assert served(404, "1234", 1234) == Foreign(404)


def test_dns_name_is_read_from_self() -> None:
    status = json.dumps({"BackendState": "Running", "Self": {"DNSName": str(DNS)}})

    assert dns_name(status) == DNS


@pytest.mark.parametrize("self_node", [{"DNSName": ""}, {}, None])
def test_no_dns_name_fails(self_node: object) -> None:
    assert isinstance(dns_name(json.dumps({"Self": self_node})), Failed)


def test_repo_name_is_the_folder_holding_the_common_dir() -> None:
    # Git gives a linked worktree, wherever it sits, its repository's .git.
    assert repo_name(Path("/home/agent/repos/app/.git")) == "app"


def test_a_branch_with_a_slash_becomes_one_segment() -> None:
    name = apk_file_name(RepoName("app"), Branch("feature/x"), Sha("abc1234"))

    assert name == "app-feature-x-abc1234.apk"


def test_a_long_branch_is_cut_and_the_sha_kept() -> None:
    name = apk_file_name(RepoName("app"), Branch("b" * 300), Sha("abc1234"))

    assert len(name) == NAME_MAX_BYTES
    assert name.startswith("app-bbb")
    assert name.endswith("-abc1234.apk")


def test_urls_use_the_first_label_and_the_fqdn_without_its_root_dot() -> None:
    assert urls(DNS, ApkFileName("app-main-abc1234.apk")) == Urls(
        "http://box:3099/app-main-abc1234.apk",
        "http://box.example.ts.net:3099/app-main-abc1234.apk",
    )


# Git's short hash, longest when abbreviating a SHA-256 object name.
shas = st.text(min_size=1, max_size=64)
SAFE_ALPHABET = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-"


@given(repo=st.text(), branch=st.text(), sha=shas)
def test_file_name_is_one_safe_segment_within_name_max(
    repo: str, branch: str, sha: str
) -> None:
    name = apk_file_name(RepoName(repo), Branch(branch), Sha(sha))

    assert SAFE_NAME.fullmatch(name)
    assert len(name.encode()) <= NAME_MAX_BYTES


@given(
    repo=st.text(),
    branch=st.text(),
    sha=st.text(SAFE_ALPHABET, min_size=1, max_size=64),
)
def test_file_name_keeps_a_safe_sha(repo: str, branch: str, sha: str) -> None:
    name = apk_file_name(RepoName(repo), Branch(branch), Sha(sha))

    assert name.endswith(f"-{sha}.apk")


@given(
    repo=st.text(SAFE_ALPHABET, max_size=60),
    branch=st.text(SAFE_ALPHABET, max_size=60),
    sha=st.text(SAFE_ALPHABET, min_size=1, max_size=64),
)
def test_safe_short_parts_are_kept_as_given(repo: str, branch: str, sha: str) -> None:
    assert (
        apk_file_name(RepoName(repo), Branch(branch), Sha(sha))
        == f"{repo}-{branch}-{sha}.apk"
    )
