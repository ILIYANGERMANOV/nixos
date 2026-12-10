{- | Who answers a question (#351 section 4, "Ifc - who answers"). A question
is judged by the asking role's own row of 'authority', then by each parent's
row, and reaches the user when no role below may answer it. Each role is a
handler: it rules on the question or forwards it, and handlers compose
(laws Forward is identity and Chain).

The 'Cond' cells are judged by the LLM: no code can tell whether a Design
answer passes the rule test. The kernel checks structure only: 'triage'
refuses a ruling where the row forwards, a forward where the row answers, a
'Security' ruling with no 'Basis', and never re-tags a question away from
'Security' (law Ceiling).

Once the run's plan is confirmed ('PlanStage'), a question its row would send
up to the user stays with the run: it rules ('sendUp'). A parent run or the
caller above it is asked as before: it applies the same rule to its own plan.

'Principal' and 'Op', the run's environment, live here and not beside the
flows: a flow does not branch on who runs it (law Principal-blind), so the
flow modules never import this module.
-}
module State.Run.Ask (
    Kind (..),
    kindName,
    parseKind,
    Cond (..),
    Rule (..),
    authority,
    raise,
    QId (..),
    qidText,
    parseQId,
    OneLine,
    oneLineText,
    parseOneLine,
    flattened,
    Question (..),
    Reading (..),
    Decision (..),
    Proposal (..),
    Weight (..),
    Basis (..),
    Ruling,
    Verdict (..),
    Refusal (..),
    PlanStage (..),
    sendUp,
    triage,
    rule,
    pass,
    passOn,
    Handler,
    forwardAll,
    andThen,
    Principal (..),
    principalShape,
    principalPlan,
    Parent (..),
    Link (..),
    ChildTask (..),
    Op (..),
    Delivery (..),
    Above (..),
    ask,
    Route (..),
    route,
    Reply (..),
    replyText,
    replyWords,
    otherNote,
    replyNote,
    deliver,
    questionLine,
    handback,
    byWeight,
    rulingLine,
    rulingPrefix,
) where

import Data.List (sortOn)
import Data.Ord (Down (..))
import Data.Text (Text)
import Data.Text qualified as Text
import GHC.Records (HasField (..))
import Numeric.Natural (Natural)
import State.Category.Fuel (parseByName)
import State.Role (Rung (..))
import State.Run.Id (
    EventId,
    RunId,
    TaskId,
    breaksLine,
    eventIdText,
    numberedText,
    parseNumbered,
    runIdText,
 )
import State.Step.Artifact (PlanCall (..), Shape)

{- | What a question is about, which decides who may answer it. 'Security' is
above every other kind and the rest are not ordered, so no 'Ord': only
'raise' moves a kind, and only up to 'Security'.
-}
data Kind = Fact | Pick | Design | Scope | Confirm | Security | Stuck
    deriving stock (Eq, Show, Enum, Bounded)

-- | The wire name, as a hand-back's @NEEDS_DECISION <Kind>@ spells it.
kindName :: Kind -> Text
kindName = \case
    Fact -> "Fact"
    Pick -> "Pick"
    Design -> "Design"
    Scope -> "Scope"
    Confirm -> "Confirm"
    Security -> "Security"
    Stuck -> "Stuck"

parseKind :: Text -> Maybe Kind
parseKind = parseByName kindName

-- | What the LLM judges before a role may answer under 'AnswersIf'.
data Cond
    = -- | The answer is lower-impact, mostly obvious and reversible.
      RuleTest
    | -- | The task plan fits the confirmed breakdown.
      FitsBreakdown
    | -- | The user already answered it, or the answer is obvious.
      ObviousOrAnswered
    | -- | No retry was spent on it yet.
      OneRetry
    deriving stock (Eq, Show, Enum, Bounded)

data Rule
    = -- | The role answers; see 'pass' for when it may still forward.
      Answers
    | -- | The role answers when the LLM judges the condition holds, else forwards.
      AnswersIf Cond
    | Forwards
    | -- | The question never reaches this role.
      NeverAsked
    deriving stock (Eq, Show)

-- | #351's table of who answers, row for row as #360 writes it, keyed by rung.
authority :: Rung -> Kind -> Rule
authority = \case
    -- A worker never answers: it hands every question to its engineer.
    Worker -> const Forwards
    Lead -> \case
        Fact -> Answers
        Pick -> Answers
        Design -> Forwards
        Scope -> Forwards
        Confirm -> Forwards
        Security -> Forwards
        Stuck -> Forwards
    -- P17: a review never asks the user; each question is its lead's call.
    ReviewLead -> const Answers
    Orchestrator -> \case
        Fact -> Answers
        Pick -> Answers
        Design -> AnswersIf RuleTest
        Scope -> AnswersIf RuleTest
        Confirm -> AnswersIf FitsBreakdown
        Security -> AnswersIf ObviousOrAnswered
        Stuck -> AnswersIf OneRetry
    User -> \case
        Fact -> NeverAsked
        Pick -> Answers
        Design -> Answers
        Scope -> Answers
        Confirm -> Answers
        Security -> Answers
        Stuck -> Answers

-- | The kind a reader gives a question: 'Security' if either is, else the reading.
raise :: Kind -> Kind -> Kind
raise asked reading = case asked of
    Security -> Security
    Fact -> reading
    Pick -> reading
    Design -> reading
    Scope -> reading
    Confirm -> reading
    Stuck -> reading

{- | @<asking run>:<n>@. A question keeps it as it climbs, so a parent's and a
child's logs join on it.
-}
data QId = QId RunId Natural
    deriving stock (Eq, Ord, Show)

qidText :: QId -> Text
qidText (QId run n) = numberedText run n

parseQId :: Text -> Maybe QId
parseQId = fmap (uncurry QId) . parseNumbered

{- | Text with no line break, so a hand-back line that quotes it stays one
line (#360's wire format). Only 'parseOneLine' builds one.
-}
newtype OneLine = OneLine Text
    deriving stock (Eq, Show)

oneLineText :: OneLine -> Text
oneLineText (OneLine raw) = raw

parseOneLine :: Text -> Maybe OneLine
parseOneLine raw
    | Text.any breaksLine raw = Nothing
    | otherwise = Just (OneLine raw)

-- | Text the run wrote itself, made one line: each line break a space.
flattened :: Text -> OneLine
flattened = OneLine . Text.map (\c -> if breaksLine c then ' ' else c)

data Question = Question {qid :: QId, kind :: Kind, text :: OneLine}
    deriving stock (Eq, Show)

-- | What a role made of a question: the kind it reads it as, and its choice.
data Reading = Reading {kind :: Kind, choice :: Decision}
    deriving stock (Eq, Show)

data Decision = RuleOn Proposal | PassOn
    deriving stock (Eq, Show)

-- | A role's answer, before 'triage' checks the role may give it.
data Proposal = Proposal
    { answer :: OneLine
    , why :: OneLine
    , cost :: OneLine
    , basis :: Maybe Basis
    , weight :: Weight
    }
    deriving stock (Eq, Show)

{- | How much a ruling matters to the user: an 'Important' one is a call the
user would want to see, so it is listed first and bold in the PR body. It
never holds a merge.
-}
data Weight = Routine | Important
    deriving stock (Eq, Ord, Show, Enum, Bounded)

-- | Why a ruling on a 'Security' question may stand without the user.
data Basis
    = -- | The user's earlier answer.
      AnsweredBy EventId
    | -- | Why the answer is obvious.
      Obvious OneLine
    deriving stock (Eq, Show)

{- | A proposal 'triage' accepted, on the kind it ruled as. Only 'triage'
builds one, so a 'Security' ruling always names its basis; read it through
the fields @qid@, @kind@ and @proposal@.
-}
data Ruling = Accepted QId Kind Proposal
    deriving stock (Eq, Show)

instance HasField "qid" Ruling QId where
    getField (Accepted qid _ _) = qid

instance HasField "kind" Ruling Kind where
    getField (Accepted _ kind _) = kind

instance HasField "proposal" Ruling Proposal where
    getField (Accepted _ _ proposal) = proposal

-- | A forwarded question carries the kind it was raised to.
data Verdict = Ruled Ruling | Forward Question
    deriving stock (Eq, Show)

-- | A choice the role's row does not allow.
data Refusal
    = -- | The row forwards this kind.
      MayNotRule QId Rung Kind
    | {- | The row answers this kind and may not forward it: a 'Fact' below the
      user, or any kind at the user, who has no one to forward to.
      -}
      MustAnswer QId Rung Kind
    | -- | The row says this kind never reaches the role.
      NeverAskedOf Rung Kind
    | -- | A ruling on a 'Security' question names no basis.
      NoBasis QId
    | -- | A forward to the user once the run's plan is confirmed: the run rules on it.
      ConfirmedRules QId Kind
    deriving stock (Eq, Show)

-- | Whether the run's current plan round is confirmed.
data PlanStage = Planning | Confirmed
    deriving stock (Eq, Show, Enum, Bounded)

{- | Where a question the run's row sends up goes: to whoever is above, but
once the run's plan is confirmed, one bound for the user stays with the run.
-}
sendUp :: PlanStage -> Above -> Delivery
sendUp stage above = case stage of
    Planning -> Up above
    Confirmed -> case above of
        TheUser -> AnswerSelf
        ParentRun _ -> Up above
        TheCaller -> Up above

{- | A role's handling of a question, on the kind it is raised to, where a
question its row sends up goes ('sendUp').
-}
triage :: Delivery -> Rung -> Reading -> Question -> Either Refusal Verdict
triage up role reading question = case reading.choice of
    RuleOn proposal -> Ruled <$> rule up role reading.kind question proposal
    PassOn -> Forward <$> pass up role reading.kind question

{- | A role's ruling on a question, read as this kind: one its row forwards
too, where the forward would stay with the run ('sendUp').
-}
rule ::
    Delivery -> Rung -> Kind -> Question -> Proposal -> Either Refusal Ruling
rule up role reading question proposal = case authority role raised.kind of
    NeverAsked -> Left (NeverAskedOf role raised.kind)
    Forwards -> case up of
        AnswerSelf -> accept raised proposal
        Up _ -> Left (MayNotRule question.qid role raised.kind)
    Answers -> accept raised proposal
    AnswersIf _ -> accept raised proposal
  where
    raised = raiseTo reading question

-- | A role passing a question, read as this kind, on to whoever is above: never to the user once confirmed.
pass :: Delivery -> Rung -> Kind -> Question -> Either Refusal Question
pass up role reading question =
    passOn role reading question >>= \raised -> case up of
        AnswerSelf -> Left (ConfirmedRules raised.qid raised.kind)
        Up _ -> Right raised

{- | What the role's row alone allows of a pass, wherever it goes: a run's
log replays a forward its stage refuses now ('pass').
-}
passOn :: Rung -> Kind -> Question -> Either Refusal Question
passOn role reading question = case authority role raised.kind of
    NeverAsked -> Left (NeverAskedOf role raised.kind)
    Forwards -> Right raised
    Answers -> forwardAnswered role raised
    AnswersIf _ -> Right raised
  where
    raised = raiseTo reading question

{- | A forward from a row that answers. The user is the top of the chain, so
it forwards nothing, nor does a review's lead (P17). Below them only a 'Fact'
is refused: the user's 'Fact' cell is 'NeverAsked', so one forwarded could
climb to no one (law Total). Every other kind reaches a user cell that answers
it, so a question needing the user's attention may climb (#351's user "may"
cell for 'Pick').
-}
forwardAnswered :: Rung -> Question -> Either Refusal Question
forwardAnswered role question = case role of
    User -> mustAnswer
    ReviewLead -> mustAnswer
    Worker -> belowUser
    Lead -> belowUser
    Orchestrator -> belowUser
  where
    mustAnswer = Left (MustAnswer question.qid role question.kind)
    belowUser = case question.kind of
        Fact -> mustAnswer
        Pick -> Right question
        Design -> Right question
        Scope -> Right question
        Confirm -> Right question
        Security -> Right question
        Stuck -> Right question

raiseTo :: Kind -> Question -> Question
raiseTo reading question = Question question.qid (raise question.kind reading) question.text

accept :: Question -> Proposal -> Either Refusal Ruling
accept question proposal
    | Security <- question.kind
    , Nothing <- proposal.basis =
        Left (NoBasis question.qid)
    | otherwise = Right (Accepted question.qid question.kind proposal)

{- | One rung's handling of a question: a Kleisli arrow, so rungs compose
with 'andThen' and 'forwardAll' is the identity.
-}
type Handler = Question -> Either Refusal Verdict

-- | The handler that passes every question on as it came.
forwardAll :: Handler
forwardAll = Right . Forward

-- | The first rung, then the next one on what it forwards.
andThen :: Handler -> Handler -> Handler
andThen first next question =
    first question >>= \case
        Ruled ruling -> Right (Ruled ruling)
        Forward forwarded -> next forwarded

{- | Who started the run, and the shape of its work: the user, who names a
round's PR at init; a parent run, which gave it a task of this shape and
plan call, read from the parent's breakdown when the run started; or the
agent that spawned this subagent with no run link, which names a round's PR
at init as the user does.
-}
data Principal = ByUser Shape | ByRole Parent Shape PlanCall | ByCaller Shape
    deriving stock (Eq, Show)

-- | What the run does to its PR, whoever started it.
principalShape :: Principal -> Shape
principalShape = \case
    ByUser shape -> shape
    ByRole _ shape _ -> shape
    ByCaller shape -> shape

-- | Who settles the run's plan: the user confirms its own run's.
principalPlan :: Principal -> PlanCall
principalPlan = \case
    ByUser _ -> ChildConfirms
    ByRole _ _ plan -> plan
    ByCaller _ -> ChildConfirms

-- | The parent run, and how it gave this run its work.
data Parent = Parent {run :: RunId, link :: Link}
    deriving stock (Eq, Show)

{- | A child of a fan-out takes a task of its parent's breakdown, or the
request its parent handed on whole; a direct child, of a parent at no
fan-out, none. Either way its questions go up to the parent.
-}
data Link = InFan (ChildTask TaskId) | Direct
    deriving stock (Eq, Show)

{- | What a fan-out's child was spawned for: a task of the 10x's breakdown,
or work no breakdown names, such as an engineer's slice or reviewer. The task is its id as the child's own run names it, and
its 'State.Run.Id.TaskRef' as the parent's fan-out keeps it.
-}
data ChildTask task = Tasked task | Untasked
    deriving stock (Eq, Show, Functor, Foldable, Traversable)

{- | What the run's interface can do: a subagent cannot ask the user or wait.
'Spawner': the harness gives the lead a tool that starts the spawns the
kernel lists, which a strict run's spawns go through
('State.Run.Strictness.spawning').
-}
data Op = AskUser | Await | Notify | Hooks | Background | Spawner
    deriving stock (Eq, Ord, Show, Enum, Bounded)

-- | Where a question goes next.
data Delivery
    = -- | The asking role's own row may answer it: rule, or forward it.
      AnswerSelf
    | -- | Up to whoever started the run.
      Up Above
    deriving stock (Eq, Show)

-- | Whoever started a run: where its questions go and its answers come from.
data Above
    = -- | Ask the user.
      TheUser
    | -- | Hand back with the question's @NEEDS_DECISION@ line to the parent run.
      ParentRun RunId
    | -- | Hand back with the question's @NEEDS_DECISION@ line to the agent that spawned this one, which holds no run of this one's.
      TheCaller
    deriving stock (Eq, Show)

{- | Where a role's own question goes: its own row first, then where one it
sends up goes ('sendUp').
'FitsBreakdown' never holds for a run's own question: the 10x's own Confirm is of the breakdown
itself, before any is confirmed. The LLM judges every other condition, and may
still forward.
-}
ask :: Delivery -> Rung -> Kind -> Delivery
ask up role kind = case authority role kind of
    Answers -> AnswerSelf
    AnswersIf RuleTest -> AnswerSelf
    AnswersIf FitsBreakdown -> up
    AnswersIf ObviousOrAnswered -> AnswerSelf
    AnswersIf OneRetry -> AnswerSelf
    Forwards -> up
    -- Only the user's Fact cell, and the user runs no flow that asks.
    NeverAsked -> AnswerSelf

-- | How a run's own question is sent: as its row says, or put to the user at once.
data Route = ByRow | ToUser
    deriving stock (Eq, Show)

{- | Where a run's own question goes on this route. Put to the user, it goes
up from a row that may pass it on, and is refused where the row answers it
itself: a 'Fact' below the user. Either way it goes up as 'sendUp' says.
-}
route :: Route -> Delivery -> Rung -> Question -> Either Refusal Delivery
route how up role question = case how of
    ByRow -> Right (ask up role question.kind)
    ToUser -> up <$ passOn role question.kind question

-- | Where a forwarded question goes: up to whoever started the run.
deliver :: Principal -> Above
deliver = \case
    ByUser _ -> TheUser
    ByRole parent _ _ -> ParentRun parent.run
    ByCaller _ -> TheCaller

{- | An answer from above: one of the options the question offered, or a
reply that is none of them, which may be a new request.
-}
data Reply = Chose Text | Other Text
    deriving stock (Eq, Show)

-- | The reply's text, marked with what it asks of the run that reads it, if anything ('otherNote').
replyText :: Kind -> Reply -> Text
replyText kind reply =
    replyWords reply
        <> foldMap (\note -> " (" <> note <> ")") (otherNote kind reply)

-- | The reply's words alone.
replyWords :: Reply -> Text
replyWords = \case
    Chose answer -> answer
    Other reply -> reply

{- | What a reply to a question of this kind asks of the run that reads it:
only an 'Other' to a question that offered options to choose from. A
free-text reply to a Design or Scope question is the decision itself.
-}
otherNote :: Kind -> Reply -> Maybe Text
otherNote kind = \case
    Chose _ -> Nothing
    Other _ -> case kind of
        Design -> Nothing
        Scope -> Nothing
        Fact -> Just replyNote
        Pick -> Just replyNote
        Confirm -> Just replyNote
        Security -> Just replyNote
        Stuck -> Just replyNote

-- | What an 'Other' reply asks of the run that reads it, where 'otherNote' says it asks anything.
replyNote :: Text
replyNote =
    "none of the options: it may be a new request - re-plan for it, or take it up as one"

-- | A question on one line, @<Kind> <qid>: <question>@, as a hand-back's @NEEDS_DECISION@ carries it (#360's wire format).
questionLine :: Question -> Text
questionLine question =
    kindName question.kind
        <> " "
        <> qidText question.qid
        <> ": "
        <> oneLineText question.text

{- | A flow role's hand-back: its first line (#360's wire format), its run,
the @Ruling IMPORTANT@ lines its tasks owe, then a line per ruling it made,
so the reader sees each one (law Audit).
-}
handback :: Text -> RunId -> [Text] -> [Ruling] -> Text
handback first run important rulings =
    Text.unlines
        ( first
            : ("Run: " <> runIdText run)
            : important <> map rulingLine (byWeight rulings)
        )

-- | The rulings, 'Important' ones first, each weight in the order given.
byWeight :: [Ruling] -> [Ruling]
byWeight = sortOn (Down . (.proposal.weight))

-- | As @state show@ lists one: what, why, and what it costs if wrong.
rulingLine :: Ruling -> Text
rulingLine ruling =
    rulingPrefix ruling.proposal.weight
        <> qidText ruling.qid
        <> " "
        <> kindName ruling.kind
        <> ": "
        <> Text.intercalate
            " - "
            (map oneLineText [proposal.answer, proposal.why, proposal.cost])
        <> foldMap ((" - basis: " <>) . basisText) proposal.basis
  where
    proposal = ruling.proposal

-- | How a ruling line of this weight opens: a hand-back's reader finds an 'Important' one by it.
rulingPrefix :: Weight -> Text
rulingPrefix = \case
    Routine -> "Ruling "
    Important -> "Ruling IMPORTANT "

basisText :: Basis -> Text
basisText = \case
    AnsweredBy event -> eventIdText event
    Obvious why -> "obvious: " <> oneLineText why
