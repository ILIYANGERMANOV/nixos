{- | A run's lifecycle as one total table: what each event does to where
the run stands ('effectOf'), and which standing it leaves ('transition').
A new standing is a few rows here, and a new event one row.

A stop freezes the run and a @reopened@ thaws it: neither changes anything
else the run knows, but a reopen leaves an await whose spans all ended
while the run was stopped.
Nothing leaves 'RunFinished'.
-}
module State.Run.Lifecycle (
    Standing (..),
    StatusCase (..),
    statusName,
    Effect (..),
    Barred (..),
    effectOf,
    transition,
) where

import Data.Text (Text)
import State.Run.Event (Event (..), Stop)

-- | Where a run stands: it goes on, it stopped, or it left its flow.
data Standing = RunActive | RunStopped Stop | RunFinished
    deriving stock (Eq, Show)

-- | A 'Standing''s case alone, with the stop dropped.
data StatusCase = ActiveCase | StoppedCase | FinishedCase
    deriving stock (Eq, Show, Enum, Bounded)

-- | As the store's @run_states.status@ and the review report spell it.
statusName :: StatusCase -> Text
statusName = \case
    ActiveCase -> "active"
    StoppedCase -> "stopped"
    FinishedCase -> "finished"

-- | What an event does to the run's standing.
data Effect
    = -- | Logged in any standing: the run's own rules decide the rest.
      Logs
    | -- | Work: only a live run takes it.
      Works
    | Stops Stop
    | -- | Takes a stopped run back to live.
      Reopens
    deriving stock (Eq, Show)

-- | An event the run's standing takes no more.
data Barred
    = -- | Nothing but a logged fact or a @reopened@ after a stop.
      AfterStop Stop
    | -- | A @reopened@ of a run that did not stop.
      NotStopped
    | -- | Nothing but a logged fact after the run left its flow.
      AfterFinish
    deriving stock (Eq, Show)

{- | One row per event, no @_@: a new event gets its row before it builds.
'Logs' holds what may land after a stop or the end: a refusal, feedback,
what the harness saw, a self-resume's step, a gap and its moves, a need's
status, a void, an answer coming down, a note and an artifact. What the
harness hooks record on their own is 'Logs' too, as they fire in any
standing: a session's start and its restart, a span's start and end, an
agent ended with no hand-back.
-}
effectOf :: Event -> Effect
effectOf = \case
    Refused _ -> Logs
    FedBack _ _ -> Logs
    Observed _ -> Logs
    SelfResumed _ -> Logs
    Gapped _ -> Logs
    GapMoved _ _ -> Logs
    GapSourced _ _ -> Logs
    UserNeededDone _ _ -> Logs
    Voided _ _ -> Logs
    Answered {} -> Logs
    Noted {} -> Logs
    ArtifactLogged {} -> Logs
    Retiered _ _ -> Logs
    SessionStarted _ -> Logs
    Restarted -> Logs
    SpanStarted _ -> Logs
    SpanEnded {} -> Logs
    AgentEnded _ -> Logs
    Stopped stop -> Stops stop
    Reopened _ -> Reopens
    Started _ -> Works
    Extended _ -> Works
    Took _ _ -> Works
    Overridden _ _ -> Works
    Asked _ _ -> Works
    RetaggedSecurity _ -> Works
    RuledOn _ _ -> Works
    Forwarded _ _ -> Works
    QuestionParked _ _ -> Works
    Spawning _ -> Works
    Spawned _ -> Works
    Resumed _ _ -> Works
    Gone _ _ -> Works
    HandedBack {} -> Works
    TaskMoved _ _ -> Works
    Held _ _ -> Works
    ActedOn _ _ -> Works
    TaskAdded _ _ -> Works
    TaskChanged _ _ -> Works
    TaskDropped _ -> Works
    WorkerHandedBack _ _ -> Works
    WorktreeMoved _ _ -> Works
    HandedOver _ -> Works
    EpicMoved _ _ -> Works
    TaskHead _ _ -> Works
    TaskBaseChanged {} -> Works
    Instructed _ _ -> Works
    UserNeeded _ -> Works
    StopgapSet {} -> Works
    StopgapUnset _ _ -> Works
    SliceAdded _ -> Works
    SliceChanged _ -> Works
    SliceDropped _ -> Works
    SliceMoved _ _ -> Works
    RequirementAdded _ _ -> Works
    RequirementChanged _ _ -> Works
    RequirementDropped _ -> Works
    ReviewerPlanted _ -> Works
    ReviewerDropped _ -> Works
    ReviewerMoved _ _ -> Works
    ReviewGathered _ _ -> Works
    CausesListed _ -> Works
    CauseOwned _ _ -> Works
    ShardPlanned _ -> Works
    ShardDropped _ -> Works
    FileDeferred _ _ -> Works
    FileReviewed {} -> Works
    FindingRaised {} -> Works
    FindingTriaged _ _ -> Works
    ConcernDropped _ _ -> Works
    RequirementJudged {} -> Works

-- | The standing an effect leaves, or why the run takes it no more.
transition :: Effect -> Standing -> Either Barred Standing
transition effect standing = case (effect, standing) of
    (Logs, RunActive) -> Right standing
    (Logs, RunStopped _) -> Right standing
    (Logs, RunFinished) -> Right standing
    (Works, RunActive) -> Right RunActive
    (Works, RunStopped stop) -> Left (AfterStop stop)
    (Works, RunFinished) -> Left AfterFinish
    (Stops stop, RunActive) -> Right (RunStopped stop)
    (Stops _, RunStopped stop) -> Left (AfterStop stop)
    (Stops _, RunFinished) -> Left AfterFinish
    (Reopens, RunActive) -> Left NotStopped
    (Reopens, RunStopped _) -> Right RunActive
    (Reopens, RunFinished) -> Left AfterFinish
