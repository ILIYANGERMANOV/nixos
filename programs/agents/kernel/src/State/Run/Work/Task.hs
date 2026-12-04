{- | The 10x's task as a kind of work ("State.Run.Work"): the tasks of the
breakdown, the child run spawned for each, what each child said, and where
each task's PR stands. A task is settled when its latest child finished and
no PR state is recorded, or its PR is in review, merged, kept, delivered or
parked; a PR in CI is not, as a fixer may be at work on it. The fan-out
leaves its state only once every task is settled. A task has an agent at
work from the 10x's spawn or resume until its child hands back or the task
is parked, so the 10x sends one agent per task, once. A child's stop is the
10x's to triage before another child takes the task. Which tasks to spawn
next is the graph's ready set: every task free of an agent, once its
dependencies merged.

The 10x drafts the plan at its breakdown step, a task at a time, and
@breakdown.done@ closes it. The first task added there past a closed plan
starts a fresh fan-out, refused while an agent is at work on the old one:
the old one's tasks stay, read only, as finished history ('Work.Replaced').
A task added past the breakdown step joins the plan as it is.

A task's status is a last-writer-wins register per (task, round): a round
starts the task's next revision. Merged is absorbing: a later move is
refused, not joined.
-}
module State.Run.Work.Task (
    TaskWork,
    Notes (..),
    Refusal (..),
    Draft (..),
    Adding (..),
    kind,
    broken,
    added,
    addedTo,
    agreed,
    unnamed,
    changed,
    dropped,
    rebased,
    headed,
    spawning,
    spawned,
    resumed,
    handedBack,
    moved,
    holds,
    held,
    actedOn,
    closed,
    unmerged,
    ruledImportant,
    deliveredWhy,
    importantLines,
    merged,
    allParked,
    rounds,
    taskRef,
    lookupTask,
    childRef,
    childTaskId,
    childTask,
    pullRequest,
    statePr,
    saidPr,
    finishedPrs,
    mergesAwaited,
    ciAwaited,
) where

import Data.Bifunctor (first)
import Data.Foldable (toList)
import Data.List.NonEmpty (NonEmpty (..))
import Data.List.NonEmpty qualified as NonEmpty
import Data.Map.Strict (Map)
import Data.Map.Strict qualified as Map
import Data.Maybe (mapMaybe)
import Data.Text (Text)
import Data.Text qualified as Text
import Numeric.Natural (Natural)
import State.Category.Flow (AgentRole (..))
import State.Category.Fuel (always)
import State.FlowName (FlowName (EngineerFlow), flowText)
import State.Run.Ask (OneLine, Weight (..), oneLineText, rulingPrefix)
import State.Run.Event (
    Base,
    Child (..),
    ChildTask (..),
    DepsEdit (..),
    RunId,
    Said (..),
    Sha,
    Shape (..),
    Task (..),
    TaskId,
    TaskRef (TaskRef, task),
    TaskState (..),
    Tasks,
    Url (..),
    builtOn,
    tasksInOrder,
 )
import State.Run.Work (
    AsChildRun (..),
    ChildRun (..),
    Edit (..),
    Heard (..),
    Kind (..),
    Revision (..),
    Settling (..),
    Stamp,
    Work (breakdown, children, notes),
 )
import State.Run.Work qualified as Work
import State.Step.Artifact (taskIdText, urlText)

type TaskWork = Work TaskId Task TaskState Notes

-- | The 10x's own facts of a breakdown, beside the graph's.
data Notes = Notes
    { held :: [(TaskId, Url)]
    -- ^ The CI wakes held, oldest first.
    , heads :: Map TaskId Sha
    -- ^ The commit each task's branch was last seen at: a task never seen is absent.
    , draft :: Draft
    }
    deriving stock (Eq, Show)

instance Semigroup Notes where
    one <> other =
        Notes
            (one.held <> other.held)
            (one.heads <> other.heads)
            (one.draft <> other.draft)

instance Monoid Notes where
    mempty = Notes [] Map.empty Closed

{- | Whether the plan is open to the breakdown step's tasks: drafted there
until @breakdown.done@ closes it. A closed plan is in force, or none is
yet: the breakdown step's next task starts a fresh one.
-}
data Draft = Drafting | Closed
    deriving stock (Eq, Show)

-- | A draft on either side keeps the plan open.
instance Semigroup Draft where
    Drafting <> _ = Drafting
    Closed <> other = other

-- | Where the run stands at the fan-out a task is added to.
data Adding = AtBreakdown | PastBreakdown
    deriving stock (Eq, Show)

-- | What a task added joins: a plan it starts, or the plan as it is.
data Joins = StartsPlan | JoinsPlan

data Refusal
    = -- | A refusal a kind of work whose worker is a child run makes.
      WorkRefused (Work.ChildRefusal TaskId)
    | -- | The round is not over while these tasks are neither merged, kept, delivered nor parked.
      Unmerged (NonEmpty TaskId)
    | -- | Only a round on an existing PR is kept: any other PR is merged or parked.
      NotARound TaskId
    | -- | A round keeps its own PR only: this is that PR's URL.
      NotItsRound TaskId Url
    | -- | The task merged already, by this PR: it moves no more.
      TaskMerged TaskId Url
    | {- | A child of the task ruled 'Important': the user merges its PR, so
      the run records it delivered, at this PR when one is recorded.
      -}
      RuledImportant TaskId (Maybe Url)
    | -- | A @breakdown.done@ with no task added at its step: the plan would be empty.
      NoTaskAdded
    | {- | A task added under an id the breakdown logged at this seq names
      already, in this fan-out or another, replaced or dropped too.
      -}
      Taken TaskId Natural
    deriving stock (Eq, Show)

{- | An engineer per task, as a child run. A task waits on its dependencies
merged, as GitHub Actions' @needs@ waits for success, and builds on its
base's task without waiting. It gets one retry at every Fuel.
-}
kind :: Kind AsChildRun TaskId Task TaskState
kind =
    Kind
        { noun = "task"
        , worker = AgentRole (flowText EngineerFlow)
        , runsAs = AsChildRun
        , key = (.id)
        , after = (.deps)
        , buildsOn = toList . builtOn . (.base)
        , withAfter = \deps task -> task {deps}
        , childNode = childTaskId
        , settles = settling
        , finishedAs = OnceIdle
        , enables = isMerged
        , seed = []
        , retries = always 1
        }

{- | Parked settles whatever its children do. A PR in review, merged, kept
or delivered settles once no child of it runs. A PR in CI waits for the 10x
to record it green or parked, so a fixer's push still in flight keeps the
fan-out open, and a finished child's PR in CI is awaited, not built again. A
round is open until its child's READY keeps it.
-}
settling :: TaskState -> Settling
settling = \case
    Parked _ _ -> Aside
    InReview _ -> OnceIdle
    Merged _ -> OnceIdle
    Kept _ -> OnceIdle
    Delivered _ -> OnceIdle
    Round _ -> Open
    InCi _ -> Awaited

{- | Merged: a dependent starts from the base the dependency merged into. A
dependency in review, kept or parked keeps its dependents waiting; settling
still lets the fan-out leave then.
-}
isMerged :: TaskState -> Bool
isMerged = \case
    Merged _ -> True
    Kept _ -> False
    Round _ -> False
    Parked _ _ -> False
    InCi _ -> False
    InReview _ -> False
    Delivered _ -> False

{- | A legacy breakdown listing its tasks, logged at this seq: a fresh
fan-out of those tasks added in order, closed ('Work.replace').
-}
broken :: Natural -> Tasks -> TaskWork -> Either Refusal TaskWork
broken n tasks = first WorkRefused . Work.replace kind n (tasksInOrder tasks)

{- | A task added at seq @n@ joins the plan, last: its dependencies and its
base's task are tasks the plan has, and none names the new one, so no
cycle forms. It is spawnable as any task is. At the breakdown step past a
closed plan, or with none, it starts a fresh plan at @n@, drafted until
'agreed' ('Work.replace').
-}
added :: Adding -> Natural -> Task -> TaskWork -> Either Refusal TaskWork
added adding n task work = first WorkRefused $ case joins adding work of
    StartsPlan -> drafted <$> Work.replace kind n (task :| []) work
    JoinsPlan -> first Work.ChildGraph (Work.edit kind (Add n task) work)
  where
    drafted fresh = fresh {notes = fresh.notes {draft = Drafting}}

-- | The seq of the breakdown a task added at seq @n@ joins, as 'added' adds it.
addedTo :: Adding -> Natural -> TaskWork -> Natural
addedTo adding n work = case joins adding work of
    StartsPlan -> n
    JoinsPlan -> maybe n (.seq) work.breakdown

joins :: Adding -> TaskWork -> Joins
joins adding work = case (adding, work.notes.draft) of
    (AtBreakdown, Closed) -> StartsPlan
    (AtBreakdown, Drafting) -> JoinsPlan
    (PastBreakdown, _) -> JoinsPlan

-- | @breakdown.done@ closes the drafted plan: refused with no live task drafted.
agreed :: TaskWork -> Either Refusal TaskWork
agreed work = case (work.notes.draft, Work.nodesOf kind work) of
    (Drafting, _ : _) -> Right work {notes = work.notes {draft = Closed}}
    (Drafting, []) -> Left NoTaskAdded
    (Closed, _) -> Left NoTaskAdded

{- | The id is new to the run: no plan of any of these fan-outs names it,
neither a plan a later one replaced nor a dropped task. So a task event,
found by its id alone, finds one task (#527).
-}
unnamed :: [TaskWork] -> TaskId -> Either Refusal ()
unnamed fans task = case mapMaybe (\fan -> Work.namedBy kind fan task) fans of
    listed : _ -> Left (Taken task listed)
    [] -> Right ()

{- | The task of its id is this one from here on, at any step: refused for a
task the plan lacks, a dependency or base it lacks, or a cycle.
-}
changed :: Task -> TaskWork -> Either Refusal TaskWork
changed task = first (WorkRefused . Work.ChildGraph) . Work.edit kind (Change task)

{- | The task leaves the plan, its id never used again: refused while an
agent works on it or a live task builds on it.
-}
dropped :: TaskId -> TaskWork -> Either Refusal TaskWork
dropped task = first WorkRefused . Work.dropChild kind task

{- | The task builds on another base from here on, and on other
dependencies when the edit sets them. Its base and dependencies may name
any task of the breakdown, later ones too, so long as no task comes to
build on itself: a cycle is refused, so the breakdown stays acyclic.
-}
rebased :: TaskId -> Base -> DepsEdit -> TaskWork -> Either Refusal TaskWork
rebased task base edit work = first (WorkRefused . Work.ChildGraph) $ do
    found <- Work.known kind task work
    Work.edit kind (Change found {base, deps = depsAfter edit found.deps}) work

-- | A task's dependencies after the edit.
depsAfter :: DepsEdit -> [TaskId] -> [TaskId]
depsAfter = \case
    DepsKept -> id
    DepsSet deps -> const (toList deps)

-- | The commit the task's branch is at now.
headed :: TaskId -> Sha -> TaskWork -> Either Refusal TaskWork
headed task sha work =
    work {notes = work.notes {heads = Map.insert task sha work.notes.heads}}
        <$ known task work

-- | The 10x sends an engineer to the task ('Work.spawning').
spawning :: Stamp -> [RunId] -> TaskId -> TaskWork -> Either Refusal TaskWork
spawning stamp asking task = first WorkRefused . Work.spawning kind stamp asking task

-- | The child's @init@ ('Work.spawned').
spawned :: Stamp -> [RunId] -> Child -> TaskWork -> Either Refusal TaskWork
spawned stamp asking child = first WorkRefused . Work.spawned kind stamp asking child

-- | The 10x resumes a child that waits on it ('Work.resumed').
resumed :: Stamp -> RunId -> TaskWork -> Either Refusal TaskWork
resumed stamp run = first WorkRefused . Work.resumed kind stamp run

-- | A child's hand-back ('Work.handedBack').
handedBack :: RunId -> Said -> TaskWork -> Either Refusal TaskWork
handedBack run said = first WorkRefused . Work.handedBack kind run said

{- | A parked task has no agent at work: parking settles even a lost child.
Only a round's PR is kept, and only under that PR's own URL. A round makes
the task a round on its PR, at its next revision, refused while a child or
an agent works on it. A merged task stays merged: a later move, such as a
stale review's, is refused.
-}
moved :: Stamp -> TaskId -> TaskState -> TaskWork -> Either Refusal TaskWork
moved stamp task state work = case Work.statusOf work task of
    Just (Merged url) -> Left (TaskMerged task url)
    Just (Kept _) -> moving
    Just (Parked _ _) -> moving
    Just (Round _) -> moving
    Just (InReview _) -> moving
    Just (InCi _) -> moving
    Just (Delivered _) -> moving
    Nothing -> moving
  where
    moving =
        known task work >>= \found -> case state of
            Round url -> do
                first WorkRefused (Work.idle kind task work)
                first
                    (WorkRefused . Work.ChildGraph)
                    ( Work.edit
                        kind
                        (Change found {shape = RoundOn url})
                        (recordedAt (current + 1) work)
                    )
            Kept kept -> case found.shape of
                OwnPr -> Left (NotARound task)
                RoundOn roundPr
                    | kept == roundPr -> Right (recordedAt current work)
                    | otherwise -> Left (NotItsRound task roundPr)
            Parked _ _ -> Right (recordedAt current (Work.release task work))
            InCi _ -> Right (recordedAt current work)
            InReview _ -> Right (recordedAt current work)
            Merged url
                | ruledImportant work task -> Left (RuledImportant task (Just url))
                | otherwise -> Right (recordedAt current work)
            Delivered _ -> Right (recordedAt current work)
    Revision current = Work.revisionOf work task
    recordedAt revision = Work.record stamp task (Revision revision) state

{- | The task merged already, by this very move: the same merge again holds,
so a record logs nothing and voiding the merge undoes it.
-}
holds :: TaskId -> TaskState -> TaskWork -> Bool
holds task state work = merged work task && Work.statusOf work task == Just state

held :: TaskId -> Url -> TaskWork -> Either Refusal TaskWork
held task url work =
    work {notes = work.notes {held = work.notes.held <> [(task, url)]}}
        <$ known task work

-- | A wake acted on is held no more; one acted on already stays so.
actedOn :: TaskId -> Url -> TaskWork -> Either Refusal TaskWork
actedOn task url work =
    work {notes = work.notes {held = filter (/= (task, url)) work.notes.held}}
        <$ known task work

{- | The round may end: every task is merged, kept, delivered or parked. A
task left open whose child ruled 'Important' is named first: it is
delivered, never merged.
-}
closed :: TaskWork -> Either Refusal ()
closed work = case (filter (ruledImportant work) open, NonEmpty.nonEmpty open) of
    (task : _, _) -> Left (RuledImportant task (pullRequest work task))
    ([], Just tasks) -> Left (Unmerged tasks)
    ([], Nothing) -> Right ()
  where
    open = unmerged work

{- | A child of the task handed back a @READY@ carrying an 'Important'
ruling, or the lead ruled one on a child's question: the user merges the
task's PR, not the run ('deliveredWhy').
-}
ruledImportant :: TaskWork -> TaskId -> Bool
ruledImportant work task =
    Important
        `elem` [ weight
               | childRun <- Work.childrenOf kind work task
               , weight <- childRun.ruled : [w | Heard (Finished _ w) <- childRun.said]
               ]

-- | Why a task 'ruledImportant' is recorded delivered, never merged.
deliveredWhy :: Text
deliveredWhy =
    "a ruling on its work is IMPORTANT: the user merges its PR, the run delivers it"

{- | A @Ruling IMPORTANT@ line for each task 'ruledImportant', in the
breakdown's order: a run's hand-back carries them, so the run above reads
its READY as important and delivers its task too, never merging it.
-}
importantLines :: TaskWork -> [Text]
importantLines work =
    [ rulingPrefix Important
        <> "task "
        <> taskIdText task.id
        <> foldMap ((" " <>) . urlText) (pullRequest work task.id)
        <> ": "
        <> deliveredWhy
    | task <- Work.nodesOf kind work
    , ruledImportant work task.id
    ]

-- | The tasks neither merged, kept, delivered nor parked, in the breakdown's order.
unmerged :: TaskWork -> [TaskId]
unmerged work = [task.id | task <- Work.nodesOf kind work, not (over task.id)]
  where
    over task = case Work.statusOf work task of
        Just (Merged _) -> True
        Just (Kept _) -> True
        Just (Parked _ _) -> True
        Just (Delivered _) -> True
        Just (Round _) -> False
        Just (InReview _) -> False
        Just (InCi _) -> False
        Nothing -> False

-- | The task merged ('kind''s enabling status).
merged :: TaskWork -> TaskId -> Bool
merged = Work.enabled kind

-- | The breakdown has tasks and every one is parked: nothing will merge.
allParked :: TaskWork -> Bool
allParked work = not (null tasks) && all (parked . (.id)) tasks
  where
    tasks = Work.nodesOf kind work
    parked task = case Work.statusOf work task of
        Just (Parked _ _) -> True
        Just (Merged _) -> False
        Just (Kept _) -> False
        Just (Round _) -> False
        Just (InReview _) -> False
        Just (InCi _) -> False
        Just (Delivered _) -> False
        Nothing -> False

-- | The rounds asked of the task on its PR: its revision.
rounds :: TaskWork -> TaskId -> Int
rounds work task = case Work.revisionOf work task of
    Revision n -> fromIntegral n

known :: TaskId -> TaskWork -> Either Refusal Task
known task = first (WorkRefused . Work.ChildGraph) . Work.known kind task

-- | The task of this id, by its identity: the fan-out's breakdown names it.
taskRef :: TaskWork -> TaskId -> Either Refusal TaskRef
taskRef work task = case (work.breakdown, lookupTask work task) of
    (Just listed, Just _) -> Right (TaskRef task listed.seq)
    (Just _, Nothing) -> Left (WorkRefused (Work.ChildGraph (Work.Unknown task)))
    (Nothing, _) -> Left (WorkRefused (Work.ChildGraph (Work.Unknown task)))

-- | The breakdown's live task of this id.
lookupTask :: TaskWork -> TaskId -> Maybe Task
lookupTask = Work.lookupNode kind

-- | The task the child of this run id took, as its @spawned@ names it: none for an untasked or unknown child.
childRef :: TaskWork -> RunId -> Maybe TaskRef
childRef work run =
    Work.lookupChild work run >>= \found -> case found.child.task of
        Tasked ref -> Just ref
        Untasked -> Nothing

-- | What the child took, by the task's id alone.
childTaskId :: Child -> ChildTask TaskId
childTaskId child = (.task) <$> child.task

-- | The breakdown's task the child of this run id took.
childTask :: TaskWork -> RunId -> Maybe Task
childTask work run = childRef work run >>= lookupTask work . (.task)

-- | The task's PR as last recorded, if one was.
pullRequest :: TaskWork -> TaskId -> Maybe Url
pullRequest work task = Work.statusOf work task >>= statePr

-- | The PR a task state names, if it names one: a parked task's may not.
statePr :: TaskState -> Maybe Url
statePr = \case
    InCi url -> Just url
    InReview url -> Just url
    Merged url -> Just url
    Kept url -> Just url
    Round url -> Just url
    Parked _ url -> url
    Delivered url -> Just url

-- | The PR a child's READY names, when its summary opens on one.
saidPr :: OneLine -> Maybe Url
saidPr summary = case Text.words (oneLineText summary) of
    pr : _ | "https://" `Text.isPrefixOf` pr -> Just (Url pr)
    _ -> Nothing

-- | The PR each child that finished last named, oldest child first.
finishedPrs :: TaskWork -> [Url]
finishedPrs work =
    [ pr
    | childRun <- work.children
    , Just (Finished summary _) <- [Work.latest childRun]
    , Just pr <- [saidPr summary]
    ]

{- | The PRs in review or CI an unsettled task depends on, in the
breakdown's order: the fan-out waits for them to merge.
-}
mergesAwaited :: TaskWork -> [TaskId]
mergesAwaited work =
    [dep.id | dep <- tasks, opened dep.id, any (elem dep.id . (.deps)) open]
  where
    tasks = Work.nodesOf kind work
    open = [task | task <- tasks, not (Work.settledAt kind work task.id)]
    opened task = case Work.statusOf work task of
        Just (InReview _) -> True
        Just (InCi _) -> True
        Just (Merged _) -> False
        Just (Kept _) -> False
        Just (Round _) -> False
        Just (Parked _ _) -> False
        Just (Delivered _) -> False
        Nothing -> False

-- | The PRs in CI of the tasks with no agent at work, in the breakdown's order: the 10x waits for their CI.
ciAwaited :: TaskWork -> [Url]
ciAwaited work =
    [ url
    | task <- Work.nodesOf kind work
    , task.id `notElem` map (.id) (Work.busy kind work)
    , Just (InCi url) <- [Work.statusOf work task.id]
    ]
