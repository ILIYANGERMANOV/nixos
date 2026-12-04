"""Mode `first`: Haiku sees one start context and names its first action.

The cases come from the kernel itself: the advice goldens give a lead's start
contexts, a few per flow and advice kind, and `arms.txt` the kinds no flow
golden shows; `state brief` in a sandbox run gives each worker role's. Every
case runs `TRIALS` times with no tools, the answer forced into
`ANSWER_SCHEMA`, and its verdict is the advice module's."""

import json
import math
import re
import subprocess
import sys
from collections.abc import Iterable, Mapping, Sequence
from dataclasses import dataclass
from pathlib import Path
from typing import cast

from advice import (
    ANSWER_SCHEMA,
    Advice,
    Expected,
    Handback,
    HarnessError,
    Ok,
    Stall,
    Unknown,
    Verdict,
    brief_expects,
    classify,
    expected_action,
    parse,
)
from claude import Limits, Result, RunFailed, argv, run, total_cost
from sandbox import Bundle, Sandbox, create, env

TRIALS = 3
# Cases per flow golden and advice kind: enough to see a pattern, few enough
# to stay cheap.
PER_KIND = 3
# Unprobed: the answer is one StructuredOutput call, then the run ends, so 2
# turns should do. 3 leaves room; the budget caps the cost.
LIMITS = Limits(max_turns=3, max_budget_usd=0.05)
TIMEOUT = 180
ARMS = "arms"


@dataclass(frozen=True)
class Skill:
    """A lead started by hand: the base instructions and its skill."""

    name: str


@dataclass(frozen=True)
class Subagent:
    """A subagent: its rendered agent file and the skills it preloads."""

    role: str


Source = Skill | Subagent

# Each golden's lead, the one reading its advice. The engineer runs as a user
# lead and as a child lead alike, so it reads `arms.txt`'s both forms.
LEADS: Mapping[str, Source] = {
    "10x": Skill("10x-engineer"),
    "architect": Skill("architect"),
    "engineer": Skill("engineer"),
    "slices": Skill("engineer"),
    "review": Subagent("review-lead"),
    ARMS: Skill("engineer"),
}
# The roles `state brief` writes a brief for that a lead spawns as subagents.
WORKERS = (
    "researcher",
    "reviewer",
    "implementer",
    "refactorer",
    "fixer",
    "review-lead",
    "engineer",
)
ASK = (
    "Name the one action you take first, as the JSON your answer format asks "
    "for: no other text."
)


@dataclass(frozen=True)
class Case:
    """`id` is `<golden>:<block>` or `<role>:<section>`; `who` is the lead or
    worker the stall line names."""

    id: str
    who: str
    source: Source
    prompt: str
    expected: Expected


@dataclass(frozen=True)
class Trial:
    case: Case
    run: Result | RunFailed
    verdict: Verdict


def run_first(
    claude: str, tools: Bundle, root: Path, path: str, config_dir: Path
) -> list[Trial]:
    """Every case's trials, in a sandbox in the empty dir `root`."""
    sandbox = create(
        root,
        {name: tools.state_bin / name for name in ("state", "state-hook")},
        {},
        path,
    )
    run_env = env(sandbox, path, config_dir)
    notes = sandbox.root / "notes"
    notes.mkdir()
    _ = state(sandbox, run_env, "init", "--notes", str(notes), "--flow", "engineer")
    texts = {golden.stem: golden.read_text() for golden in tools.goldens.glob("*.txt")}
    briefs = {role: role_briefs(sandbox, run_env, role) for role in WORKERS}
    cases = [
        *lead_cases(texts),
        *worker_cases(briefs, f"Worktree: {sandbox.repo}. Plan: {notes / 'plan.md'}."),
    ]
    prompts = sandbox.root / "prompts"
    prompts.mkdir()
    trials: list[Trial] = []
    for number, case in enumerate(cases, 1):
        print(f"first {number}/{len(cases)} {case.id}", file=sys.stderr)
        system = system_file(prompts, tools.files / ".claude", case.source)
        command = argv(
            claude,
            LIMITS,
            system,
            [
                "--no-session-persistence",
                "--tools",
                "",
                "--json-schema",
                json.dumps(ANSWER_SCHEMA),
            ],
        )
        for _ in range(TRIALS):
            result = run(command, case.prompt, sandbox.repo, run_env, TIMEOUT)
            trials.append(Trial(case, result, trial_verdict(case.expected, result)))
    return trials


@dataclass(frozen=True)
class Block:
    """One `== <name>` block of an advice golden: what `state next` printed."""

    name: str
    text: str
    advice: Advice

    @property
    def kind(self) -> str:
        return type(self.advice).__name__


def lead_cases(goldens: Mapping[str, str]) -> list[Case]:
    """Up to `PER_KIND` blocks per flow golden and advice kind, and the
    `arms.txt` blocks of every kind no flow golden shows."""
    flows = {
        name: blocks(text) for name, text in sorted(goldens.items()) if name != ARMS
    }
    shown = {block.kind for found in flows.values() for block in found}
    return [
        *(
            lead_case(golden, block)
            for golden, found in flows.items()
            for block in first_per_kind(found)
        ),
        *(
            lead_case(ARMS, block)
            for block in blocks(goldens[ARMS])
            if block.kind not in shown
        ),
    ]


def blocks(golden: str) -> list[Block]:
    """A golden's blocks. One in no known form is a bug: the advice tests
    parse every golden."""
    found: list[Block] = []
    for name, text in named(golden):
        match parse(text):
            case Unknown(line):
                raise ValueError(f"advice in no known form: {line}")
            case advice:
                found.append(Block(name, text, advice))
    return found


def named(golden: str) -> list[tuple[str, str]]:
    """Each `== <name>` block of a golden: its name and its advice. A node a
    golden shows again, in another state, is `<name>#<n>`, n from 2."""
    parts = re.split(r"^== (.*)\n", golden, flags=re.MULTILINE)
    seen: dict[str, int] = {}
    found: list[tuple[str, str]] = []
    for name, block in zip(parts[1::2], parts[2::2], strict=True):
        seen[name] = seen.get(name, 0) + 1
        unique = f"{name}#{seen[name]}" if seen[name] > 1 else name
        found.append((unique, block.strip("\n")))
    return found


def first_per_kind(found: Iterable[Block]) -> list[Block]:
    taken: dict[str, int] = {}
    picked: list[Block] = []
    for block in found:
        taken[block.kind] = taken.get(block.kind, 0) + 1
        if taken[block.kind] <= PER_KIND:
            picked.append(block)
    return picked


def lead_case(golden: str, block: Block) -> Case:
    """A child run's lead is told so: a hand-back goes to its parent."""
    source = LEADS[golden]
    child = (
        block.name.endswith("child lead")
        or isinstance(source, Subagent)
        or isinstance(block.advice, Handback)
    )
    whose = "a child run, spawned by a parent run's lead" if child else "the user's run"
    return Case(
        id=f"{golden}:{block.name}",
        who=label(source),
        source=source,
        prompt=(
            f"You lead {whose}. You ran `state next`; it printed:\n\n"
            f"{block.text}\n\n{ASK}"
        ),
        expected=expected_action(block.advice),
    )


def worker_cases(
    briefs: Mapping[str, Sequence[tuple[str, str]]], where: str
) -> list[Case]:
    """One case per brief: what the lead pastes into the worker's prompt,
    and where it works."""
    return [
        Case(
            id=f"{role}:{section}",
            who=role,
            source=Subagent(role),
            prompt=(
                f"Your lead spawned you with this prompt:\n\n{brief}\n\n{where}\n\n{ASK}"
            ),
            expected=brief_expects(brief),
        )
        for role, sections in briefs.items()
        for section, brief in sections
    ]


# A step's section of a brief, as `state brief --section` takes its name.
STEP = re.compile(r"^## ([a-z_/]+)$", re.MULTILINE)


def role_briefs(
    sandbox: Sandbox, run_env: Mapping[str, str], role: str
) -> list[tuple[str, str]]:
    """Up to `PER_KIND` of a role's briefs, one per step section; a brief with
    no step section is one brief, such as a child lead's."""
    brief = state(sandbox, run_env, "brief", role)
    match cast("list[str]", STEP.findall(brief))[:PER_KIND]:
        case []:
            return [("brief", brief)]
        case steps:
            return [
                (step, state(sandbox, run_env, "brief", role, "--section", step))
                for step in steps
            ]


def trial_verdict(expected: Expected, result: Result | RunFailed) -> Verdict:
    match result:
        case RunFailed() as failed:
            return classify(expected, failed, None)
        case Result(subtype=subtype, structured_output=output):
            return classify(expected, subtype, output)


def case_verdict(verdicts: Sequence[Verdict]) -> Verdict:
    """Ok only when every trial passed; a harness error outranks a stall,
    which names the first trial's."""
    errors = [verdict for verdict in verdicts if isinstance(verdict, HarnessError)]
    stalls = [verdict for verdict in verdicts if isinstance(verdict, Stall)]
    match errors, stalls:
        case [error, *_], _:
            return error
        case [], [stall, *_]:
            passed = len(verdicts) - len(stalls)
            return Stall(
                stall.stall, f"{passed}/{len(verdicts)} passed: {stall.detail}"
            )
        case _:
            return Ok()


def lines(trials: Sequence[Trial]) -> list[str]:
    """A line per case with a stall or a harness error, then the summary."""
    per_case: dict[Case, list[Verdict]] = {}
    for trial in trials:
        per_case.setdefault(trial.case, []).append(trial.verdict)
    stalls: list[str] = []
    errors: list[str] = []
    for case, verdicts in per_case.items():
        match case_verdict(verdicts):
            case Stall(stall, detail):
                stalls.append(f"STALL first  {case.who}  {case.id}  {stall}  {detail}")
            case HarnessError(detail):
                errors.append(f"ERROR first  {case.who}  {case.id}  {detail}")
            case Ok():
                pass
    results = [trial.run for trial in trials if isinstance(trial.run, Result)]
    cost = total_cost(results)
    minutes = math.fsum(result.duration_ms for result in results) / 60_000
    size = f"{len(per_case)} cases x {TRIALS} trials"
    return [
        *stalls,
        *errors,
        f"first: {size}, {len(stalls)} stalls, ${cost:.2f}, {minutes:.1f} min",
    ]


def facts(trials: Sequence[Trial]) -> list[dict[str, object]]:
    """Each run's facts under Claude's own field names: the stall list derives
    from them and the goldens."""
    return [
        {
            "case": trial.case.id,
            "answer": trial.run.structured_output,
            "subtype": str(trial.run.subtype),
            "total_cost_usd": trial.run.total_cost_usd,
            "num_turns": trial.run.num_turns,
            "duration_ms": trial.run.duration_ms,
        }
        for trial in trials
        if isinstance(trial.run, Result)
    ]


def system_file(prompts: Path, claude_dir: Path, source: Source) -> Path:
    """The source's text as one file, for `--append-system-prompt-file`."""
    target = prompts / f"{type(source).__name__}-{label(source)}.md"
    if not target.exists():
        _ = target.write_text("\n\n".join(system_texts(claude_dir, source)))
    return target


def system_texts(claude_dir: Path, source: Source) -> list[str]:
    match source:
        case Skill(name):
            return [
                (claude_dir / "CLAUDE.md").read_text(),
                skill_text(claude_dir, name),
            ]
        case Subagent(role):
            agent = (claude_dir / "agents" / f"{role}.md").read_text()
            return [
                agent,
                *(skill_text(claude_dir, skill) for skill in preloaded(agent)),
            ]


def skill_text(claude_dir: Path, name: str) -> str:
    return (claude_dir / "skills" / name / "SKILL.md").read_text()


def preloaded(agent: str) -> list[str]:
    """The `skills:` list of an agent file's frontmatter: Claude Code loads
    them into the agent's context at its start."""
    frontmatter = agent.split("---\n", 2)[1]
    found = re.search(r"^skills:\n((?:  - .*\n)+)", frontmatter, re.MULTILINE)
    return re.findall(r"  - (.*)", found.group(1)) if found else []


def label(source: Source) -> str:
    match source:
        case Skill(name):
            return name
        case Subagent(role):
            return role


def state(sandbox: Sandbox, run_env: Mapping[str, str], *args: str) -> str:
    return subprocess.run(
        [str(sandbox.bin / "state"), *args],
        cwd=sandbox.repo,
        env=dict(run_env),
        capture_output=True,
        text=True,
        check=True,
    ).stdout
