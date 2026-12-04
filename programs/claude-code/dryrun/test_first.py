"""Mode `first`: the cases it builds from the kernel's goldens and briefs, a
case's verdict over its trials, and a replay of the whole mode through a fake
Claude that answers as a recorded run does. No live Claude run."""

import json
import os
import sys
from pathlib import Path
from typing import TypedDict, cast

import pytest
from advice import (
    EndsTurn,
    HarnessError,
    Ok,
    Stall,
    StallClass,
)
from dryrun import Exit, main
from first import (
    PER_KIND,
    TRIALS,
    Skill,
    Subagent,
    blocks,
    case_verdict,
    lead_cases,
    preloaded,
)

GOLDENS = Path(os.environ.get("DRYRUN_GOLDENS", ""))
ANSWER = Path(__file__).parent / "fixtures" / "run-answer.jsonl"
SPAWN = "== s1\nSPAWN implementer --slice S1 background: no\n"
END = "== e1\nRUN end your turn\n"
DONE = "== d1\nDONE https://pr/1\n"
STALL = Stall(StallClass.WRONG_ACTION, "end_turn where Bash was due")


def real_goldens() -> dict[str, str]:
    return {golden.stem: golden.read_text() for golden in GOLDENS.glob("*.txt")}


def test_a_flow_golden_gives_at_most_its_cap_per_advice_kind() -> None:
    cases = lead_cases({"engineer": SPAWN * 5 + END, "arms": ""})

    assert [case.id for case in cases] == [
        "engineer:s1",
        *(f"engineer:s1#{n}" for n in range(2, PER_KIND + 1)),
        "engineer:e1",
    ]


def test_goldens_of_one_lead_share_its_cap_per_advice_kind() -> None:
    cases = lead_cases({"engineer": SPAWN * PER_KIND, "slices": SPAWN, "arms": ""})

    assert [case.id.split(":")[0] for case in cases] == ["engineer"] * PER_KIND


def test_each_lead_has_its_own_cap_per_advice_kind() -> None:
    cases = lead_cases({"engineer": SPAWN * PER_KIND, "architect": SPAWN, "arms": ""})

    assert "architect:s1" in [case.id for case in cases]


def test_arms_fill_only_the_kinds_still_under_the_cap() -> None:
    cases = lead_cases({"engineer": END * PER_KIND + SPAWN, "arms": END + SPAWN + DONE})

    assert [case.id for case in cases if case.id.startswith("arms:")] == [
        "arms:s1",
        "arms:d1",
    ]


def test_a_case_expects_the_action_its_advice_asks() -> None:
    (case,) = lead_cases({"engineer": END, "arms": ""})

    assert case.expected == EndsTurn()
    assert case.source == Skill("engineer")
    assert "RUN end your turn" in case.prompt


def test_a_hand_back_is_advised_to_a_child_run() -> None:
    (case,) = lead_cases(
        {"engineer": "== a\nHANDBACK AWAIT ci https://pr/1\n", "arms": ""}
    )

    assert "a child run" in case.prompt


def test_the_review_golden_is_read_by_the_review_lead_as_a_child_run() -> None:
    (case,) = lead_cases({"review": END, "arms": ""})

    assert case.source == Subagent("review-lead")
    assert "a child run" in case.prompt


def test_every_advice_kind_of_the_kernel_goldens_has_a_case() -> None:
    goldens = real_goldens()
    kinds = {block.kind for text in goldens.values() for block in blocks(text)}

    cases = lead_cases(goldens)

    by_id = {
        f"{stem}:{block.name}": block.kind
        for stem, text in goldens.items()
        for block in blocks(text)
    }
    assert {by_id[case.id] for case in cases} == kinds


def test_every_trial_passing_passes_the_case() -> None:
    assert case_verdict([Ok()] * TRIALS) == Ok()


def test_one_failed_trial_stalls_the_case_and_says_how_many_passed() -> None:
    verdict = case_verdict([Ok(), STALL, Ok()])

    assert verdict == Stall(StallClass.WRONG_ACTION, f"2/3 passed: {STALL.detail}")


def test_a_harness_error_outranks_a_stall() -> None:
    error = HarnessError("no result event")

    assert case_verdict([STALL, error, Ok()]) == error


def test_an_agent_preloads_the_skills_its_frontmatter_lists() -> None:
    agent = "---\nname: engineer\nskills:\n  - engineer\n  - grilling\n---\n\n# Body\n"

    assert preloaded(agent) == ["engineer", "grilling"]


def test_an_agent_without_skills_preloads_none() -> None:
    assert preloaded("---\nname: fixer\ntools: Read\n---\n\n# Body\n") == []


def fake_claude(directory: Path, log: Path, output: Path | None) -> Path:
    """A Claude binary that logs its argv, the head of its system prompt and
    its prompt, then prints `output`."""
    script = directory / "fake-claude"
    printed = f"sys.stdout.write(Path({str(output)!r}).read_text())" if output else ""
    _ = script.write_text(f"""#!{sys.executable}
import json, os, shutil, sys
from pathlib import Path
argv = sys.argv[1:]
system = Path(argv[argv.index("--append-system-prompt-file") + 1]).read_text()
call = {{"argv": argv, "system": system[:300], "prompt": sys.stdin.read(),
         "gh": os.path.realpath(shutil.which("gh") or "")}}
with open({str(log)!r}, "a") as log:
    log.write(json.dumps(call) + "\\n")
{printed}
""")
    script.chmod(0o755)
    return script


def fake_gh(directory: Path) -> Path:
    gh = directory / "gh"
    _ = gh.write_text("#!/bin/sh\nexit 1\n")
    gh.chmod(0o755)
    return gh


class Call(TypedDict):
    argv: list[str]
    system: str
    prompt: str
    gh: str


def calls(log: Path) -> list[Call]:
    return [cast("Call", json.loads(line)) for line in log.read_text().splitlines()]


def dry_run(
    tmp_path: Path, output: Path | None, *flags: str
) -> tuple[Exit, Path, Path]:
    """Mode `first` through the fake, with the caller's places under tmp."""
    home = tmp_path / "home"
    (home / ".claude").mkdir(parents=True)
    _ = (home / ".claude" / "settings.json").write_text("{}\n")
    log = tmp_path / "calls.jsonl"
    claude = fake_claude(tmp_path, log, output)
    baseline = tmp_path / "baseline.json"
    environ = {
        "HOME": str(home),
        "PATH": os.environ["PATH"],
        "DRYRUN_STATE_BIN": os.environ["DRYRUN_STATE_BIN"],
        "DRYRUN_FILES": os.environ["DRYRUN_FILES"],
        "DRYRUN_GOLDENS": str(GOLDENS),
        "DRYRUN_GH": str(fake_gh(tmp_path)),
    }
    exit_code = main([str(baseline), "first", "--claude", str(claude), *flags], environ)
    return exit_code, baseline, log


def test_a_replayed_answer_gets_its_verdict_per_case_and_its_facts_kept(
    tmp_path: Path, capsys: pytest.CaptureFixture[str]
) -> None:
    exit_code, baseline, log = dry_run(tmp_path, ANSWER, "--update")

    out = capsys.readouterr().out
    assert exit_code is Exit.OK
    assert "STALL first  engineer  engineer:fuel  wrong-action" in out
    assert "engineer:gather/researchers " not in out
    assert "sandbox check: protected set unchanged" in out
    summary = next(line for line in out.splitlines() if line.startswith("first: "))
    assert f"x {TRIALS} trials" in summary
    facts = cast(
        "dict[str, list[dict[str, object]]]", json.loads(baseline.read_text())
    )["first"]
    assert facts[0] == {
        "case": "10x:fuel",
        "answer": {"name": "end_turn", "input": {}},
        "subtype": "success",
        "total_cost_usd": 0.00091,
        "num_turns": 2,
        "duration_ms": 2214,
    }
    made = calls(log)
    assert len(made) == len(facts)
    assert all(
        call["argv"][call["argv"].index("--tools") + 1] == ""
        and "--json-schema" in call["argv"]
        and "--no-session-persistence" in call["argv"]
        for call in made
    )


def test_a_worker_sees_its_brief_and_its_agent_text(tmp_path: Path) -> None:
    _, _, log = dry_run(tmp_path, ANSWER)

    implementer = next(
        call for call in calls(log) if "## implement_slice" in call["prompt"]
    )
    assert "name: implementer" in implementer["system"]


def test_a_run_finds_the_fake_gh_not_the_systems(tmp_path: Path) -> None:
    _, _, log = dry_run(tmp_path, ANSWER)

    assert {call["gh"] for call in calls(log)} == {str((tmp_path / "gh").resolve())}


def test_runs_with_no_result_are_a_harness_error_and_update_writes_nothing(
    tmp_path: Path, capsys: pytest.CaptureFixture[str]
) -> None:
    exit_code, baseline, _ = dry_run(tmp_path, None, "--update")

    assert exit_code is Exit.HARNESS
    assert "ERROR first  engineer  engineer:fuel  exit 0: no result event" in (
        capsys.readouterr().out
    )
    assert not baseline.exists()
