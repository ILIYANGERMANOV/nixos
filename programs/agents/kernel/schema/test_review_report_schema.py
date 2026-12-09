"""The review report's JSON Schema: it is a valid draft 2020-12 schema, the
kernel's golden report validates against it, and a finished run's report
must carry its review."""

import json
from pathlib import Path
from typing import cast

from jsonschema import Draft202012Validator

type Json = None | bool | int | float | str | list[Json] | dict[str, Json]

SCHEMA = Path(__file__).with_name("review-report.v1.schema.json")
GOLDEN = (
    Path(__file__).parent.parent / "test" / "golden" / "report" / "review-report.json"
)


def valid(report: dict[str, Json]) -> bool:
    """Whether the report meets the schema, which must itself be a valid one."""
    schema = cast("dict[str, Json]", json.loads(SCHEMA.read_text()))
    Draft202012Validator.check_schema(schema)
    # jsonschema's deprecated overload leaves the method partly untyped.
    return Draft202012Validator(schema).is_valid(report)  # pyright: ignore[reportUnknownMemberType]


def golden() -> dict[str, Json]:
    return cast("dict[str, Json]", json.loads(GOLDEN.read_text()))


def test_the_golden_report_validates() -> None:
    assert valid(golden())


def test_an_unfinished_report_needs_no_review() -> None:
    report: dict[str, Json] = {
        "version": 1,
        "run": {"id": "00010203", "status": "active"},
        "pr": "https://github.com/o/r/pull/1",
        "headSha": None,
        "round": 2,
    }

    assert valid(report)


def test_a_finished_report_an_older_kernel_wrote_without_uncovered_validates() -> None:
    report = golden()
    del report["uncovered"]

    assert valid(report)


def test_uncovered_files_by_rule_id_validate() -> None:
    report = golden()
    report["uncovered"] = {"blockers": ["src/Api.hs", "src/Db.hs"]}

    assert valid(report)


def test_an_uncovered_file_listed_twice_is_invalid() -> None:
    report = golden()
    report["uncovered"] = {"blockers": ["src/Api.hs", "src/Api.hs"]}

    assert not valid(report)


def test_a_finished_report_without_its_findings_is_invalid() -> None:
    report = golden()
    del report["findings"]

    assert not valid(report)
