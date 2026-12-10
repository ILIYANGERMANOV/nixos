"""The review report's JSON Schema: it is a valid draft 2020-12 schema, the
kernel's golden report validates against it, and a finished run's report
must carry its review, and an incomplete one the shortfalls that make it."""

import json
from pathlib import Path
from typing import cast

from jsonschema import Draft202012Validator

type Json = None | bool | int | float | str | list[Json] | dict[str, Json]

SCHEMA = Path(__file__).with_name("review-report.v2.schema.json")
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
        "version": 2,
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


def incomplete(shortfalls: list[Json]) -> dict[str, Json]:
    """The golden report, its verdict incomplete, with these shortfalls."""
    report = golden()
    report["verdict"] = "incomplete"
    report["shortfalls"] = shortfalls
    return report


def test_an_incomplete_report_with_its_shortfalls_validates() -> None:
    assert valid(
        incomplete(
            [
                {"kind": "no_plan"},
                {"kind": "slot_failed", "reviewer": "blockers"},
                {"kind": "slot_unsettled", "reviewer": "G1"},
                {"kind": "no_diff"},
                {"kind": "low_coverage"},
            ]
        )
    )


def test_an_incomplete_report_without_a_shortfall_is_invalid() -> None:
    report = incomplete([])
    assert not valid(report)
    del report["shortfalls"]
    assert not valid(report)


def test_a_judged_report_with_a_shortfall_is_invalid() -> None:
    report = golden()
    report["shortfalls"] = [{"kind": "no_plan"}]

    assert not valid(report)


def test_a_shortfall_of_an_unknown_kind_is_invalid() -> None:
    assert not valid(incomplete([{"kind": "no_reason"}]))


def test_a_slot_shortfall_without_its_reviewer_is_invalid() -> None:
    assert not valid(incomplete([{"kind": "slot_failed"}]))


def test_a_finished_report_without_its_coverage_is_invalid() -> None:
    report = golden()
    del report["coverage"]

    assert not valid(report)
