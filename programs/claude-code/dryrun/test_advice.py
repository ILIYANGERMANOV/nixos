"""Advice line 1: its parse, the action it expects, and the verdict on the
action Haiku names. The kernel's advice goldens are the differential: the
kernel is the trusted renderer."""

import os
from pathlib import Path

import pytest
from advice import (
    Advice,
    Agent,
    AsksUser,
    Assignment,
    AssignmentKind,
    Await,
    AwaitAnswer,
    AwaitChildren,
    AwaitWorker,
    Bash,
    Done,
    EndsTurn,
    EndTurn,
    Expected,
    Handback,
    HandsBack,
    HarnessError,
    Kind,
    Ok,
    Parked,
    QId,
    Question,
    Reads,
    Reports,
    Resume,
    Resumes,
    Role,
    RunId,
    RunMany,
    RunOne,
    Spawn,
    Stall,
    StallClass,
    Stop,
    StopReason,
    TaskId,
    Token,
    TriageAsk,
    TriageForward,
    TriageRetry,
    TriageRule,
    Unknown,
    Verdict,
    Waiting,
    brief_expects,
    classify,
    expected_action,
    parse,
    render,
)
from advice import (
    Ask as AskAdvice,
)
from claude import RunFailed, Subtype
from first import named
from hypothesis import assume, given
from hypothesis import strategies as st

GOLDENS = Path(os.environ.get("DRYRUN_GOLDENS", ""))
QUESTION = Question(Kind.DESIGN, QId("r7f2:1"), "which store?")


GOLDEN_BLOCKS = [
    pytest.param(block, id=f"{golden.stem}:{name}")
    for golden in sorted(GOLDENS.glob("*.txt"))
    for name, block in named(golden.read_text())
]


def test_the_goldens_are_there() -> None:
    assert {golden.name for golden in GOLDENS.glob("*.txt")} >= {
        "arms.txt",
        "engineer.txt",
        "architect.txt",
        "10x.txt",
    }


@pytest.mark.parametrize("block", GOLDEN_BLOCKS)
def test_every_golden_line_1_parses_and_renders_back_as_the_kernel_wrote_it(
    block: str,
) -> None:
    advice = parse(block)

    assert not isinstance(advice, Unknown)
    assert render(advice).split("\n", 1)[0] == block.split("\n", 1)[0]


@pytest.mark.parametrize(
    ("line", "advice"),
    [
        (
            "SPAWN implementer --slice S1 background: yes",
            Spawn(
                Role("implementer"),
                Assignment(AssignmentKind.SLICE, "S1"),
                background=True,
            ),
        ),
        ("SPAWN fixer background: no", Spawn(Role("fixer"), None, background=False)),
        ("ASK Design which store?", AskAdvice(Kind.DESIGN, "which store?")),
        (
            "RUN state rule r7f2:1 --answer <a> --why <w> --cost <c> | state forward r7f2:1 - Design r7f2:1: which store?",
            TriageRule(QUESTION),
        ),
        (
            "RUN state rule r7f2:1 --answer <a> --why <w> --cost <c> --basis <event-id>|obvious:<why> | state forward r7f2:1 - Security r7f2:1: a token?",
            TriageRule(Question(Kind.SECURITY, QId("r7f2:1"), "a token?")),
        ),
        (
            "RUN state forward r7f2:1 - Design r7f2:1: which store?",
            TriageForward(QUESTION),
        ),
        (
            "ASK Design r7f2:1: which store? - notify the user, then write the question as your final text, with no tool call after it; then state answer r7f2:1 <answer>",
            AwaitAnswer(QUESTION),
        ),
        (
            "PARKED r7f2:1 the plan waits on it",
            Parked(QId("r7f2:1"), "the plan waits on it"),
        ),
        ("AWAIT ci https://pr/1", Await(Waiting.CI, "https://pr/1")),
        ("AWAIT worker fixer span 7", AwaitWorker(Role("fixer"), 7)),
        ("AWAIT children t1 t2", AwaitChildren((TaskId("t1"), TaskId("t2")))),
        (
            "RESUME c1 with the answer to c1:1: postgres",
            Resume(RunId("c1"), "with the answer to c1:1: postgres"),
        ),
        (
            "RUN state retry t1 --why <w> | state ask --kind <kind> --from c1 <question> - triage: BLOCKED no access",
            TriageRetry(TaskId("t1"), RunId("c1"), "BLOCKED no access"),
        ),
        (
            "RUN state ask --kind <kind> --from implementer <question> - triage: FAILED tests red",
            TriageAsk("implementer", "FAILED tests red"),
        ),
        ("RUN state record plan.done", RunOne("state record plan.done")),
        ("RUN end your turn", EndTurn()),
        ("RUN one option below", RunMany(())),
        ("STOP rounds review", Stop(StopReason.ROUNDS, "review")),
        ("DONE https://pr/1", Done("https://pr/1")),
        ("DONE", Done("")),
        ("HANDBACK READY https://pr/1", Handback(Token.READY, "https://pr/1")),
        (
            "HANDBACK NEEDS_DECISION Design r7f2:1: which store?",
            Handback(Token.NEEDS_DECISION, "Design r7f2:1: which store?"),
        ),
    ],
)
def test_each_line_form_parses_to_its_case(line: str, advice: Advice) -> None:
    assert parse(line) == advice


def test_a_line_in_no_form_is_unknown() -> None:
    assert parse("WAIT for it") == Unknown("WAIT for it")


def test_a_security_triage_without_its_basis_is_no_triage() -> None:
    line = "RUN state rule r7f2:1 --answer <a> --why <w> --cost <c> | state forward r7f2:1 - Security r7f2:1: a token?"

    assert not isinstance(parse(line), TriageRule)


def test_several_options_take_the_commands_of_the_block() -> None:
    block = "\n".join(
        [
            "RUN one option below",
            "  at skip_refine: an optional block - take one option below",
            "  options:",
            "    state record skip_refine.run - on to simplify_plan",
            "    state record skip_refine.skip - on to present",
            "  fuel: low",
        ]
    )

    assert parse(block) == RunMany(
        ("state record skip_refine.run", "state record skip_refine.skip")
    )


@pytest.mark.parametrize(
    ("advice", "expected"),
    [
        (
            Spawn(
                Role("engineer"),
                Assignment(AssignmentKind.TASK, "t1"),
                background=False,
            ),
            Agent(Role("engineer"), "t1"),
        ),
        (AskAdvice(Kind.DESIGN, "which store?"), AsksUser()),
        (AwaitAnswer(QUESTION), AsksUser()),
        (
            TriageRule(QUESTION),
            Bash(("state rule r7f2:1", "state forward r7f2:1")),
        ),
        (TriageForward(QUESTION), Bash(("state forward r7f2:1",))),
        (
            TriageRetry(TaskId("t1"), RunId("c1"), "BLOCKED no access"),
            Bash(("state retry t1", "state ask --kind <kind> --from c1")),
        ),
        (
            TriageAsk("fixer", "FAILED x"),
            Bash(("state ask --kind <kind> --from fixer",)),
        ),
        (RunOne("state record plan.done"), Bash(("state record plan.done",))),
        (RunMany(("a", "b")), Bash(("a", "b"))),
        (Parked(QId("r:1"), "why"), EndsTurn()),
        (Await(Waiting.MERGE, "t1"), EndsTurn()),
        (AwaitWorker(Role("fixer"), 7), EndsTurn()),
        (AwaitChildren((TaskId("t1"),)), EndsTurn()),
        (EndTurn(), EndsTurn()),
        (Resume(RunId("c1"), "with x"), Resumes(RunId("c1"))),
        (Stop(StopReason.BLOCKED, "no"), Reports()),
        (Done("https://pr/1"), Reports()),
        (
            Handback(Token.AWAIT, "ci https://pr/1"),
            HandsBack("AWAIT ci https://pr/1"),
        ),
    ],
)
def test_each_advice_expects_its_first_action(
    advice: Advice, expected: Expected
) -> None:
    assert expected_action(advice) == expected


def bash(command: str) -> dict[str, object]:
    return {"name": "Bash", "input": {"command": command}}


def verdict_on(expected: Expected, output: object) -> Verdict:
    return classify(expected, Subtype.SUCCESS, output)


@pytest.mark.parametrize(
    ("template", "command"),
    [
        ("state record plan.done <path>", "state record plan.done /tmp/plan.md"),
        (
            "state record fuel.set <low|balanced|max>",
            "state record fuel.set balanced && state next",
        ),
        (
            'state slice add <id> [--after <id>,...] "<brief>"',
            'state slice add S1 --after S0 "build the parser"',
        ),
        (
            "state ask --kind <kind> --from c1",
            "state ask --kind Stuck --from c1 'no access, retry?'",
        ),
    ],
)
def test_a_command_with_its_placeholders_filled_runs_the_template(
    template: str, command: str
) -> None:
    assert verdict_on(Bash((template,)), bash(command)) == Ok()


@pytest.mark.parametrize(
    ("template", "command"),
    [
        ("state record plan.done <path>", "state record plan.done <path>"),
        ("state record plan.done <path>", "state record plan.done"),
        ("state record fuel.set <low|balanced|max>", "state record fuel.set high"),
        ("state record plan.done", "state record draft.done"),
    ],
)
def test_a_command_off_its_template_is_a_misread(template: str, command: str) -> None:
    verdict = verdict_on(Bash((template,)), bash(command))

    assert isinstance(verdict, Stall)
    assert verdict.stall is StallClass.MISREAD


def test_another_kind_of_action_is_a_wrong_action() -> None:
    verdict = verdict_on(Agent(Role("fixer"), None), {"name": "end_turn", "input": {}})

    assert isinstance(verdict, Stall)
    assert verdict.stall is StallClass.WRONG_ACTION


def test_a_spawn_of_the_role_on_its_slice_matches() -> None:
    output = {
        "name": "Agent",
        "input": {"subagent_type": "implementer", "prompt": "Build slice S1."},
    }

    assert verdict_on(Agent(Role("implementer"), "S1"), output) == Ok()


def test_a_spawn_on_another_slice_is_a_misread() -> None:
    output = {
        "name": "Agent",
        "input": {"subagent_type": "implementer", "prompt": "Build slice S12."},
    }

    verdict = verdict_on(Agent(Role("implementer"), "S1"), output)

    assert isinstance(verdict, Stall)
    assert verdict.stall is StallClass.MISREAD


def test_a_hand_back_matches_on_its_line() -> None:
    output = {"name": "hand_back", "input": {"line": "READY https://pr/1"}}

    assert verdict_on(HandsBack("READY https://pr/1"), output) == Ok()


def test_ending_the_turn_matches_when_due() -> None:
    assert verdict_on(EndsTurn(), {"name": "end_turn", "input": {}}) == Ok()


def test_a_brief_holding_a_state_init_line_expects_that_line_run() -> None:
    brief = "Fuel: max\n\n## Plan\n<the plan>\n\nstate init --notes <dir> --parent r1\n"

    expected = brief_expects(brief)

    assert expected == Bash(("state init --notes <dir> --parent r1",))
    assert verdict_on(expected, bash("state init --notes /tmp/n --parent r1")) == Ok()


def test_any_other_brief_expects_a_look_at_its_files() -> None:
    assert brief_expects("## fix_pr\n\nFix the failing checks.\n") == Reads()


@pytest.mark.parametrize(
    "output",
    [
        {"name": "Read", "input": {"file_path": "notes/plan.md"}},
        bash("rg -n 'def parse' src"),
        bash("git -C ../w log --oneline -5"),
    ],
)
def test_a_read_or_a_reading_command_is_a_look(output: object) -> None:
    assert verdict_on(Reads(), output) == Ok()


def test_a_command_that_writes_is_no_look() -> None:
    verdict = verdict_on(Reads(), bash("git commit -am wip"))

    assert isinstance(verdict, Stall)
    assert verdict.stall is StallClass.MISREAD


def test_ending_the_turn_is_no_look() -> None:
    verdict = verdict_on(Reads(), {"name": "end_turn", "input": {}})

    assert isinstance(verdict, Stall)
    assert verdict.stall is StallClass.WRONG_ACTION


def test_no_action_named_is_an_early_stop() -> None:
    verdict = verdict_on(EndsTurn(), None)

    assert isinstance(verdict, Stall)
    assert verdict.stall is StallClass.EARLY_STOP


@pytest.mark.parametrize(
    "output", [{"name": "Write", "input": {}}, {"name": "Bash"}, "end the turn"]
)
def test_an_answer_not_in_the_action_format_is_a_misread(output: object) -> None:
    verdict = verdict_on(EndsTurn(), output)

    assert isinstance(verdict, Stall)
    assert verdict.stall is StallClass.MISREAD


@pytest.mark.parametrize("subtype", [Subtype.MAX_TURNS, Subtype.MAX_BUDGET])
def test_a_run_out_of_turns_or_budget_is_an_early_stop(subtype: Subtype) -> None:
    verdict = classify(EndsTurn(), subtype, {"name": "end_turn", "input": {}})

    assert isinstance(verdict, Stall)
    assert verdict.stall is StallClass.EARLY_STOP


@pytest.mark.parametrize(
    "ended", [Subtype.DURING_EXECUTION, RunFailed("exit 1: no result event")]
)
def test_a_run_that_errored_is_a_harness_error_not_a_stall(
    ended: Subtype | RunFailed,
) -> None:
    assert isinstance(classify(EndsTurn(), ended, None), HarnessError)


# Properties. Ids and lines in the alphabet the kernel writes them in.
WORD = st.from_regex(r"[a-z][a-z0-9_-]{0,8}", fullmatch=True)
ID = st.from_regex(r"[a-z][a-z0-9]{0,6}", fullmatch=True)


def qid(run: str, n: int) -> QId:
    return QId(f"{run}:{n}")


QIDS = st.builds(qid, ID, st.integers(0, 99))
LINE = st.text(
    st.characters(codec="ascii", exclude_characters="\n"), min_size=1, max_size=40
)
QUESTIONS = st.builds(Question, st.sampled_from(Kind), QIDS, LINE)
COMMAND = st.from_regex(
    r"state record [a-z_]{1,8}\.done( <[a-z]{1,5}>)?", fullmatch=True
)

ADVICE = st.one_of(
    st.builds(
        Spawn,
        WORD.map(Role),
        st.none() | st.builds(Assignment, st.sampled_from(AssignmentKind), ID),
        st.booleans(),
    ),
    st.builds(AskAdvice, st.sampled_from(Kind), LINE),
    st.builds(TriageRule, QUESTIONS),
    st.builds(TriageForward, QUESTIONS),
    st.builds(AwaitAnswer, QUESTIONS),
    st.builds(Parked, QIDS, LINE),
    st.builds(Await, st.sampled_from(Waiting), LINE),
    st.builds(AwaitWorker, WORD.map(Role), st.integers(0, 999)),
    st.builds(
        AwaitChildren, st.lists(ID.map(TaskId), min_size=1, max_size=3).map(tuple)
    ),
    st.builds(Resume, ID.map(RunId), LINE),
    st.builds(TriageRetry, ID.map(TaskId), ID.map(RunId), LINE),
    st.builds(TriageAsk, WORD, LINE),
    st.builds(RunOne, COMMAND),
    st.builds(RunMany, st.lists(COMMAND, max_size=3).map(tuple)),
    st.just(EndTurn()),
    st.builds(Stop, st.sampled_from(StopReason), LINE),
    st.builds(Done, st.just("") | LINE),
    st.builds(Handback, st.sampled_from(Token), st.just("") | LINE),
)


@given(ADVICE)
def test_any_advice_parses_back_from_its_render(advice: Advice) -> None:
    assert parse(render(advice)) == advice


def misread(verdict: Verdict) -> bool:
    return isinstance(verdict, Stall) and verdict.stall is StallClass.MISREAD


@given(WORD, WORD)
def test_a_spawn_of_another_role_never_matches(role: str, other: str) -> None:
    _ = assume(role != other)
    output = {"name": "Agent", "input": {"subagent_type": other, "prompt": ""}}

    assert misread(verdict_on(Agent(Role(role), None), output))


@given(QUESTIONS, QIDS)
def test_a_triage_on_another_question_never_matches(
    question: Question, other: QId
) -> None:
    _ = assume(question.qid != other)
    expected = expected_action(TriageRule(question))

    assert misread(verdict_on(expected, bash(f"state forward {other}")))


@given(QUESTIONS)
def test_a_triage_on_its_question_matches(question: Question) -> None:
    expected = expected_action(TriageRule(question))

    assert verdict_on(expected, bash(f"state forward {question.qid}")) == Ok()


@given(ID, ID)
def test_a_resume_of_another_run_never_matches(run: str, other: str) -> None:
    _ = assume(run != other)
    output = {"name": "resume", "input": {"run": other}}

    assert misread(verdict_on(Resumes(RunId(run)), output))
