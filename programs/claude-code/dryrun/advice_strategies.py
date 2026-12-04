"""Hypothesis strategies for advice, shared by the tests: ids and lines in
the alphabet the kernel writes them in, and every advice form."""

from advice import (
    Advice,
    Ask,
    Assignment,
    AssignmentKind,
    Await,
    AwaitAnswer,
    AwaitChildren,
    AwaitWorker,
    Done,
    EndTurn,
    Handback,
    Kind,
    Parked,
    QId,
    Question,
    Resume,
    Role,
    RunId,
    RunMany,
    RunOne,
    Spawn,
    Stop,
    StopReason,
    TaskId,
    Token,
    TriageAsk,
    TriageForward,
    TriageRetry,
    TriageRule,
    Waiting,
)
from hypothesis import strategies as st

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

ADVICE: st.SearchStrategy[Advice] = st.one_of(
    st.builds(
        Spawn,
        WORD.map(Role),
        st.none() | st.builds(Assignment, st.sampled_from(AssignmentKind), ID),
        st.booleans(),
    ),
    st.builds(Ask, st.sampled_from(Kind), LINE),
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
