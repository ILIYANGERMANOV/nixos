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
dependencies merged. A new breakdown starts a fresh fan-out, refused while
an agent is at work on the old one: the old one's tasks stay, read only, as
finished history ('Work.Replaced').

A task's status is a last-writer-wins register per (task, round): a round
starts the task's next revision. Merged is absorbing: a later move is
refused, not joined.
-}
module State.Run.Work.Task (
    TaskWork,
    Notes (..),
    Refusal (..),
    kind,
    broken,
    added,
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
import Data.List (find)
import Data.List.NonEmpty (NonEmpty)
import Data.List.NonEmpty qualified as NonEmpty
import Data.Map.Strict (Map)
import Data.Map.Strict qualified as Map
import Data.Text qualified as Text
import Numeric.Natural (Natural)
import State.Category.Flow (AgentRole (..))
import State.Category.Fuel (always)
import State.FlowName (FlowName (EngineerFlow), flowText)
import State.Run.Ask (OneLine, oneLineText)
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
    ChildRun (..),
    Edit (..),
    Kind (..),
    Revision (..),
    RunsAs (..),
    Settling (..),
    Stamp,
    Work (..),
 )
import State.Run.Work qualified as Work

type TaskWork = Work TaskId Task TaskState Notes

-- | The 10x's own facts of a breakdown, beside the graph's.
data Notes = Notes
    { held :: [(TaskId, Url)]
    -- ^ The CI wakes held, oldest first.
    , heads :: Map TaskId Sha
    -- ^ The commit each task's branch was last seen at: a task never seen is absent.
    }
    deriving stock (Eq, Show)

instance Semigroup Notes where
    one <> other = Notes (one.held <> other.held) (one.heads <> other.heads)

instance Monoid Notes where
    mempty = Notes [] Map.empty

data Refusal
    = -- | A refusal any kind of work makes.
      WorkRefused (Work.Refusal TaskId)
    | -- | The round is not over while these tasks are neither merged, kept, delivered nor parked.
      Unmerged (NonEmpty TaskId)
    | -- | Only a round on an existing PR is kept: any other PR is merged or parked.
      NotARound TaskId
    | -- | A round keeps its own PR only: this is that PR's URL.
      NotItsRound TaskId Url
    | -- | The task merged already, by this PR: it moves no more.
      TaskMerged TaskId Url
    deriving stock (Eq, Show)

{- | An engineer per task, as a child run. A task waits on its dependencies
merged, as GitHub Actions' @needs@ waits for success, and builds on its
base's task without waiting. It gets one retry at every Fuel.
-}
kind :: Kind TaskId Task TaskState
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

-- | A breakdown, logged at this seq, starts a fresh fan-out ('Work.replace').
broken :: Natural -> Tasks -> TaskWork -> Either Refusal TaskWork
broken n tasks = first WorkRefused . Work.replace kind n (tasksInOrder tasks)

{- | A task joins after the breakdown, last: its dependencies and its base's
task are tasks the fan-out has, and none names the new one, so no cycle
forms. It is spawnable as any task is. With no breakdown yet, it starts one
at its own seq, @n@.
-}
added :: Natural -> Task -> TaskWork -> Either Refusal TaskWork
added n task = first WorkRefused . Work.edit kind (Add n task)

{- | The task builds on another base from here on, and on other
dependencies when the edit sets them. Its base and dependencies may name
any task of the breakdown, later ones too, so long as no task comes to
build on itself: a cycle is refused, so the breakdown stays acyclic.
-}
rebased :: TaskId -> Base -> DepsEdit -> TaskWork -> Either Refusal TaskWork
rebased task base edit work = first WorkRefused $ do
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
    moving = do
        found <- known task work
        case (state, found.shape) of
            (Kept _, OwnPr) -> Left (NotARound task)
            (Kept kept, RoundOn roundPr)
                | kept == roundPr -> Right ()
                | otherwise -> Left (NotItsRound task roundPr)
            (Round _, _) -> first WorkRefused (Work.idle kind task work)
            (Parked _ _, _) -> Right ()
            (InCi _, _) -> Right ()
            (InReview _, _) -> Right ()
            (Merged _, _) -> Right ()
            (Delivered _, _) -> Right ()
        rounded found (Work.record stamp task revision state (working work))
    Revision current = Work.revisionOf work task
    working = case state of
        Parked _ _ -> Work.release task
        InCi _ -> id
        InReview _ -> id
        Merged _ -> id
        Kept _ -> id
        Round _ -> id
        Delivered _ -> id
    revision = case state of
        Round _ -> Revision (current + 1)
        Parked _ _ -> Revision current
        InCi _ -> Revision current
        InReview _ -> Revision current
        Merged _ -> Revision current
        Kept _ -> Revision current
        Delivered _ -> Revision current
    rounded found after = case state of
        Round url ->
            first WorkRefused (Work.edit kind (Change found {shape = RoundOn url}) after)
        Parked _ _ -> Right after
        InCi _ -> Right after
        InReview _ -> Right after
        Merged _ -> Right after
        Kept _ -> Right after
        Delivered _ -> Right after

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

-- | The round may end: every task is merged, kept, delivered or parked.
closed :: TaskWork -> Either Refusal ()
closed work = maybe (Right ()) (Left . Unmerged) (NonEmpty.nonEmpty (unmerged work))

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
known task = first WorkRefused . Work.known kind task

-- | The task of this id, by its identity: the fan-out's breakdown names it.
taskRef :: TaskWork -> TaskId -> Either Refusal TaskRef
taskRef work task = case (work.breakdown, lookupTask work task) of
    (Just listed, Just _) -> Right (TaskRef task listed.seq)
    (Just _, Nothing) -> Left (WorkRefused (Work.Unknown task))
    (Nothing, _) -> Left (WorkRefused (Work.Unknown task))

-- | The breakdown's live task of this id.
lookupTask :: TaskWork -> TaskId -> Maybe Task
lookupTask = Work.lookupNode kind

-- | The task the child of this run id took, as its @spawned@ names it: none for an untasked or unknown child.
childRef :: TaskWork -> RunId -> Maybe TaskRef
childRef work run =
    find ((== run) . (.child.run)) work.children >>= \found -> case found.child.task of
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
    , Just (Finished summary) <- [Work.latest childRun]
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
