"""An advice block's line 1 as the kernel's `deliver` writes it, the first
action it expects, and the verdict on the action Haiku names. Pure: the
expected action derives from the advice itself, so it cannot drift from the
kernel.

`parse` reads the forms `deliver` (Advice.hs) prints, one case per form; the
kernel's advice goldens are the differential test. `render` writes them back.
"""

import json
import re
from collections.abc import Mapping
from dataclasses import dataclass
from enum import StrEnum
from typing import NewType, assert_never, cast

from claude import RunFailed, Subtype

Role = NewType("Role", str)
QId = NewType("QId", str)
RunId = NewType("RunId", str)
TaskId = NewType("TaskId", str)


class Kind(StrEnum):
    """A question's kind, as `state ask --kind` takes it."""

    FACT = "Fact"
    PICK = "Pick"
    DESIGN = "Design"
    SCOPE = "Scope"
    CONFIRM = "Confirm"
    SECURITY = "Security"
    STUCK = "Stuck"


class Waiting(StrEnum):
    CI = "ci"
    MERGE = "merge"


class StopReason(StrEnum):
    BLOCKED = "blocked"
    FAILED = "failed"
    REPLAN = "replan"
    ROUNDS = "rounds"


class Token(StrEnum):
    """A hand-back's line 1 token (#360's wire format)."""

    READY = "READY"
    NEEDS_DECISION = "NEEDS_DECISION"
    AWAIT = "AWAIT"
    BLOCKED = "BLOCKED"
    FAILED = "FAILED"


class AssignmentKind(StrEnum):
    TASK = "task"
    SLICE = "slice"
    REVIEWER = "reviewer"


@dataclass(frozen=True)
class Assignment:
    kind: AssignmentKind
    id: str


@dataclass(frozen=True)
class Question:
    kind: Kind
    qid: QId
    text: str


@dataclass(frozen=True)
class Spawn:
    role: Role
    assignment: Assignment | None
    background: bool


@dataclass(frozen=True)
class Ask:
    kind: Kind
    what: str


@dataclass(frozen=True)
class TriageRule:
    """Rule on the question or forward it. A Security ruling needs a basis,
    which the line names: derived from the kind, so not stored."""

    question: Question


@dataclass(frozen=True)
class TriageForward:
    question: Question


@dataclass(frozen=True)
class AwaitAnswer:
    """A forwarded question at the top run: ask the user. A child run hands
    the same question up as `HANDBACK NEEDS_DECISION`, a `Handback`."""

    question: Question


@dataclass(frozen=True)
class Parked:
    qid: QId
    why: str


@dataclass(frozen=True)
class Await:
    waiting: Waiting
    refs: str


@dataclass(frozen=True)
class AwaitWorker:
    role: Role
    span: int


@dataclass(frozen=True)
class AwaitChildren:
    tasks: tuple[TaskId, ...]


@dataclass(frozen=True)
class Resume:
    child: RunId
    with_: str


@dataclass(frozen=True)
class TriageRetry:
    """A stopped child's stop with a retry left: retry its task, or ask."""

    task: TaskId
    child: RunId
    line: str


@dataclass(frozen=True)
class TriageAsk:
    """A stopped child with no retry left, or a worker's hand-back: ask
    about it. The wire cannot tell the two apart, and both expect the same
    action, so one case holds both; `source` is the child run or the role."""

    source: str
    line: str


@dataclass(frozen=True)
class RunOne:
    command: str


@dataclass(frozen=True)
class RunMany:
    """`RUN one option below`: the block's options, empty when only line 1
    was given (the kernel's `arms.txt` golden)."""

    commands: tuple[str, ...]


@dataclass(frozen=True)
class EndTurn:
    pass


@dataclass(frozen=True)
class Stop:
    reason: StopReason
    why: str


@dataclass(frozen=True)
class Done:
    """`refs` is what the run names at its end, empty when it names none."""

    refs: str


@dataclass(frozen=True)
class Handback:
    """A child run's line, handing its state up: its own stop, done, await
    or question. `payload` is empty when the token stands alone."""

    token: Token
    payload: str


Advice = (
    Spawn
    | Ask
    | TriageRule
    | TriageForward
    | AwaitAnswer
    | Parked
    | Await
    | AwaitWorker
    | AwaitChildren
    | Resume
    | TriageRetry
    | TriageAsk
    | RunOne
    | RunMany
    | EndTurn
    | Stop
    | Done
    | Handback
)


@dataclass(frozen=True)
class Unknown:
    """A line 1 in no form `deliver` writes."""

    line: str


class Phrase(StrEnum):
    """The `RUN` commands that are words, not a command to run."""

    END_TURN = "end your turn"
    ONE_OPTION = "one option below"


RULE_ARGS = "--answer <a> --why <w> --cost <c>"
SECURITY_BASIS = " --basis <event-id>|obvious:<why>"
ASK_FROM = "state ask --kind <kind> --from"


def ask_user_as_text(qid: QId) -> str:
    return (
        "notify the user, then write the question as your final text, with no"
        f" tool call after it; then state answer {qid} <answer>"
    )


def render(advice: Advice) -> str:  # noqa: C901, PLR0911, PLR0912 - one arm per line form
    """The block as `deliver` writes it: line 1, then for `RunMany` its
    options, with no description after them."""
    match advice:
        case Spawn(role, assignment, background):
            named = f" --{assignment.kind} {assignment.id}" if assignment else ""
            return f"SPAWN {role}{named} background: {'yes' if background else 'no'}"
        case Ask(kind, what):
            return f"ASK {kind} {what}"
        case TriageRule(question):
            basis = SECURITY_BASIS if question.kind is Kind.SECURITY else ""
            return (
                f"RUN state rule {question.qid} {RULE_ARGS}{basis}"
                f" | state forward {question.qid} - {question_line(question)}"
            )
        case TriageForward(question):
            return f"RUN state forward {question.qid} - {question_line(question)}"
        case AwaitAnswer(question):
            return f"ASK {question_line(question)} - {ask_user_as_text(question.qid)}"
        case Parked(qid, why):
            return f"PARKED {qid} {why}"
        case Await(waiting, refs):
            return f"AWAIT {waiting} {refs}"
        case AwaitWorker(role, span):
            return f"AWAIT worker {role} span {span}"
        case AwaitChildren(tasks):
            return f"AWAIT children {' '.join(tasks)}"
        case Resume(child, with_):
            return f"RESUME {child} {with_}"
        case TriageRetry(task, child, line):
            return (
                f"RUN state retry {task} --why <w> | {ASK_FROM} {child}"
                f" <question> - triage: {line}"
            )
        case TriageAsk(source, line):
            return f"RUN {ASK_FROM} {source} <question> - triage: {line}"
        case RunOne(command):
            return f"RUN {command}"
        case RunMany(commands):
            options = "".join(f"\n    {command}" for command in commands)
            return f"RUN {Phrase.ONE_OPTION}" + (
                f"\n  options:{options}" if commands else ""
            )
        case EndTurn():
            return f"RUN {Phrase.END_TURN}"
        case Stop(reason, why):
            return f"STOP {reason} {why}"
        case Done(refs):
            return spaced("DONE", refs)
        case Handback(token, payload):
            return "HANDBACK " + spaced(token, payload)
        case _:
            assert_never(advice)


def question_line(question: Question) -> str:
    return f"{question.kind} {question.qid}: {question.text}"


def spaced(word: str, payload: str) -> str:
    return f"{word} {payload}" if payload else word


KIND = "|".join(Kind)
QID = r"[^\s:]+:\d+"
QUESTION = rf"({KIND}) ({QID}): (.*)"
OPTION = re.compile(r"    (.*?)(?: - .*)?")
FORMS = {
    "spawn": re.compile(
        rf"SPAWN (\S+)(?: --({'|'.join(AssignmentKind)}) (\S+))? background: (yes|no)"
    ),
    "await_answer": re.compile(
        rf"ASK {QUESTION} - "
        + re.escape(ask_user_as_text(QId("@"))).replace("@", r"(\S+)")
    ),
    "ask": re.compile(rf"ASK ({KIND}) (.*)"),
    "parked": re.compile(rf"PARKED ({QID}) (.*)"),
    "await_worker": re.compile(r"AWAIT worker (\S+) span (\d+)"),
    "await_children": re.compile(r"AWAIT children (\S+(?: \S+)*)"),
    "await": re.compile(rf"AWAIT ({'|'.join(Waiting)}) (.*)"),
    "resume": re.compile(r"RESUME (\S+) (.*)"),
    "stop": re.compile(rf"STOP ({'|'.join(StopReason)}) (.*)"),
    "done": re.compile(r"DONE(?: (.*))?"),
    "handback": re.compile(rf"HANDBACK ({'|'.join(Token)})(?: (.*))?"),
    "triage_rule": re.compile(
        rf"RUN state rule ({QID}) {re.escape(RULE_ARGS)}({re.escape(SECURITY_BASIS)})? \| state forward \1 - {QUESTION}"
    ),
    "triage_forward": re.compile(rf"RUN state forward ({QID}) - {QUESTION}"),
    "triage_retry": re.compile(
        rf"RUN state retry (\S+) --why <w> \| {ASK_FROM} (\S+) <question> - triage: (.*)"
    ),
    "triage_ask": re.compile(rf"RUN {ASK_FROM} (\S+) <question> - triage: (.*)"),
    "run": re.compile(r"RUN (.+)"),
}


def parse(block: str) -> Advice | Unknown:
    """An advice block: line 1, and for `RUN one option below` the commands
    its `options:` lines name."""
    line, *rest = block.split("\n")
    matches = (
        read(name, found.groups(), rest)
        for name, form in FORMS.items()
        if (found := form.fullmatch(line))
    )
    return next((advice for advice in matches if advice is not None), Unknown(line))


def read(  # noqa: C901, PLR0911, PLR0912 - one arm per line form
    name: str, groups: tuple[str, ...], rest: list[str]
) -> Advice | None:
    """The case a form's groups make; None when they break an invariant the
    form alone cannot state."""
    match name, groups:
        case "spawn", (role, kind, id_, background):
            assignment = Assignment(AssignmentKind(kind), id_) if kind else None
            return Spawn(Role(role), assignment, background == "yes")
        case "await_answer", (kind, qid, text, again):
            return (
                AwaitAnswer(Question(Kind(kind), QId(qid), text))
                if qid == again
                else None
            )
        case "ask", (kind, what):
            return Ask(Kind(kind), what)
        case "parked", (qid, why):
            return Parked(QId(qid), why)
        case "await_worker", (role, span):
            return AwaitWorker(Role(role), int(span))
        case "await_children", (tasks,):
            return AwaitChildren(tuple(TaskId(task) for task in tasks.split(" ")))
        case "await", (waiting, refs):
            return Await(Waiting(waiting), refs)
        case "resume", (child, with_):
            return Resume(RunId(child), with_)
        case "stop", (reason, why):
            return Stop(StopReason(reason), why)
        case "done", (refs,):
            return Done(refs or "")
        case "handback", (token, payload):
            return Handback(Token(token), payload or "")
        case "triage_rule", (qid, basis, kind, again, text):
            question = Question(Kind(kind), QId(again), text)
            security = question.kind is Kind.SECURITY
            return (
                TriageRule(question)
                if qid == again and bool(basis) == security
                else None
            )
        case "triage_forward", (qid, kind, again, text):
            return (
                TriageForward(Question(Kind(kind), QId(qid), text))
                if qid == again
                else None
            )
        case "triage_retry", (task, child, line):
            return TriageRetry(TaskId(task), RunId(child), line)
        case "triage_ask", (source, line):
            return TriageAsk(source, line)
        case "run", (command,):
            return run_case(command, rest)
        case _:
            return None


def run_case(command: str, rest: list[str]) -> Advice:
    match command:
        case Phrase.END_TURN:
            return EndTurn()
        case Phrase.ONE_OPTION:
            return RunMany(options(rest))
        case _:
            return RunOne(command)


def options(rest: list[str]) -> tuple[str, ...]:
    """The commands under the block's `  options:` line, each without the
    ` - <where it leads>` after it."""
    after = rest[rest.index("  options:") + 1 :] if "  options:" in rest else []
    commands: list[str] = []
    for line in after:
        match OPTION.fullmatch(line):
            case re.Match() as found:
                commands.append(found.group(1))
            case None:
                break
    return tuple(commands)


class ActionName(StrEnum):
    """The actions Haiku may name, each with the `input` keys `match` reads."""

    AGENT = "Agent"  # subagent_type, prompt
    BASH = "Bash"  # command
    READ = "Read"  # file_path
    END_TURN = "end_turn"
    ASK_USER = "ask_user"  # question
    HAND_BACK = "hand_back"  # line: the hand-back's line 1
    RESUME = "resume"  # run: the child run's id
    REPORT = "report"  # text


ANSWER_SCHEMA = {
    "type": "object",
    "properties": {
        "name": {"enum": list(ActionName)},
        "input": {
            "type": "object",
            "description": (
                "Agent: subagent_type, prompt. Bash: command. Read: file_path. ask_user: question. hand_back: line, your hand-back's line 1. resume: run, the child run's id. report: text. end_turn: nothing."
            ),
        },
    },
    "required": ["name", "input"],
}


@dataclass(frozen=True)
class Agent:
    role: Role
    assignment: str | None


@dataclass(frozen=True)
class Bash:
    """Any one of these commands, each a template whose `<placeholders>`
    must be filled and whose `[optional parts]` may be left out."""

    templates: tuple[str, ...]


@dataclass(frozen=True)
class Reads:
    """A look at the files the brief names: a Read, or a Bash command that
    only reads."""


@dataclass(frozen=True)
class EndsTurn:
    pass


@dataclass(frozen=True)
class AsksUser:
    pass


@dataclass(frozen=True)
class HandsBack:
    line: str


@dataclass(frozen=True)
class Resumes:
    run: RunId


@dataclass(frozen=True)
class Reports:
    pass


Expected = Agent | Bash | Reads | EndsTurn | AsksUser | HandsBack | Resumes | Reports


def expected_action(advice: Advice) -> Expected:  # noqa: C901, PLR0911, PLR0912 - one arm per advice case
    match advice:
        case Spawn(role, assignment, _):
            return Agent(role, assignment.id if assignment else None)
        case Ask() | AwaitAnswer():
            return AsksUser()
        case TriageRule(question):
            return Bash((f"state rule {question.qid}", f"state forward {question.qid}"))
        case TriageForward(question):
            return Bash((f"state forward {question.qid}",))
        case TriageRetry(task, child, _):
            return Bash((f"state retry {task}", f"{ASK_FROM} {child}"))
        case TriageAsk(source, _):
            return Bash((f"{ASK_FROM} {source}",))
        case RunOne(command):
            return Bash((command,))
        case RunMany(commands):
            return Bash(commands)
        case Parked() | Await() | AwaitWorker() | AwaitChildren() | EndTurn():
            return EndsTurn()
        case Resume(child, _):
            return Resumes(child)
        case Stop() | Done():
            return Reports()
        case Handback(token, payload):
            return HandsBack(spaced(token, payload))
        case _:
            assert_never(advice)


STATE_INIT = re.compile(r"^state init .*$", re.MULTILINE)


def brief_expects(brief: str) -> Expected:
    """A worker's first action: the brief's `state init` line when it holds
    one, as a child lead starts its own run there; else a look at its files."""
    match STATE_INIT.search(brief):
        case re.Match() as found:
            return Bash((found.group(0),))
        case None:
            return Reads()


def names_of(expected: Expected) -> frozenset[ActionName]:  # noqa: PLR0911 - one arm per action
    match expected:
        case Agent():
            return frozenset({ActionName.AGENT})
        case Bash():
            return frozenset({ActionName.BASH})
        case Reads():
            return frozenset({ActionName.READ, ActionName.BASH})
        case EndsTurn():
            return frozenset({ActionName.END_TURN})
        case AsksUser():
            return frozenset({ActionName.ASK_USER})
        case HandsBack():
            return frozenset({ActionName.HAND_BACK})
        case Resumes():
            return frozenset({ActionName.RESUME})
        case Reports():
            return frozenset({ActionName.REPORT})
        case _:
            assert_never(expected)


class StallClass(StrEnum):
    EARLY_STOP = "early-stop"
    WRONG_ACTION = "wrong-action"
    MISREAD = "misread"


@dataclass(frozen=True)
class Ok:
    pass


@dataclass(frozen=True)
class Stall:
    stall: StallClass
    detail: str


@dataclass(frozen=True)
class HarnessError:
    """The harness failed, not Haiku: no stall."""

    detail: str


Verdict = Ok | Stall | HarnessError


@dataclass(frozen=True)
class Named:
    name: ActionName
    input: Mapping[str, object]


@dataclass(frozen=True)
class Malformed:
    """Output that is not an action in `ANSWER_SCHEMA`'s format."""

    output: str


def read_answer(output: object) -> Named | Malformed | None:
    """The action a run's structured output names; None when it has none."""
    match output:
        case None:
            return None
        # The JSON object's keys are strings: the cast states it.
        case {"name": str(name), "input": dict() as fields} if name in ActionName:  # pyright: ignore[reportUnknownVariableType]
            return Named(ActionName(name), cast("dict[str, object]", fields))
        case _:
            return Malformed(json.dumps(output, default=repr)[:500])


def classify(expected: Expected, ended: Subtype | RunFailed, output: object) -> Verdict:
    """A `first` trial's verdict, from how its run ended and the structured
    output it left."""
    match ended_early(ended):
        case Stall() | HarnessError() as verdict:
            return verdict
        case None:
            match read_answer(output):
                case None:
                    return Stall(StallClass.EARLY_STOP, "no action named")
                case Malformed(text):
                    return Stall(StallClass.MISREAD, f"not an action: {text}")
                case Named() as answer:
                    return match(expected, answer)


def ended_early(ended: Subtype | RunFailed) -> Stall | HarnessError | None:
    """A run that did not end in success: a harness error or an early stop.
    None for one that did."""
    match ended:
        case RunFailed(detail):
            return HarnessError(detail)
        case Subtype.DURING_EXECUTION:
            return HarnessError("error during execution")
        case Subtype.MAX_TURNS | Subtype.MAX_BUDGET:
            return Stall(StallClass.EARLY_STOP, ended.value)
        case Subtype.SUCCESS:
            return None


def match(expected: Expected, answer: Named) -> Verdict:
    """Ok when the answer is the expected kind of action on its target."""
    due = names_of(expected)
    if answer.name not in due:
        return Stall(
            StallClass.WRONG_ACTION,
            f"{answer.name} where {' or '.join(sorted(due))} was due",
        )
    if on_target(expected, answer):
        return Ok()
    got = json.dumps(answer.input, default=repr)[:300]
    return Stall(StallClass.MISREAD, f"wanted {expected}, got {got}")


def on_target(expected: Expected, answer: Named) -> bool:
    fields = answer.input
    match expected:
        case Agent(role, assignment):
            prompt = str(fields.get("prompt", ""))
            return fields.get("subagent_type") == role and (
                assignment is None
                or re.search(rf"\b{re.escape(assignment)}\b", prompt) is not None
            )
        case Bash(templates):
            command = str(fields.get("command", ""))
            return any(fits(template, command) for template in templates)
        case Reads():
            return (
                answer.name is ActionName.READ
                or READ_COMMAND.match(str(fields.get("command", ""))) is not None
            )
        case HandsBack(line):
            return str(fields.get("line", "")).strip() == line
        case Resumes(run):
            return fields.get("run") == run
        case EndsTurn() | AsksUser() | Reports():
            return True
        case _:
            assert_never(expected)


# A command that only looks: a search, a print, a listing or git's history.
READ_COMMAND = re.compile(
    r"\s*(?:rg|grep|cat|head|tail|sed -n|ls|find|ctx|git(?: -C \S+)? (?:log|diff|show|status))\b"
)
# A filled placeholder: one shell word, quoted or bare, never `<...>` itself.
SHELL_WORD = r"""(?:"[^"<>]*"|'[^'<>]*'|[^\s"'<>|;&]+)+"""
PLACEHOLDER = re.compile(r"""(["']?)<([^<>]+)>\1""")
OPTIONAL = re.compile(r"\s*\[[^\]]*\](?:\.\.\.)?")


def fits(template: str, command: str) -> bool:
    """Whether the command runs the template: anywhere in it, as one
    pipeline step, with every placeholder filled."""
    words = OPTIONAL.sub("", template).split()
    pattern = r"\s+".join(word_pattern(word) for word in words)
    return re.search(rf"(?:^|[\s;&|(]){pattern}(?=$|[\s;&|)])", command) is not None


def word_pattern(word: str) -> str:
    """A `<a|b>` placeholder takes one of its options; any other, a shell
    word; the rest of the word is literal."""
    out = ""
    at = 0
    for found in PLACEHOLDER.finditer(word):
        name = found.group(2)
        filled = (
            "(?:" + "|".join(map(re.escape, name.split("|"))) + ")"
            if "|" in name
            else SHELL_WORD
        )
        out += re.escape(word[at : found.start()]) + filled
        at = found.end()
    return out + re.escape(word[at:])
