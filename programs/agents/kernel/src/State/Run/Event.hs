{- | One line of a run's log: what happened, and the envelope that names and
places it. A step's outcome is an 'AnyOutcome' of its layer, named by the
step it ends ("State.Step.Catalog"), so a log is read off the flow's graph. A question is an
'Asking' and the events on its id that close it. The 10x's fan-out logs its
children ('Spawned', 'HandedBack'), the agents it sends ('Spawning',
'Resumed', 'Gone', 'Restarted') and its tasks ('TaskAdded', 'TaskMoved', 'Held',
'ActedOn') as stay events. A lead logs each subagent it spawns as a span
('SpanStarted', 'SpanEnded'), and hands back after those at work; a child
run, the agent leading it that ended with no hand-back ('AgentEnded'). A line
logged in error is 'Voided', never edited out: replay drops both lines.
-}
module State.Run.Event (
    Envelope (..),
    Source (..),
    EventId (..),
    eventId,
    RunId,
    AgentId (..),
    parseRunId,
    runIdText,
    SessionId (..),
    parseSessionId,
    Digest (..),
    Event (..),
    Start (..),
    epochDeadline,
    childDeadline,
    Handover (..),
    HandoverReason (..),
    AgentGone (..),
    Session (..),
    Harness (..),
    parseHarness,
    Model (..),
    namedModel,
    Provider (..),
    SpanId (..),
    SpanStart (..),
    Checkout (..),
    SpanEnding (..),
    Told (..),
    toldWord,
    TokenWord (..),
    Usage (..),
    Response (..),
    ModelId (..),
    parseModelId,
    noTokens,
    unreported,
    FlowName (..),
    LedFlow (..),
    Principal (..),
    Parent (..),
    Link (..),
    Op (..),
    Reply (..),
    Asking (..),
    Asker (..),
    AgentRole (..),
    roleText,
    Stop (..),
    StopReason (..),
    Note (..),
    RefusalCode (..),
    AnyOutcome,
    stepTook,
    tookIn,
    tookEvent,
    DraftPr (..),
    Commit (..),
    Picks (..),
    Judgement (..),
    Sha (..),
    Url (..),
    Branch (..),
    Label (..),
    VerdictKey (..),
    Check (..),
    StateName (..),
    TaskId (..),
    TaskRef (..),
    Task (..),
    Base (..),
    EpicName,
    EpicMove (..),
    NonBlank,
    Shape (..),
    ReviewTarget (..),
    RunFlow (..),
    runFlowName,
    PlanCall (..),
    Repo (..),
    Topic (..),
    Tasks,
    BreakdownTasks (..),
    BreakdownError (..),
    breakdown,
    taskList,
    tasksInOrder,
    builtOn,
    Child (..),
    ChildTask (..),
    Said (..),
    Waiting (..),
    TaskState (..),
    DepsEdit (..),
    SliceId,
    Slice (..),
    SliceJob (..),
    Problem (..),
    problemText,
    SliceMove (..),
    SliceEnding (..),
    ReviewerMove (..),
    Instruction (..),
    InstructionKind (..),
    Verbatim,
    parseVerbatim,
    verbatimText,
    RunLabel,
    parseRunLabel,
    runLabelText,
    labelsOf,
    isObservation,
    Need (..),
    artifactsOf,
    spansOf,
    placeOf,
) where

import Data.Char (isAlphaNum, isAscii, isDigit, isSpace)
import Data.Foldable (toList)
import Data.List.NonEmpty (NonEmpty)
import Data.Maybe (fromMaybe, listToMaybe)
import Data.Set (Set)
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Time (UTCTime, addUTCTime, diffUTCTime)
import Data.Time.Clock.POSIX (posixSecondsToUTCTime)
import Numeric.Natural (Natural)
import State.Artifact (AbsPath, Artifact, Uri)
import State.Category.Effect (Waiting (..))
import State.Category.Flow (ScopePath, qualifyEvent)
import State.Category.Fuel (Area)
import State.Category.Step (EventName, Outcome, StateName (..))
import State.FlowName (LedFlow (..))
import State.LineCounts (LineCounts)
import State.Requirement qualified as Requirement
import State.Review.Cause qualified as Cause
import State.Review.Finding qualified as Review
import State.Review.Handback (Concern)
import State.Review.Log qualified as Log
import State.Review.Reviewer (ReviewerId)
import State.Review.Slot (Placed, Slot)
import State.Role (AgentRole (..), FlowName (..), roleText)
import State.Run.Ask (
    Above,
    ChildTask (..),
    Link (..),
    OneLine,
    Op (..),
    Parent (..),
    Principal (..),
    Proposal,
    QId,
    Question,
    Reply (..),
    Weight,
 )
import State.Run.Epic (EpicMove (..))
import State.Run.Feedback (Sentiment)
import State.Run.Gap (Gap, GapMove, GapSource)
import State.Run.IJson (IJson)
import State.Run.Id (
    AgentId (..),
    Digest (..),
    EventId (..),
    RunId,
    ShardId,
    SliceId,
    SpanId (..),
    TaskId (..),
    TaskRef (..),
    parseRunId,
    runIdText,
 )
import State.Run.Observation (Observation)
import State.Run.SelfResume (SelfResume)
import State.Run.Stopgap (StopgapAt)
import State.Run.Tier (Tier)
import State.Run.Trigger (Trigger)
import State.Step.Artifact (
    Base (..),
    Branch (..),
    BreakdownError (..),
    BreakdownTasks (..),
    Check (..),
    Commit (..),
    DraftPr (..),
    EpicName,
    Judgement (..),
    Label (..),
    NonBlank,
    Picks (..),
    PlanCall (..),
    Repo (..),
    ReviewTarget (..),
    RunFlow (..),
    Sha (..),
    Shape (..),
    Task (..),
    Tasks,
    Topic (..),
    Url (..),
    VerdictKey (..),
    breakdown,
    builtOn,
    runFlowName,
    taskList,
    tasksInOrder,
    verdictKeyText,
 )
import State.Step.Catalog (AnyOutcome, KnownLayer, outcome, outcomeEvent)
import Text.Read (readMaybe)

{- | The id is not stored: a CLI record's is its run and seq, so only a hook
record carries one of its own.
-}
data Envelope = Envelope
    { source :: Source
    , seq :: Natural
    , ts :: UTCTime
    , run :: RunId
    , head :: Maybe Sha
    , session :: Maybe SessionId
    , event :: Event
    }
    deriving stock (Eq, Show)

{- | Who wrote the line. A hook can fire twice for one message, so its record
is keyed on a hash of the run, agent and message, and the second is a no-op.
-}
data Source = Cli | Hook Digest
    deriving stock (Eq, Show)

eventId :: Envelope -> EventId
eventId envelope = case envelope.source of
    Cli -> Numbered envelope.run envelope.seq
    Hook digest -> Hashed digest

newtype SessionId = SessionId Text
    deriving stock (Eq, Show)

-- | A harness session's id; an empty one is no session at all.
parseSessionId :: Text -> Maybe SessionId
parseSessionId raw = if Text.null raw then Nothing else Just (SessionId raw)

data Event
    = Started Start
    | {- | The user let the gather loop go on, and why: its researchers and
      questions start afresh.
      -}
      Extended Text
    | {- | A gap the lead saw in the flow or its tools, logged in place of a
      loose notes file: it moves nothing.
      -}
      Gapped Gap
    | {- | A step's outcome, or a mode's skip, inside the scopes its step sits
      in: the one event that moves the run. 'tookEvent' is its name on the wire.
      -}
      Took ScopePath AnyOutcome
    | -- | The run stops: frozen, it keeps every question and task as they stand.
      Stopped Stop
    | -- | A stopped run goes on where it stopped, and why (@state init --resume --reopen@).
      Reopened Text
    | {- | A question for this run to rule on or forward: its own, or one handed
      up to it, under the id it was first asked by, and the labels it was
      asked with. The fold reads the 'Asking' alone.
      -}
      Asked Asking (Set RunLabel)
    | {- | The question is 'State.Run.Ask.Security' from here on. The event names no
      kind, so none re-tags a question away from it (law Ceiling).
      -}
      RetaggedSecurity QId
    | -- | This run ruled on the question (law Audit).
      RuledOn QId Proposal
    | -- | This run passed the question up, to whoever started it.
      Forwarded QId Above
    | -- | The answer that came down, and who gave it.
      Answered QId Reply Above
    | {- | The question waits for a later answer, and why: it stays open, and
      only 'Answered' closes it. Not @Parked@: a task's 'TaskState' is.
      -}
      QuestionParked QId OneLine
    | -- | The escape edge, outside the graph: to the named state, and why.
      Overridden StateName Text
    | -- | An event the run refused, logged so the next read can warn of it.
      Refused Note
    | -- | The 10x spawns an engineer for the task, before the child's @init@ logs 'Spawned'.
      Spawning TaskRef
    | -- | A child run started for a task, at the fan-out (written by the child's @init@).
      Spawned Child
    | {- | The 10x resumes the child run, which works again until it hands back.
      Its task, if it took one, is copied from the child's 'Spawned'.
      -}
      Resumed RunId (Maybe TaskRef)
    | -- | What a child run's hand-back said, by its run id, and its task as 'Resumed' names it.
      HandedBack RunId (Maybe TaskRef) Said
    | -- | Where a task's PR stands, as the 10x saw it.
      TaskMoved TaskRef TaskState
    | -- | A finding held back from a task's PR, at this url.
      Held TaskRef Url
    | -- | The 10x acted on the task's held wake at this url: it is held no more.
      ActedOn TaskRef Url
    | {- | A task joins the fan-out's plan (@state task add@): at the breakdown
      step, before @breakdown.done@ closes the plan, or after it, as a base
      fix. It joins the breakdown logged at this seq; at
      its own seq, it starts one.
      -}
      TaskAdded Natural Task
    | {- | The task of the breakdown logged at this seq is this one from here
      on, by its id: its other fields replaced whole (@state task change@).
      -}
      TaskChanged Natural Task
    | {- | The task leaves its breakdown: a tombstone, its id never used again
      (@state task drop@).
      -}
      TaskDropped TaskRef
    | {- | The lead's session started afresh, so every agent it had at work
      is gone: no task has one until the 10x sends one again.
      -}
      Restarted
    | {- | A worker's hand-back line 1 the run triages as a question of its own
      (@state ask --from <role>@) before it goes on: a stop, or a question with no kind.
      -}
      WorkerHandedBack AgentRole OneLine
    | {- | The agent leading this child run stopped before it handed back: a
      user's stop, its spawner's, a crash (written by the stop hook).
      -}
      AgentEnded AgentId
    | {- | The agent of this tasked child run is gone, the run itself live
      (@prov:wasEndedBy@, W3C PROV-DM 5.1.7): no agent is at work on its
      task until the lead resumes it with a fresh one. No try is spent.
      -}
      Gone RunId AgentGone
    | {- | The line of this seq is void, and why: replay drops it and this
      line, as if neither was logged ("State.Run.Fold").
      -}
      Voided Natural Text
    | {- | The run moved to this worktree, of this GitHub repo when its
      @origin@ names one: the worktree its @init@ logged no longer holds it.
      -}
      WorktreeMoved AbsPath (Maybe Repo)
    | {- | A file or URL the run registered, derived from the artifact of
      this seq in the same run, if any (@prov:wasDerivedFrom@), made by
      the agent of this span, if any (@prov:wasGeneratedBy@), its labels and its tier.
      -}
      ArtifactLogged Artifact (Maybe Natural) (Maybe SpanId) (Set RunLabel) Tier
    | {- | A note under its topic, then its text, labels and tier: context a
      fresh agent reads.
      -}
      Noted Text Text (Set RunLabel) Tier
    | {- | The note or artifact logged at this seq of the run has this tier
      from here on. Taken whatever state the run is in, a finished one too.
      -}
      Retiered Natural Tier
    | -- | The agent hands the run over to a fresh one, and why.
      HandedOver Handover
    | -- | A harness session started on the run (written by the session-start hook).
      SessionStarted Session
    | {- | The gap logged at this seq of the run moves on: a fix proposed, or
      closed. Taken whatever state the run is in, a finished one too.
      -}
      GapMoved Natural GapMove
    | {- | Who owns the fix of the gap logged at this seq of the run, from here
      on: the newest wins. Taken whatever state the run is in, a finished one too.
      -}
      GapSourced Natural GapSource
    | {- | The run's lead spawned a subagent: a span, named by this line's
      seq, open until a 'SpanEnded' names it (written by the spawn hook).
      -}
      SpanStarted SpanStart
    | {- | The subagent of this span ended, how, what its own requests got
      back, and the commit its checkout was at then (OpenTelemetry's
      @vcs.ref.head.revision@): none when its span ran in no repository, the
      kernel could not read it (a worker that died with no hand-back), or on a
      line from before heads were recorded.
      -}
      SpanEnded SpanId SpanEnding Response (Maybe Sha)
    | -- | An epic of the run opened, made ready or merged ("State.Run.Epic").
      EpicMoved EpicName EpicMove
    | -- | The commit a task's branch is at, as the 10x saw it: its status stays.
      TaskHead TaskRef Sha
    | {- | The task builds on another base from here on, and why: its
      dependency merged, or the stack was reordered. Its dependencies change
      too, when the edit names them.
      -}
      TaskBaseChanged TaskRef Base NonBlank DepsEdit
    | {- | The user's instruction, word for word: it retires the active one
      logged at this seq, if one is named (@dcterms:replaces@).
      -}
      Instructed Instruction (Maybe Natural)
    | -- | The user must do something by hand, open until a 'UserNeededDone' names its seq.
      UserNeeded Need
    | -- | The need logged at this seq of the run is done, maybe with a note.
      UserNeededDone Natural (Maybe NonBlank)
    | {- | A stopgap's value from here on, and why: the newest one of its key
      and scope is in force. The kernel never reads it ("State.Run.Stopgap").
      -}
      StopgapSet StopgapAt IJson NonBlank
    | -- | A stopgap is in force no more, and why: unsetting one not set changes nothing.
      StopgapUnset StopgapAt NonBlank
    | -- | A slice joins the engineer's plan, last (@state slice add@).
      SliceAdded Slice
    | {- | The slice of its id is this one from here on (@state slice
      change@): changed once a worker was sent, its brief's next version.
      -}
      SliceChanged Slice
    | -- | The slice leaves the plan: a tombstone, its id never used again.
      SliceDropped SliceId
    | -- | A worker sent to the slice or stopped, or the slice merged.
      SliceMoved SliceId SliceMove
    | {- | A requirement joins the run under the id the kernel allocated it
      (@state requirement add@), at its first version.
      -}
      RequirementAdded Requirement.RequirementId Requirement.Requirement
    | -- | A live requirement's text from here on, its next version (@state requirement change@).
      RequirementChanged Requirement.RequirementId NonBlank
    | -- | The requirement leaves the run: a tombstone, its id never used again.
      RequirementDropped Requirement.RequirementId
    | -- | The user's feedback, its sentiment and words (@state feedback@): logged only, the fold ignores it.
      FedBack Sentiment NonBlank
    | {- | A reviewer joins the review's plan on a shard: a locked one the
      kernel's rule seeded, or a requirement group's.
      -}
      ReviewerPlanted Placed
    | -- | A group's reviewer's slot leaves the plan: a tombstone, its id never used again.
      ReviewerDropped Slot
    | {- | The lead recorded a slot's worker by hand (@state reviewer
      spawned@, @state handback reviewer --reviewer@): a hook missed it.
      -}
      ReviewerMoved Slot ReviewerMove
    | -- | A source the review's reviewers read: gathered by this run, or inherited.
      ReviewGathered Log.SourceOrigin Log.Source
    | {- | The causes the skeptics of the review's risk listed, logged with
      the risk: once a run, as the risk is gathered once.
      -}
      CausesListed Cause.Listing
    | -- | A listed cause's owner, the lead's: the latest per cause stands.
      CauseOwned Cause.CauseId Cause.Owner
    | -- | A shard joins the review's plan: the same shard again is a no-op.
      ShardPlanned Log.Shard
    | {- | A shard leaves the review's plan before its reviewers are planted
      (@state shard drop@): dropping one the plan lacks is a no-op.
      -}
      ShardDropped ShardId
    | {- | The lead leaves the diff's files under this path out of the plan,
      for this reason (@state shard defer@): they stay in the coverage count.
      -}
      FileDeferred Review.Path NonBlank
    | -- | A reviewer read a file of the diff, in its shard.
      FileReviewed ReviewerId Log.ShardRef Review.Path
    | {- | A finding raised by a reviewer in its shard, posted by an earlier
      round, or raised by the lead from a reviewer's concern (@state concern
      raise@), which settles the concern: the same again is a no-op, another
      under its id is refused.
      -}
      FindingRaised Log.Raise (Review.Finding Review.FindingId)
    | -- | The lead's call on a raised finding from here on: the latest wins.
      FindingTriaged Review.FindingId Review.Decision
    | -- | The lead discarded an open concern at the triage, for this reason, which settles it.
      ConcernDropped Review.ConcernId Review.Discard
    | {- | A reviewer's judgement of a requirement in its slot, and its
      reason: the latest per requirement wins.
      -}
      RequirementJudged Slot Requirement.RequirementId Judgement NonBlank
    | -- | What the harness saw, logged only: the fold takes it as a no-op ("State.Run.Observation").
      Observed Observation
    | -- | A step of a self-resume, logged only: the fold takes it as a no-op ("State.Run.SelfResume").
      SelfResumed SelfResume
    deriving stock (Eq, Show)

-- | The event a step's outcome appends, at a step in no scope.
stepTook :: (KnownLayer k) => Outcome (s :: k) l -> Event
stepTook = tookIn mempty

-- | The event a step's outcome appends, at a step inside these scopes.
tookIn :: (KnownLayer k) => ScopePath -> Outcome (s :: k) l -> Event
tookIn scope = Took scope . outcome

-- | @security/review.rows@: the graph's edge an outcome takes, and its name in the log.
tookEvent :: ScopePath -> AnyOutcome -> EventName
tookEvent scope = qualifyEvent scope . outcomeEvent

{- | The run's environment is data here, read by whoever delivers advice, never
by the flow: a flow does not branch on who runs it (law Principal-blind).
-}
data Start = Start
    { flow :: RunFlow
    , notes :: FilePath
    , principal :: Principal
    , interface :: Set Op
    , worktree :: AbsPath
    -- ^ The git top of the directory @init@ ran in.
    , repo :: Maybe Repo
    -- ^ The worktree's GitHub repo, when its @origin@ names one.
    , deadline :: Maybe UTCTime
    {- ^ When the job that runs it is killed, as @REVIEW_DEADLINE@ told
    @init@: none for a run with no time budget.
    -}
    }
    deriving stock (Eq, Show)

{- | A run's deadline from @REVIEW_DEADLINE@'s text: whole seconds since
the Unix epoch, digits only. Any other text is none, which @init@ refuses.
-}
epochDeadline :: Text -> Maybe UTCTime
epochDeadline raw
    -- readMaybe alone takes a sign and spaces.
    | Text.all isDigit raw =
        posixSecondsToUTCTime . fromInteger <$> readMaybe (Text.unpack raw)
    | otherwise = Nothing

{- | When each child of a run that started at this time must have ended,
under the run's deadline: three quarters of the way there, so the lead
keeps the last quarter to triage and report. A deadline already past gives
one past too.
-}
childDeadline :: UTCTime -> UTCTime -> UTCTime
childDeadline started deadline =
    addUTCTime (diffUTCTime deadline started * 3 / 4) started

-- | A hand-over to a fresh agent: why, where the work stands, and what to do next.
data Handover = Handover
    { reason :: HandoverReason
    , summary :: Verbatim
    , next :: NonEmpty Verbatim
    }
    deriving stock (Eq, Show)

-- | Why the agent hands over: its context is full, the user asked, or it crashed.
data HandoverReason = Context | User | Crash
    deriving stock (Eq, Show, Enum, Bounded)

{- | Why a child run's agent is gone: the child ran @state handover@ for
this reason, or the lead released it (@state record gone@), and why.
-}
data AgentGone
    = HandoverBy HandoverReason
    | Released OneLine
    deriving stock (Eq, Show)

-- | A harness session as its session-start hook saw it.
data Session = Session
    { harness :: Harness
    -- ^ The harness's own name for itself, its adapter's constant.
    , transcript :: Maybe AbsPath
    {- ^ The session's transcript file. Optional, unlike #552's Appendix B:
    a harness that writes none (OpenCode) leaves the key out.
    -}
    , launchDir :: Maybe AbsPath
    {- ^ The directory the session was launched in, which stays put when its
    shell changes directory: OpenTelemetry's @process.working_directory@ of
    the harness. A harness that names none leaves the key out. The run's
    first one is its origin ('State.Protocol.Relay.origin').
    -}
    , trigger :: Trigger
    -- ^ Why the session started on this run. Not @source@: an envelope's is who wrote it.
    , model :: Maybe Model
    -- ^ The model the harness asked for, when the hook names it.
    }
    deriving stock (Eq, Show)

-- | The harness's own name for itself, @claude-code@ or @opencode@: never empty.
newtype Harness = Harness Text
    deriving stock (Eq, Show)

parseHarness :: Text -> Maybe Harness
parseHarness raw = if Text.null raw then Nothing else Just (Harness raw)

{- | A model a request names, as OpenTelemetry's GenAI conventions do
(<https://github.com/open-telemetry/semantic-conventions-genai/blob/main/docs/gen-ai/client-invoke-agent.md>):
@name@ is its provider's own id of it (@gen_ai.request.model@), never
@provider/model@, and its provider (@gen_ai.provider.name@) is none when the
harness does not tell it. A provider names no model alone.
-}
data Model = Model {name :: Text, provider :: Maybe Provider}
    deriving stock (Eq, Show)

{- | The model a request names and its provider, each none when unknown.
Refused, as the provider alone, when it names a provider and no model.
-}
namedModel :: Maybe Text -> Maybe Provider -> Either Provider (Maybe Model)
namedModel name provider = case (name, provider) of
    (Just named, _) -> Right (Just (Model named provider))
    (Nothing, Nothing) -> Right Nothing
    (Nothing, Just alone) -> Left alone

{- | A provider as the harness names it, such as @anthropic@: open, as the
kernel maps no harness's ids to OpenTelemetry's well-known values.
-}
newtype Provider = Provider Text
    deriving stock (Eq, Show)

{- | A subagent as its spawn saw it: its role and that role's family, its
harness, its brief in full, the span of the agent that spawned it, the
model the spawn asked for, and the step the run was at. The family is read
at the spawn, so the fold matches the worker to its fan from the log alone.
-}
data SpanStart = SpanStart
    { role :: AgentRole
    , family :: AgentRole
    -- ^ The role whose fan it joins ("State.Table"'s 'State.Table.familyOf'): its own role, unless the list puts it in another's.
    , harness :: Harness
    , brief :: Text
    , parent :: Maybe SpanId
    -- ^ None when the run's lead spawned it, which has no span.
    , model :: Maybe Model
    -- ^ The model the spawn named, when it named one.
    , step :: Maybe StateName
    {- ^ The step the run was at as it spawned, inside its scopes, as
    @step_visits@ spells it. None only on a line from before steps were
    recorded.
    -}
    , checkout :: Checkout
    -- ^ The git checkout the subagent works in, as it spawned.
    }
    deriving stock (Eq, Show)

{- | Where a subagent works: in no git repository, or in a checkout (a
worktree's top) at a commit as it spawned (OpenTelemetry's
@vcs.ref.base.revision@). A line from before checkouts were recorded reads
as none.
-}
data Checkout = NoRepo | InRepo AbsPath Sha
    deriving stock (Eq, Show)

{- | How a span ended: its agent handed back, with the token line 1 opened
with and the hand-back in full, or it ended with none. A blocked or failed
hand-back is still one: the token says how it went, not whether it ran. An
agent that stopped with no hand-back ends with its closing message, if it
left one: no step moves on it, but a real hand-back that follows replaces it
('State.Run.Fold.endSpan').
-}
data SpanEnding = WithHandback Told Text | NoHandback (Maybe Text)
    deriving stock (Eq, Show)

{- | What a hand-back's end event tells of it: the token its line 1 opened
with; that token for a reviewer's hand-back the kernel took with what of it
did not read, its concern; or the kernel's rejection of a reviewer's
hand-back it could not take (events the log refused, or once a malformed
block), with the reason. A rejection counts as @FAILED@, so a retry may
follow. 'Trimmed' is how logs before concerns kept a reviewer's finding
bullets it could not read, each as written: replay only, no code writes it.
-}
data Told
    = Told TokenWord
    | Concerned TokenWord Concern
    | Trimmed TokenWord (NonEmpty Text)
    | Rejected NonBlank
    deriving stock (Eq, Show)

-- | The token the hand-back counts as: a rejected one failed.
toldWord :: Told -> TokenWord
toldWord = \case
    Told word -> word
    Concerned word _ -> word
    Trimmed word _ -> word
    Rejected _ -> FailedWord

-- | The word a hand-back's line 1 opens with, one per hand-back token.
data TokenWord = ReadyWord | NeedsDecisionWord | AwaitWord | BlockedWord | FailedWord
    deriving stock (Eq, Show, Bounded, Enum)

{- | The tokens a span's own requests used, its children's aside. A count the
harness did not report is 'Nothing', never 0. @inputTokens@ includes the
two cache counts. @contextPeakTokens@ is the most context one request sent,
its input with both cache counts: how full the agent's context got.
-}
data Usage = Usage
    { inputTokens :: Maybe Natural
    , outputTokens :: Maybe Natural
    , cacheReadTokens :: Maybe Natural
    , cacheWriteTokens :: Maybe Natural
    , contextPeakTokens :: Maybe Natural
    }
    deriving stock (Eq, Show)

-- | No count reported.
noTokens :: Usage
noTokens = Usage Nothing Nothing Nothing Nothing Nothing

{- | What a span's own requests got back, as its harness reported it at the
span's end: the tokens they used (GenAI's @gen_ai.usage.*@) and the model
that answered them (@gen_ai.response.model@), none when not reported.
-}
data Response = Response {usage :: Usage, responseModel :: Maybe ModelId}
    deriving stock (Eq, Show)

-- | Nothing reported: what a hand-back piped in by hand knows.
unreported :: Response
unreported = Response noTokens Nothing

{- | A model's id as its provider's response names it, such as
@claude-opus-4-1-20250805@: never empty. Not a 'Model': a response names
no provider of its own.
-}
newtype ModelId = ModelId Text
    deriving stock (Eq, Show)

parseModelId :: Text -> Maybe ModelId
parseModelId raw = if Text.null raw then Nothing else Just (ModelId raw)

-- | A question as it reached this run, and the step the run was at.
data Asking = Asking {question :: Question, step :: StateName, from :: Asker}
    deriving stock (Eq, Show)

-- | Who put the question to this run.
data Asker = Itself | Subagent AgentRole | ChildRun RunId
    deriving stock (Eq, Show)

data Stop = Stop {reason :: StopReason, why :: Text}
    deriving stock (Eq, Show)

-- | @replan@ ends this run; a new run starts at @Ctx@.
data StopReason = Blocked | Failed | Replan | OutOfRounds
    deriving stock (Eq, Show, Enum, Bounded)

-- | A refusal as the reader saw it: its code, what was wrong, and the fix.
data Note = Note {code :: RefusalCode, message :: Text, fix :: Text}
    deriving stock (Eq, Show)

{- | A refusal's stable snake_case name, low-cardinality like OpenTelemetry's
@error.type@: one per refusal constructor, never @other@.
-}
newtype RefusalCode = RefusalCode {codeText :: Text}
    deriving stock (Eq, Ord, Show)

-- | A child run of the fan-out: its run id, what it was spawned for and its worktree.
data Child = Child {run :: RunId, task :: ChildTask TaskRef, worktree :: FilePath}
    deriving stock (Eq, Show)

-- | A child's hand-back, typed: only 'AsksUp' and 'Awaits' leave it running.
data Said
    = {- | @READY@, its summary, and its weightiest ruling: 'Important' when
      any ruling line it carried is.
      -}
      Finished OneLine Weight
    | -- | A question it forwarded up, now pending in this run.
      AsksUp QId
    | -- | What it cannot wait on itself, on these refs: this run waits, then resumes the child.
      Awaits Waiting OneLine
    | Ended Stop
    deriving stock (Eq, Show)

-- | Where a task's PR stands; the child's own hand-back settles it otherwise.
data TaskState
    = InCi Url
    | InReview Url
    | Merged Url
    | -- | A round's PR, left open on purpose: settled, and no merge awaited.
      Kept Url
    | -- | Another round on this PR, asked of a task in review, kept or merged: open until its child's READY keeps it.
      Round Url
    | -- | Set aside, and why: a parked task counts as settled.
      Parked Text (Maybe Url)
    | {- | Done as the run's rules define it, its PR left open: settled, not
      merged, and no merge awaited.
      -}
      Delivered Url
    deriving stock (Eq, Show)

{- | What a base change does to the task's dependencies: keeps them, or
sets them to these, none to many.
-}
data DepsEdit = DepsKept | DepsSet (Set TaskId)
    deriving stock (Eq, Show)

{- | A slice of an engineer's plan: its worker's brief, the slices whose
merged work it builds on, and its job.
-}
data Slice = Slice {id :: SliceId, deps :: [SliceId], brief :: NonBlank, job :: SliceJob}
    deriving stock (Eq, Show)

{- | What a slice's worker does: builds the plan's work, or fixes these
problems a review pick found. A fix slice holds rows and unmet requirements
only: the boundary refuses 'Failing', which no review pick names.
-}
data SliceJob = Builds | Fixes (NonEmpty Problem)
    deriving stock (Eq, Show)

-- | What went wrong in a loop's round: a review row, an unmet requirement or a failing CI check.
data Problem = Row Label | Unmet VerdictKey | Failing Check
    deriving stock (Eq, Ord, Show)

-- | A problem in words, as a stuck ask or a refusal names it to the lead.
problemText :: Problem -> Text
problemText = \case
    Row (Label label) -> "row " <> label
    Unmet key -> verdictKeyText key <> " not met"
    Failing (Check check) -> "failing " <> check

-- | What happened to a slice's worker, or to the slice's work.
data SliceMove
    = -- | A worker was sent, briefed at this version of the slice.
      WorkerSent Natural
    | -- | The lead stopped the slice's running worker.
      WorkerStopped
    | {- | The slice's worker handed back for this version of its brief, its
      @Brief: v<n>@ line: a worker steered to a newer brief names that one.
      Beside it, the areas a fix slice's fixer said it touched, its
      @Touches:@ line: none when it named none, and always none for a slice
      that builds, whose review is never cut short.
      -}
      WorkerEnded Natural SliceEnding (Set Area)
    | {- | The lead merged the slice's branch into the PR branch: its head
      then, and what the slice's workers changed, from the first one's base
      to the last one's head; none when no worker's commits were recorded.
      -}
      SliceMerged Sha (Maybe LineCounts)
    | {- | The lead cut the slice's worktree here (@state slice worktree@):
      its workers work in it from here on.
      -}
      WorktreeCut AbsPath
    deriving stock (Eq, Show)

{- | What happened to a reviewer's worker: no version, as a reviewer's
brief never changes.
-}
data ReviewerMove
    = -- | A worker was sent to the reviewer.
      ReviewerSent
    | {- | The reviewer's worker handed back, as its line 1 told or as the
      kernel rejected it, and the whole text as given. The text is absent
      only on events logged before the kernel kept it.
      -}
      ReviewerHandedBack Told (Maybe Text)
    deriving stock (Eq, Show)

-- | How a slice's worker handed back its brief's version.
data SliceEnding
    = -- | @READY@: the version is done, its branch ready to merge.
      BriefDone
    | -- | @FAILED@ or @BLOCKED@: a retry of the version may follow.
      BriefFailed
    | {- | Handed over unfinished, its @Remaining:@ line saying what is left,
      or stopped on a question: a successor may follow.
      -}
      BriefHandedOver
    deriving stock (Eq, Show, Enum, Bounded)

-- | What the user told the run to keep to, of this kind, in the user's own words.
data Instruction = Instruction {kind :: InstructionKind, text :: Verbatim}
    deriving stock (Eq, Show)

{- | The user's words as given: a character at least that is no space, line
breaks kept. Built by 'parseVerbatim' alone.
-}
newtype Verbatim = Verbatim Text
    deriving stock (Eq, Show)

parseVerbatim :: Text -> Maybe Verbatim
parseVerbatim raw
    | Text.all isSpace raw = Nothing
    | otherwise = Just (Verbatim raw)

verbatimText :: Verbatim -> Text
verbatimText (Verbatim text) = text

{- | A label on a note, question or artifact, which a later read selects by
(@state sql@ over @labels@). Its syntax is a Kubernetes label value's, though
never empty: 1 to 63 ASCII letters, digits, @-@, @_@ or @.@, a letter or digit
at each end. Case counts. Built by 'parseRunLabel' alone. Named apart from
the @Label@ of a summand in a flow ("State.Category.Flow") and of a picked
row ('Label').
-}
newtype RunLabel = RunLabel Text
    deriving stock (Eq, Ord, Show)

parseRunLabel :: Text -> Maybe RunLabel
parseRunLabel raw = case (Text.uncons raw, Text.unsnoc raw) of
    (Just (first, _), Just (_, final))
        | Text.length raw <= 63
        , alphaNum first
        , alphaNum final
        , Text.all inner raw ->
            Just (RunLabel raw)
    _ -> Nothing
  where
    alphaNum c = isAscii c && isAlphaNum c
    inner c = alphaNum c || c `elem` ['-', '_', '.']

runLabelText :: RunLabel -> Text
runLabelText (RunLabel text) = text

-- | The labels an event carries: a note's, a question's or an artifact's; none on any other.
labelsOf :: Event -> Set RunLabel
labelsOf = \case
    Asked _ labels -> labels
    ArtifactLogged _ _ _ labels _ -> labels
    Noted _ _ labels _ -> labels
    Retiered {} -> mempty
    Started {} -> mempty
    Extended {} -> mempty
    Gapped {} -> mempty
    Took {} -> mempty
    Stopped {} -> mempty
    Reopened {} -> mempty
    RetaggedSecurity {} -> mempty
    RuledOn {} -> mempty
    Forwarded {} -> mempty
    Answered {} -> mempty
    QuestionParked {} -> mempty
    Overridden {} -> mempty
    Refused {} -> mempty
    Spawning {} -> mempty
    Spawned {} -> mempty
    Resumed {} -> mempty
    HandedBack {} -> mempty
    TaskMoved {} -> mempty
    Held {} -> mempty
    ActedOn {} -> mempty
    TaskAdded {} -> mempty
    TaskChanged {} -> mempty
    TaskDropped {} -> mempty
    Restarted -> mempty
    WorkerHandedBack {} -> mempty
    AgentEnded {} -> mempty
    Gone {} -> mempty
    Voided {} -> mempty
    WorktreeMoved {} -> mempty
    HandedOver {} -> mempty
    SessionStarted {} -> mempty
    GapMoved {} -> mempty
    GapSourced {} -> mempty
    SpanStarted {} -> mempty
    SpanEnded {} -> mempty
    EpicMoved {} -> mempty
    TaskHead {} -> mempty
    TaskBaseChanged {} -> mempty
    Instructed {} -> mempty
    UserNeeded {} -> mempty
    UserNeededDone {} -> mempty
    StopgapSet {} -> mempty
    StopgapUnset {} -> mempty
    SliceAdded {} -> mempty
    SliceChanged {} -> mempty
    SliceDropped {} -> mempty
    SliceMoved {} -> mempty
    RequirementAdded {} -> mempty
    RequirementChanged {} -> mempty
    RequirementDropped {} -> mempty
    FedBack {} -> mempty
    ReviewerPlanted {} -> mempty
    ReviewerDropped {} -> mempty
    ReviewerMoved {} -> mempty
    ReviewGathered {} -> mempty
    CausesListed {} -> mempty
    CauseOwned {} -> mempty
    ShardPlanned {} -> mempty
    ShardDropped {} -> mempty
    FileDeferred {} -> mempty
    FileReviewed {} -> mempty
    FindingRaised {} -> mempty
    FindingTriaged {} -> mempty
    ConcernDropped {} -> mempty
    RequirementJudged {} -> mempty
    Observed _ -> mempty
    SelfResumed _ -> mempty

-- | Whether the event is what the harness saw ('Observed'): it changes nothing the run knows.
isObservation :: Event -> Bool
isObservation = \case
    Observed _ -> True
    Asked {} -> False
    ArtifactLogged {} -> False
    Noted {} -> False
    Retiered {} -> False
    Started {} -> False
    Extended {} -> False
    Gapped {} -> False
    Took {} -> False
    Stopped {} -> False
    Reopened {} -> False
    RetaggedSecurity {} -> False
    RuledOn {} -> False
    Forwarded {} -> False
    Answered {} -> False
    QuestionParked {} -> False
    Overridden {} -> False
    Refused {} -> False
    Spawning {} -> False
    Spawned {} -> False
    Resumed {} -> False
    HandedBack {} -> False
    TaskMoved {} -> False
    Held {} -> False
    ActedOn {} -> False
    TaskAdded {} -> False
    TaskChanged {} -> False
    TaskDropped {} -> False
    Restarted -> False
    WorkerHandedBack {} -> False
    AgentEnded {} -> False
    Gone {} -> False
    Voided {} -> False
    WorktreeMoved {} -> False
    HandedOver {} -> False
    SessionStarted {} -> False
    GapMoved {} -> False
    GapSourced {} -> False
    SpanStarted {} -> False
    SpanEnded {} -> False
    EpicMoved {} -> False
    TaskHead {} -> False
    TaskBaseChanged {} -> False
    Instructed {} -> False
    UserNeeded {} -> False
    UserNeededDone {} -> False
    StopgapSet {} -> False
    StopgapUnset {} -> False
    SliceAdded {} -> False
    SliceChanged {} -> False
    SliceDropped {} -> False
    SliceMoved {} -> False
    RequirementAdded {} -> False
    RequirementChanged {} -> False
    RequirementDropped {} -> False
    FedBack {} -> False
    ReviewerPlanted {} -> False
    ReviewerDropped {} -> False
    ReviewerMoved {} -> False
    ReviewGathered {} -> False
    CausesListed {} -> False
    CauseOwned {} -> False
    ShardPlanned {} -> False
    ShardDropped {} -> False
    FileDeferred {} -> False
    FileReviewed {} -> False
    FindingRaised {} -> False
    FindingTriaged {} -> False
    ConcernDropped {} -> False
    RequirementJudged {} -> False
    SelfResumed {} -> False

-- | What an instruction sets: the run's goal, its scope, a rule to keep, or a permission.
data InstructionKind
    = GoalInstruction
    | ScopeInstruction
    | RuleInstruction
    | PermissionInstruction
    deriving stock (Bounded, Enum, Eq, Show)

{- | What the user must do by hand, the tasks it holds up, by their
breakdowns, and where to do it, if a URL says.
-}
data Need = Need {text :: NonBlank, blocks :: Set TaskRef, url :: Maybe Uri}
    deriving stock (Eq, Show)

-- | The artifacts these lines log, each with its seq.
artifactsOf :: (Foldable t) => t Envelope -> [(Natural, Artifact)]
artifactsOf logged =
    [ (e.seq, artifact)
    | e <- toList logged
    , ArtifactLogged artifact _ _ _ _ <- [e.event]
    ]

-- | Where these lines leave the run: the worktree and repo it last moved to, else its start's.
placeOf :: (Foldable t) => Start -> t Envelope -> (AbsPath, Maybe Repo)
placeOf start logged =
    fromMaybe
        (start.worktree, start.repo)
        ( listToMaybe
            ( reverse
                [(top, repo) | line <- toList logged, WorktreeMoved top repo <- [line.event]]
            )
        )

-- | The spans these lines start, each with its id.
spansOf :: (Foldable t) => t Envelope -> [(SpanId, SpanStart)]
spansOf logged =
    [(SpanId e.seq, start) | e <- toList logged, SpanStarted start <- [e.event]]
