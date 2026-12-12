{- | A worker's hand-back on the wire (#360): a token on line 1, then the
trailer lines the kernel reads anywhere below it; other lines are prose.
'parseHandback' and 'renderHandback' are the two directions of the one
format, and 'typeHandback' turns a parsed hand-back into what the run records.
-}
module State.Protocol.Handback (
    Handback (..),
    Token (..),
    Need (..),
    Waiting (..),
    TokenWord (..),
    tokenWordText,
    tokenWords,
    Refusal (..),
    refusalText,
    areaNames,
    parseHandback,
    proseLines,
    lineOneWord,
    messageGaps,
    parseTouches,
    touchesText,
    renderHandback,
    tokenLine,
    stopLine,
    Typed (..),
    typeHandback,
    stepArea,
    handbackEnding,
    handbackWord,
    typeDirectHandback,
    childGone,
    childOver,
    handoverHandback,
    stepHere,
    awaitedStep,
) where

import Control.Applicative ((<|>))
import Data.Bifunctor qualified as Bifunctor
import Data.List (genericLength)
import Data.Map.Strict qualified as Map
import Data.Maybe (
    catMaybes,
    fromMaybe,
    isJust,
    listToMaybe,
    mapMaybe,
    maybeToList,
 )
import Data.Set (Set)
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as Text
import Numeric.Natural (Natural)
import State.Category.Flow (ScopePath)
import State.Category.Fuel (Area, parseByName)
import State.Category.Graph (
    GroupAt (..),
    Metered (..),
    Node (..),
    OpenGraph (..),
    Place (..),
    placeName,
 )
import State.Category.Step (
    Outcome,
    Sing,
    SomeStep (..),
    StateName (..),
    StepSet,
    stateNameText,
    stepName,
 )
import State.Role (leads)
import State.Run.Ask (
    Kind (Stuck),
    OneLine,
    QId (..),
    Question (..),
    Weight (..),
    flattened,
    oneLineText,
    parseKind,
    parseOneLine,
    parseQId,
    questionLine,
    rulingPrefix,
 )
import State.Run.Codec (
    areaText,
    handoverReasonText,
    parseStopLine,
    shaText,
    stopToken,
    stopWire,
    tokenWordText,
    waitingText,
 )
import State.Run.Event (
    AgentId,
    AgentRole (..),
    Asker (..),
    Asking (..),
    Event (Asked, Gapped, HandedBack, SliceMoved, TaskMoved),
    RunId,
    Said (..),
    Sha (..),
    Shape (..),
    Slice (..),
    SliceEnding (..),
    SliceId,
    SliceJob (..),
    SliceMove (..),
    SpanEnding (..),
    Stop,
    StopReason (Replan),
    Task (..),
    TaskState (..),
    TokenWord (..),
    Told (..),
    Waiting (..),
    parseRunId,
    roleText,
    runIdText,
    tookIn,
 )
import State.Run.Event qualified as Event
import State.Run.Fold (
    RunState (..),
    ScopedFan (..),
    askedAt,
    childFan,
    fanIn,
    forks,
    returnOf,
 )
import State.Run.Gap (GapArea (..), GapLine, gapLineText, lineGap, parseGapLine)
import State.Run.HandbackRefusal (Refusal (..))
import State.Run.Id (sliceIdText)
import State.Run.Work (Kind (..))
import State.Run.Work qualified as Work
import State.Run.Work.Slice qualified as Slice
import State.Run.Work.Task (TaskWork, childRef, lookupTask, saidPr)
import State.Step.Artifact (nonNone, parseNamesOrNone)
import State.Step.Build (Outcome (..))
import State.Step.Build qualified as Build
import State.Step.Catalog (AnyStep (..), KnownLayer, Layer (..), stepNamed)
import State.Step.Fan qualified as Fan
import State.Step.Gather qualified as Gather
import State.Step.Plan (Outcome (..))
import State.Step.Plan qualified as Plan
import State.Step.Review (Outcome (..))
import State.Step.Review qualified as Review
import State.Step.ReviewRun qualified as ReviewRun
import State.Step.Ship (Outcome (..))
import State.Step.Ship qualified as Ship
import State.Step.Ticket qualified as Ticket
import State.Table (Row (..), Runner (..), Steps, familyOf, row, stepsRunBy)

data Handback = Handback
    { token :: Maybe Token
    -- ^ 'Nothing' when line 1 is no token: a review-lead's report opens with its table.
    , run :: Maybe RunId
    -- ^ A flow role's own run.
    , reviewedHead :: Maybe Sha
    , simplified :: Maybe Sha
    , touches :: Maybe (Set Area)
    {- ^ 'Nothing' when no @Touches:@ line came: 'typeHandback' reads it as
    every area from an implementer and none from a fixer, the safe default.
    -}
    , brief :: Maybe Natural
    -- ^ The version of its brief an implementer hands back for, its @Brief: v<n>@ line.
    , remaining :: Maybe Text
    {- ^ What an implementer left undone, its @Remaining:@ line as its commit
    has it: a successor takes it on. A line that says none ('nonNone') is
    no line: nothing is left.
    -}
    , gaps :: [GapLine]
    -- ^ Every @Gap:@ line, in order: unlike the other trailers, each one counts.
    , important :: [Text]
    -- ^ Every @Ruling IMPORTANT@ line past its mark, in order: the run's rulings the user should see.
    }
    deriving stock (Eq, Show)

data Token
    = Ready OneLine
    | NeedsDecision Need
    | -- | What the sender cannot wait on itself, and its ref: the parent waits.
      Await Waiting OneLine
    | {- | A tasked child's handover, its run named on the @Run:@ line: its
      parent waits on nothing, it resumes the child with a fresh agent
      ('childGone'). Any other run refuses it as 'NotAwaitable'.
      -}
      AwaitHandover Event.HandoverReason
    | Blocked OneLine
    | Failed OneLine
    deriving stock (Eq, Show)

-- | A refusal as the worker reads it.
refusalText :: Refusal -> Text
refusalText = \case
    NoToken -> "line 1 is no token: one of " <> Text.intercalate ", " tokenWords
    NoArea name -> "Touches: names " <> name <> ", not one of " <> areaNames
    NoSimplified _ -> "no Simplified: <sha> line below line 1"
    NotAwaitable what _ ->
        tokenWordText AwaitWord
            <> " "
            <> what
            <> ": only "
            <> Text.intercalate " or " (map waitingText [minBound .. maxBound])
            <> " is awaited"
    Why why -> why

-- | Every area a @Touches:@ line may name, and none.
areaNames :: Text
areaNames = Text.intercalate ", " (map areaText [minBound .. maxBound]) <> " or none"

-- | Every word line 1 may open with, in 'Token''s order.
tokenWords :: [Text]
tokenWords = map tokenWordText [minBound .. maxBound]

data Need
    = -- | Asked already by a flow role's @state ask@, under its id.
      Asks Question
    | StuckOn OneLine
    | PlanWrong OneLine
    | -- | No kind given: the reader triages it.
      Untyped OneLine
    deriving stock (Eq, Show)

parseHandback :: Text -> Either Refusal Handback
parseHandback message = do
    run <-
        traverse
            ( \raw ->
                maybe (Left (Why ("Run: " <> raw <> " is no run id"))) Right (parseRunId raw)
            )
            (trailer RunLine)
    token <- parseToken run first
    reviewedHead <- traverse (sha "Reviewed head:") (trailer ReviewedHeadLine)
    simplified <- traverse (sha "Simplified:") (trailer SimplifiedLine)
    touches <- traverse parseTouches (trailer TouchesLine)
    brief <- traverse parseBrief (trailer BriefLine)
    let remaining = nonNone . Text.strip =<< trailer RemainingLine
        gaps = gapLines rest
        important = values (rulingPrefix Important)
    Right
        Handback
            { token
            , run
            , reviewedHead
            , simplified
            , touches
            , brief
            , remaining
            , gaps
            , important
            }
  where
    (first, rest) = lineOne message
    values prefix = [value | line <- rest, Just value <- [Text.stripPrefix prefix line]]
    -- The last such line wins, as a re-review's report repeats its head.
    trailer label = case values (trailerLabel label) of
        [] -> Nothing
        found -> Just (last found)
    sha label raw = case Text.strip raw of
        "" -> Left (Why (label <> " names no sha"))
        named -> Right (Sha named)

-- | A line below line 1 that 'parseHandback' reads once, the last one with its label.
data Trailer
    = RunLine
    | ReviewedHeadLine
    | SimplifiedLine
    | TouchesLine
    | BriefLine
    | RemainingLine
    deriving stock (Eq, Show, Enum, Bounded)

trailerLabel :: Trailer -> Text
trailerLabel = \case
    RunLine -> "Run: "
    ReviewedHeadLine -> "Reviewed head:"
    SimplifiedLine -> "Simplified:"
    TouchesLine -> "Touches:"
    BriefLine -> "Brief:"
    RemainingLine -> "Remaining:"

-- | Line 1, less the @HANDBACK @ an agent may paste as @state next@ delivered it, and the lines below.
lineOne :: Text -> (Text, [Text])
lineOne message = case Text.lines message of
    [] -> ("", [])
    top : below -> (fromMaybe top (Text.stripPrefix "HANDBACK " top), below)

{- | The lines 'parseHandback' does not read: the worker's prose, its block
among them. Line 1 is prose too when it opens with no token word.
-}
proseLines :: Text -> [Text]
proseLines message = filter (not . readsLine) $ case tokenWordOf first of
    Just _ -> rest
    Nothing -> first : rest
  where
    (first, rest) = lineOne message

-- | Whether 'parseHandback' reads this line, below line 1: a trailer, a @Gap:@ line or a ruling.
readsLine :: Text -> Bool
readsLine line =
    any
        (`Text.isPrefixOf` line)
        (rulingPrefix Important : map trailerLabel [minBound .. maxBound])
        || not (null (gapLines [line]))

gapLines :: [Text] -> [GapLine]
gapLines = mapMaybe parseGapLine

{- | The token word line 1 opens with, as 'parseHandback' reads it, also
when the rest of the hand-back does not parse.
-}
lineOneWord :: Text -> Maybe TokenWord
lineOneWord = tokenWordOf . fst . lineOne

-- | The gaps a hand-back's @Gap:@ lines log, as 'typeHandback' logs them, also when the rest of it does not parse.
messageGaps :: GapArea -> AgentRole -> Text -> [Event]
messageGaps here agent = gapEvents here agent . gapLines . snd . lineOne

-- | A @Brief:@ line's version: @v@ and a number from 1, as the brief names it.
parseBrief :: Text -> Either Refusal Natural
parseBrief raw = case Slice.parseVersion raw of
    Just version -> Right version
    Nothing ->
        Left
            ( Why
                ( "Brief: "
                    <> Text.strip raw
                    <> " is no brief version: v<n>, as its brief names it"
                )
            )

-- | Line 1's token, of the hand-back whose @Run:@ line names this run, if any.
parseToken :: Maybe RunId -> Text -> Either Refusal (Maybe Token)
parseToken run line = case tokenWordOf line of
    Just ReadyWord -> Just . Ready <$> line1 payload
    Just NeedsDecisionWord -> Just . NeedsDecision <$> Bifunctor.first Why (parseNeed payload)
    Just AwaitWord -> case (parseByName waitingText what, handover) of
        (Just waiting, _) -> Just . Await waiting <$> line1 refs
        (Nothing, Just reason) -> Right (Just (AwaitHandover reason))
        (Nothing, Nothing) -> Left (NotAwaitable what run)
    Just BlockedWord -> Just . Blocked <$> line1 payload
    Just FailedWord -> Just . Failed <$> line1 payload
    Nothing -> Right Nothing
  where
    payload = snd (tokenSplit line)
    (what, refs) = Text.drop 1 <$> Text.breakOn " " payload
    handover
        | what == handoverWord = parseByName handoverReasonText refs
        | otherwise = Nothing
    line1 = Bifunctor.first Why . oneLine

-- | The token word a line 1 opens with, if any.
tokenWordOf :: Text -> Maybe TokenWord
tokenWordOf line = parseByName tokenWordText (fromMaybe written (Text.stripSuffix ":" written))
  where
    -- "READY: done" reads as "READY done": agents often colon the token.
    written = fst (tokenSplit line)

-- | Line 1's first word, and the payload after the space past it.
tokenSplit :: Text -> (Text, Text)
tokenSplit = fmap (Text.drop 1) . Text.breakOn " "

parseNeed :: Text -> Either Text Need
parseNeed payload = case (labelled "stuck:", labelled "plan wrong:", asks) of
    (Just why, _, _) -> StuckOn <$> oneLine why
    (_, Just finding, _) -> PlanWrong <$> oneLine finding
    (_, _, Just question) -> Right (Asks question)
    (Nothing, Nothing, Nothing) -> Untyped <$> oneLine payload
  where
    labelled label =
        (\after -> Text.stripPrefix " " after `orElse` after)
            <$> Text.stripPrefix label payload
    -- questionLine's shape: @<Kind> <qid>: <question>@.
    asks = do
        let (kindWord, afterKind) = Text.breakOn " " payload
            (qidWord, afterQId) = Text.breakOn ": " (Text.drop 1 afterKind)
        kind <- parseKind kindWord
        qid <- parseQId qidWord
        text <- parseOneLine =<< Text.stripPrefix ": " afterQId
        Just (Question qid kind text)
    orElse stripped whole = fromMaybe whole stripped

parseTouches :: Text -> Either Refusal (Set Area)
parseTouches = parseNamesOrNone area
  where
    area name = maybe (Left (NoArea name)) Right (parseByName areaText name)

touchesText :: Set Area -> Text
touchesText areas = case Set.toList areas of
    [] -> "none"
    named -> Text.intercalate ", " (map areaText named)

oneLine :: Text -> Either Text OneLine
oneLine raw = maybe (Left (raw <> " holds a line break")) Right (parseOneLine raw)

renderHandback :: Handback -> Text
renderHandback handback =
    Text.unlines $
        maybe "" tokenLine handback.token
            : catMaybes
                [ ("Run: " <>) . runIdText <$> handback.run
                , ("Reviewed head: " <>) . shaText <$> handback.reviewedHead
                , ("Simplified: " <>) . shaText <$> handback.simplified
                , ("Touches: " <>) . touchesText <$> handback.touches
                , Slice.briefLine <$> handback.brief
                , ("Remaining: " <>) <$> handback.remaining
                ]
                <> map (("Gap: " <>) . gapLineText) handback.gaps
                <> map (rulingPrefix Important <>) handback.important

-- | Line 1 of a hand-back.
tokenLine :: Token -> Text
tokenLine = \case
    Ready ref -> spaced (tokenWordText ReadyWord) (oneLineText ref)
    NeedsDecision need -> case need of
        Asks question -> needing (questionLine question)
        StuckOn why -> needing ("stuck: " <> oneLineText why)
        PlanWrong finding -> needing (planWrong (oneLineText finding))
        Untyped question -> needing (oneLineText question)
    Await waiting ref ->
        spaced (tokenWordText AwaitWord <> " " <> waitingText waiting) (oneLineText ref)
    AwaitHandover reason ->
        Text.unwords [tokenWordText AwaitWord, handoverWord, handoverReasonText reason]
    Blocked why -> spaced (tokenWordText BlockedWord) (oneLineText why)
    Failed why -> spaced (tokenWordText FailedWord) (oneLineText why)
  where
    needing = spaced (tokenWordText NeedsDecisionWord)

-- | The hand-back line a run stopped under a parent sends it.
stopLine :: Stop -> Text
stopLine = uncurry spaced . stopWire

planWrong :: Text -> Text
planWrong finding = snd (stopToken Replan) <> finding

-- | What an @AWAIT@ of a handover names: no 'Waiting', as no parent waits on it.
handoverWord :: Text
handoverWord = "handover"

-- | The token, and its payload when it has one.
spaced :: Text -> Text -> Text
spaced word payload
    | Text.null payload = word
    | otherwise = word <> " " <> payload

{- | How a hand-back, this text in full, ends its agent's span: by its token,
and a report with none (a review-lead's table) as @READY@, the agent's
finished result.
-}
handbackEnding :: Maybe Token -> Text -> SpanEnding
handbackEnding token = WithHandback (Told (handbackWord token))

-- | A hand-back's token word: a report with none reads as @READY@ ('handbackEnding').
handbackWord :: Maybe Token -> TokenWord
handbackWord = maybe ReadyWord wordOf
  where
    wordOf = \case
        Ready _ -> ReadyWord
        NeedsDecision _ -> NeedsDecisionWord
        Await _ _ -> AwaitWord
        AwaitHandover _ -> AwaitWord
        Blocked _ -> BlockedWord
        Failed _ -> FailedWord

-- | What a hand-back records, and a question for the run itself to triage.
data Typed = Typed {events :: [Event], untriaged :: Maybe OneLine}
    deriving stock (Eq, Show)

{- | A worker's hand-back as the run at its step records it. @READY@ is the
step's done outcome, from the step's own runner only; a question is asked;
@BLOCKED@, @FAILED@, a plan found wrong and a question with no kind are the
run's own to triage (@state ask --from@): a worker's failure does not stop
the run. A worker's hand-back also says it returned, when it was logged at
work ('returnOf'), its span ended by this hand-back, in full. The sha is
the worktree's HEAD; the qid is the id of the next line, which a question
the run mints counts on from. A hand-back naming a child of a fan-out is
that child's, wherever the run's step is ('childFan'), so a re-plan never
files it as a worker's. An implementer's hand-back ends its slice's worker
('sliceEnded'): its @READY@ is no step's done, as the slices' await is
left by itself once every live slice is merged or dropped.
-}
typeHandback ::
    Steps ->
    OpenGraph ->
    RunState ->
    Maybe Sha ->
    QId ->
    AgentRole ->
    Maybe AgentId ->
    -- | The slice an implementer worked, when the caller knows it.
    Maybe SliceId ->
    Text ->
    Handback ->
    Either Refusal Typed
typeHandback steps g state worktreeHead next agent agentId slice message handback =
    case [fan | Just child <- [handback.run], Just fan <- [childFan state child]]
        <> [ ScopedFan place.scope fan
           | Just _ <- [leads agent]
           , At place <- [state.at]
           , Just fan <- [Fan.fanNamed place.name]
           ] of
        here : _ -> case handback.run of
            -- Its end is heard already: hearing it again is a goal that holds, and writes nothing.
            Just child | childOver state child -> Right (Typed [] Nothing)
            _ ->
                closed [] <$> fromChild state (fanIn state.fans here) handback
        [] -> do
            typed <- fromWorker steps g state worktreeHead next agent handback
            ended <- sliceEnded state (familyOf steps agent) agent slice handback
            Right
                (closed (ended <> maybeToList (returnOf state agent agentId slice ending)) typed)
  where
    -- The gaps last, so a question's line keeps the qid counted for it.
    closed more typed = typed {events = typed.events <> more <> gaps}
    ending = handbackEnding handback.token message
    gaps =
        gapEvents
            ( stepArea
                (maybe (askedAt state) (placeName . fst) (stepHere steps g state agent))
            )
            agent
            handback.gaps

-- | Where a gap was met: the step's name, on one line.
stepArea :: StateName -> GapArea
stepArea = GapArea . flattened . stateNameText

-- | The gaps a hand-back's @Gap:@ lines log, in order, met here by the worker that sent it.
gapEvents :: GapArea -> AgentRole -> [GapLine] -> [Event]
gapEvents here agent = map (Gapped . lineGap here agent)

{- | The slice's worker ended by its hand-back, at the version its @Brief:@
line names, else the one its latest running worker was briefed at: @READY@
does the version, @FAILED@ or @BLOCKED@ fails it, and a @Remaining:@ line,
a question or an @AWAIT@ hands it over unfinished. A fix slice's fixer's
@Touches:@ line is kept, none when it has none. Only the slice's job's
worker, by the agent's family ('Slice.roleOf'), works a slice; any other
role's hand-back ends none. An implementer works only a slice, while a
fixer also works outside one: the 10x's fixer of a PR's requested changes.
-}
sliceEnded ::
    RunState ->
    AgentRole ->
    AgentRole ->
    Maybe SliceId ->
    Handback ->
    Either Refusal [Event]
sliceEnded state family agent slice handback = case (Set.member family Slice.kind.workers, slice) of
    (False, _) -> Right []
    (True, Nothing)
        | family == Slice.roleOf Builds ->
            Left
                ( Why
                    ( "an implementer's hand-back ends its slice: state handback "
                        <> roleText agent
                        <> " --slice <id>"
                    )
                )
        | otherwise -> Right []
    (True, Just named) -> case Slice.roleOf . (.job) <$> live named of
        Just worker
            | worker /= family ->
                Left
                    ( Why
                        ( Slice.sliceText named
                            <> " is worked by its "
                            <> roleText worker
                            <> ": state handback "
                            <> roleText worker
                            <> " --slice "
                            <> sliceIdText named
                        )
                    )
        _ ->
            ( \ending -> [SliceMoved named (WorkerEnded (version named) ending (touched named))]
            )
                <$> endingOf
  where
    live = Work.lookupNode Slice.kind state.slices
    version named = fromMaybe (Slice.briefedAt state.slices named) handback.brief
    -- A slice the plan lacks touches nothing: its record is refused by name.
    touched named = case (.job) <$> live named of
        Just (Fixes _) -> fromMaybe Set.empty handback.touches
        Just Builds -> Set.empty
        Nothing -> Set.empty
    endingOf = case (handback.remaining, handback.token) of
        (Just _, _) -> Right BriefHandedOver
        (Nothing, Just (Ready _)) -> Right BriefDone
        (Nothing, Just (Failed _)) -> Right BriefFailed
        (Nothing, Just (Blocked _)) -> Right BriefFailed
        (Nothing, Just (NeedsDecision _)) -> Right BriefHandedOver
        (Nothing, Just (Await _ _)) -> Right BriefHandedOver
        (Nothing, Just (AwaitHandover _)) -> Right BriefHandedOver
        (Nothing, Nothing) -> Left NoToken

{- | A direct child's hand-back, wherever this run is: only a question is
this run's, which joins its pending to rule on or forward up. The rest
records nothing: no fan-out tracks the child, and the agent that spawned it
reads its reply.
-}
typeDirectHandback :: RunState -> RunId -> Handback -> Either Refusal Typed
typeDirectHandback state child handback = case handback.token of
    Nothing -> Left NoToken
    Just (NeedsDecision need) -> case need of
        Asks question -> Right (Typed [childAsked state child question] Nothing)
        StuckOn _ -> Left unaskedByChild
        Untyped _ -> Left unaskedByChild
        PlanWrong _ -> Right (Typed [] Nothing)
    Just (Ready _) -> Right (Typed [] Nothing)
    Just (Await _ _) -> Right (Typed [] Nothing)
    Just (AwaitHandover _) -> Left (NotAwaitable handoverWord handback.run)
    Just (Blocked _) -> Right (Typed [] Nothing)
    Just (Failed _) -> Right (Typed [] Nothing)

-- | A question a child run asked in its own run, put to this one.
childAsked :: RunState -> RunId -> Question -> Event
childAsked state child question = Asked (Asking question (askedAt state) (ChildRun child)) mempty

unaskedByChild :: Refusal
unaskedByChild =
    Why
        ( "a child asks by state ask in its own run: hand back "
            <> tokenWordText NeedsDecisionWord
            <> " <Kind> <qid>: <question>"
        )

{- | A child run's hand-back at the fan-out: what it said, under its run id,
which it must name. A question it asked joins this run's pending; its stop
leaves the task to another child or a park, and is this run's to triage.
-}
fromChild :: RunState -> TaskWork -> Handback -> Either Refusal Typed
fromChild state fan handback = case handback.run of
    Nothing -> Left (Why "a child's hand-back names its run: add Run: <run id> as line 2")
    Just child -> case handback.token of
        Nothing -> Left NoToken
        Just (Ready summary) ->
            Right
                (Typed (said (Finished summary (weightOf handback)) : prMoved summary) Nothing)
        Just token@(NeedsDecision need) -> case need of
            Asks question ->
                Right
                    (Typed [said (AsksUp question.qid), childAsked state child question] Nothing)
            PlanWrong _ -> ended token
            StuckOn _ -> Left unaskedByChild
            Untyped _ -> Left unaskedByChild
        Just (Await waiting ref) -> Right (Typed [said (Awaits waiting ref)] Nothing)
        -- Its parent records nothing once the child's agent is gone ('childGone'), which its caller decides.
        Just (AwaitHandover _) -> Left (NotAwaitable handoverWord (Just child))
        Just token@(Blocked _) -> ended token
        Just token@(Failed _) -> ended token
      where
        said = HandedBack child (childRef fan child)
        -- A round's READY keeps its PR; any other naming its PR first puts the task in review.
        prMoved summary = case childRef fan child >>= \ref -> (ref,) <$> lookupTask fan ref.task of
            Just (ref, task) -> case (task.shape, saidPr summary) of
                (RoundOn pr, _) -> [TaskMoved ref (Kept pr)]
                (OwnPr, Just pr) -> [TaskMoved ref (InReview pr)]
                (OwnPr, Nothing) -> []
            Nothing -> []
        -- Read back as the log reads it, so an out-of-rounds stop stays one.
        ended token = case parseStopLine (tokenLine token) of
            Just stop ->
                Typed [said (Ended stop)] . Just
                    <$> Bifunctor.first Why (oneLine (tokenLine token))
            Nothing -> Left (Why ("line 1 is no stop: " <> tokenLine token))

-- | A hand-back's weightiest ruling: 'Important' when it carries any such line.
weightOf :: Handback -> Weight
weightOf handback = case handback.important of
    [] -> Routine
    _ : _ -> Important

-- | A child of a fan-out that finished or stopped: its end is heard, it hands back nothing more.
childOver :: RunState -> RunId -> Bool
childOver state child =
    any
        (notElem child . map (.child.run) . Work.running . fanIn state.fans)
        (childFan state child)

{- | The step a worker's hand-back closes: the one forked, as a worker of a
group hands back wherever the run is, before its bind too (structured
concurrency); else the step here.
-}
stepHere ::
    Steps -> OpenGraph -> RunState -> AgentRole -> Maybe (Place, AnyStep)
stepHere steps g state agent =
    forkedStep steps g state agent
        <|> awaitedStep g state
        <|> listToMaybe
            [(place, step) | At place <- [state.at], Just step <- [stepNamed place.name]]

{- | At a group's await, the step its fork starts each child of, at the
fork's state: an implementer works @implement_slice@ while the run awaits
the slices, a fixer @fix_slice@ while it awaits the fix slices, a reviewer
@review_group@ while it awaits the reviewers.
-}
awaitedStep :: OpenGraph -> RunState -> Maybe (Place, AnyStep)
awaitedStep g state =
    listToMaybe
        [ (fork, step)
        | At place <- [state.at]
        , Just (Awaiting group) <- [Map.lookup place g.groupStates]
        , (fork, Forking forked) <- Map.toList g.groupStates
        , forked == group
        , fork.scope == place.scope
        , Just step <- [stepNamed fork.name]
        ]

-- | The step forked that this role runs, if a group's worker of it hands back.
forkedStep ::
    Steps -> OpenGraph -> RunState -> AgentRole -> Maybe (Place, AnyStep)
forkedStep steps g state agent =
    listToMaybe
        [ (metered.place, step)
        | metered <- forks g state
        , step@(AnyStep _ (SomeStep s)) <- stepsRunBy steps agent
        , stepName s == metered.step
        ]

{- | How a step's worker hands back: a report in its own shape, which needs
no token (a reviewer's table, a refine pass's findings), or a token line.
-}
data HandsBack = AsReport | WithToken

fromWorker ::
    Steps ->
    OpenGraph ->
    RunState ->
    Maybe Sha ->
    QId ->
    AgentRole ->
    Handback ->
    Either Refusal Typed
fromWorker steps g state worktreeHead next agent handback = case handback.token of
    -- A forked worker reports in its own shape (a researcher's opens with its index): any hand-back closes its child.
    Nothing -> recorded <$> done (not forked)
    Just (Ready _) -> recorded <$> done False
    Just token@(NeedsDecision need) ->
        deciding <$> case need of
            Asks question -> Right (recorded (asked question))
            StuckOn why -> Right (recorded (asked (Question stuckQId Stuck why)))
            PlanWrong _ -> triage token
            Untyped _ -> triage token
    -- The parent waits: nothing changes in this run.
    Just (Await _ _) -> Right (recorded [])
    Just (AwaitHandover _) -> Left (NotAwaitable handoverWord handback.run)
    Just token@(Blocked _) -> closing <$> triage token
    Just token@(Failed _) -> closing <$> triage token
  where
    recorded events = Typed events Nothing
    -- A forked worker is done whatever it says: its child hands back first.
    closing = prefixed (donePrefix forked)
    {- A report step's worker delivered its findings beside its decision: the
    step is done too. One whose done needs a field it lacks (a review's head) is not.
    -}
    deciding = prefixed decidedPrefix
    decidedPrefix = donePrefix (forked || reports)
    prefixed prefix typed = typed {events = prefix <> typed.events}
    donePrefix closes = case (closes, done False) of
        (True, Right events) -> events
        _ -> []
    -- The question's line comes after the done prefix: its qid is that line's id.
    stuckQId = case next of
        QId run n -> QId run (n + genericLength decidedPrefix)
    forked = isJust (forkedStep steps g state agent)
    reports = case stepHere steps g state agent of
        Just (place, step) -> case fst (doneOf place.scope step) of
            AsReport -> True
            WithToken -> False
        Nothing -> False
    -- Logged, so @state next@ advises the triage until the run asks it.
    triage token =
        (\line -> Typed [Event.WorkerHandedBack agent line] (Just line))
            <$> Bifunctor.first Why (oneLine (tokenLine token))
    asked question = [Asked (Asking question (askedAt state) asker) mempty]
    asker = maybe (Subagent agent) ChildRun handback.run
    done isReport = do
        (place, step@(AnyStep _ (SomeStep s))) <-
            maybe
                (Left (Why "the run is at no step a subagent runs"))
                Right
                (stepHere steps g state agent)
        let StateName label = stepName s
            AgentRole roleName = agent
        case (row steps s).runner of
            Agent runner _ | runner == familyOf steps agent -> Right ()
            Agent (AgentRole runner) _ -> Left (Why (label <> " is run by " <> runner <> ", not " <> roleName))
            Inline -> Left (Why (label <> " runs inline, not by " <> roleName))
        let (handsBack, events) = doneOf place.scope step
        case handsBack of
            WithToken | isReport -> Left NoToken
            WithToken -> events
            AsReport -> events
    {- One arm per layer, each total over its steps: how the step's worker
    hands back, and its outcome in the step's scope.
    -}
    doneOf :: ScopePath -> AnyStep -> (HandsBack, Either Refusal [Event])
    doneOf scope (AnyStep l (SomeStep s)) = case l of
        GatherLayer -> case s of
            Gather.Research -> tokened (took Gather.ResearchHandedBack)
            Gather.Interview -> inline s
            Gather.DeriskResearch -> tokened (took Gather.DeriskResearchHandedBack)
            Gather.DeriskInterview -> inline s
            Gather.Discuss -> inline s
            Gather.Notes -> inline s
        PlanLayer -> case s of
            Plan.SimplifyP -> reported (took SimplifyPlanDone)
            Plan.GeneralizeP -> reported (took GeneralizePlanDone)
            Plan.StandardsP -> reported (took StandardsPlanDone)
            Plan.AlignP -> reported (took AlignPlanDone)
            Plan.PlanS -> inline s
            Plan.Present -> inline s
            Plan.Confirm -> inline s
            Plan.Adjust -> inline s
            Plan.Adopt -> inline s
        BuildLayer -> case s of
            -- A forked child: a hand-back ends its slice's worker alone ('sliceEnded'), and the slices' await moves on by itself.
            Build.ImplementSlice -> tokened (Right [])
            Build.Implement -> inline s
            Build.Refactor -> tokened (took . RefactorDone =<< atHead)
            Build.Draft -> inline s
            Build.SliceS -> inline s
        ReviewLayer -> case s of
            -- Historical: no flow draws it, so no worker hands it back.
            Review.Review -> inline s
            -- The child review run's hand-back settles the review await, then this join passes.
            Review.Judged -> inline s
            -- A forked child: a hand-back ends its fix slice's fixer alone ('sliceEnded'), and the fixers' await moves on by itself.
            Review.FixSlice -> tokened (Right [])
            -- The join: the lead records it once every fixer's branch is merged.
            Review.Fix -> inline s
            Review.PickRows -> inline s
            Review.ReReview ->
                reported
                    (took . ReReviewRows =<< required "Reviewed head: <sha>" handback.reviewedHead)
        -- The review-lead runs each of its run's steps itself, but the forked one.
        ReviewRunLayer -> case s of
            -- A forked child: a hand-back ends its reviewer's worker alone, and the reviewers' await moves on by itself.
            ReviewRun.ReviewGroup -> reported (Right [])
            ReviewRun.GatherSources -> inline s
            ReviewRun.ReviewPlanS -> inline s
            ReviewRun.TriageS -> inline s
            ReviewRun.HandBack -> inline s
        ShipLayer -> case s of
            Ship.Describe -> tokened (took . DescribeDone =<< atHead)
            Ship.Visual -> tokened (took . VisualDone =<< atHead)
            Ship.SimplifyPR ->
                tokened
                    ( took . SimplifyPrDone
                        =<< maybe (Left (NoSimplified worktreeHead)) Right handback.simplified
                    )
            Ship.FixPR -> tokened (took . FixPrDone =<< atHead)
            Ship.AwaitCi -> inline s
            Ship.Ready -> inline s
            Ship.Gaps -> inline s
        TicketLayer -> case s of
            Ticket.WriteTicket -> inline s
            Ticket.Explain -> inline s
            Ticket.Doc -> inline s
            Ticket.Brief -> inline s
            Ticket.ReviewCode -> reported (took Ticket.ReviewCodeHandedBack)
        FanLayer -> case s of
            Fan.Breakdown _ -> inline s
            Fan.Merge _ -> inline s
        PickLayer -> inline s
        FuelLayer -> inline s
      where
        took :: (KnownLayer k) => Outcome (s :: k) l -> Either Refusal [Event]
        took outcome = Right [tookIn scope outcome]
    reported events = (AsReport, events)
    tokened events = (WithToken, events)
    inline :: (StepSet k) => Sing (s :: k) -> (HandsBack, Either Refusal [Event])
    inline s =
        let StateName label = stepName s
         in (WithToken, Left (Why (label <> " has no done a subagent hands back")))
    atHead :: Either Refusal Sha
    atHead = required "HEAD (run it in the worktree)" worktreeHead
    required :: Text -> Maybe a -> Either Refusal a
    required what = maybe (Left (Why ("no " <> what))) Right

{- | A tasked child whose agent is gone already, its run live: its own
handover, or the lead, recorded it, so a fresh agent resumes it.
-}
childGone :: RunState -> RunId -> Bool
childGone state child =
    any
        (any (agentGone . (.agent)) . (`Work.lookupChild` child) . fanIn state.fans)
        (childFan state child)
  where
    agentGone = \case
        Work.Gone _ -> True
        Work.InSession -> False
        Work.LostAtRestart -> False

-- | A tasked child's hand-back once it handed its run over ('AwaitHandover').
handoverHandback :: RunId -> Event.HandoverReason -> Text
handoverHandback child reason =
    renderHandback
        Handback
            { token = Just (AwaitHandover reason)
            , run = Just child
            , reviewedHead = Nothing
            , simplified = Nothing
            , touches = Nothing
            , brief = Nothing
            , remaining = Nothing
            , gaps = []
            , important = []
            }
