{- | A work graph as the fold sees it: the nodes a plan lists, the "after"
edges between them, the status each node's records join to, and the
workers sent to each. A plan is a finite poset: a chain is the case of
@:>@, an antichain the case of @parallel@, and this the general one.

* The graph is a fold of its edits ('edit'): add, change, drop and depend.
  A cycle, an unknown node, a duplicate or a dropped node's id is refused,
  so the graph stays acyclic and an id is never reused: a dropped node
  leaves a tombstone.
* A node's status is a join ('record'): a last-writer-wins register per
  (node, revision), the writer's 'Stamp' deciding, so recording the same
  thing twice equals once and replay gives one status whatever the order.
* 'ready' is the nodes to send a worker to now: unstarted, idle, every
  node it waits on in the kind's enabling set (GitHub Actions' @needs@).
* 'settled' is the await's join: every live node in the kind's settled
  set.

What varies by kind (the 10x's task, "State.Run.Work.Task") is a 'Kind'
value. A kind's worker runs as a child run, whose @spawned@ names its node,
or as a span of the lead's session ('AsSpan'):

* A span node's brief has versions: a change to it once a worker was sent
  makes the next ('versionOf'), and its status is recorded at that version.
* Each worker sent is an 'Attempt' at one version, keyed (node, version,
  attempt): a spawn record while that version's attempt runs is that
  attempt, so a hook's record and the lead's are one ('sent').
* A kind caps a node's workers one of two ways ('Respawns'). Per version:
  its retries and successors are counted from its attempts' endings, capped
  per Fuel, and an ending of an older version counts toward neither, so
  workers sent to a version are at most 1 + retries + successors. Or in
  all: every worker started on the node is an attempt ('started'), one sent
  while another runs too, and the node takes none past its cap.
-}
module State.Run.Work (
    -- * Kinds
    Kind (..),
    AsSpan (..),
    Respawns (..),
    InFlight (..),
    Releases (..),
    perPlanAtMax,
    AsChildRun (..),
    Settling (..),
    Cap (..),
    Bounds (..),
    caps,
    spanCaps,

    -- * The graph
    Work (breakdown, dropped, children, atWork, notes, replaced),
    Breakdown (..),
    Replaced (..),
    ChildRun (..),
    Standing (..),
    ChildAgent (..),
    Heard (..),
    Stamp (..),
    Revision (..),
    Refusal (..),
    ChildRefusal (..),
    SpanRefusal (..),
    empty,
    asWork,

    -- * Edits
    Edit (..),
    edit,
    dropChild,
    dropSpan,
    replace,

    -- * Status
    record,
    statusOf,
    statuses,
    revisionOf,
    enabled,

    -- * Span workers
    Attempt (..),
    Life (..),
    Ending (..),
    Closed (..),
    grow,
    sent,
    started,
    closed,
    retried,
    ended,
    amended,
    halt,
    versionOf,
    attemptsOf,
    spanning,
    endingsAt,
    retriesAt,
    successorsAt,

    -- * Child workers
    spawning,
    spawned,
    resumed,
    triaged,
    weighed,
    handedBack,
    gone,
    restarted,
    release,
    idle,

    -- * Views
    nodesOf,
    lookupNode,
    namedBy,
    known,
    childrenOf,
    latestChildOf,
    lookupChild,
    running,
    runningOn,
    waiting,
    standing,
    untriaged,
    stoppedChildren,
    latest,
    reopened,
    askedBy,
    askerOf,
    settledAt,
    settled,
    unsettled,
    leave,
    unrecorded,
    ready,
    readyWhen,
    busy,
    tries,
    retryLeft,

    -- * Briefs
    briefNode,
    linesAfter,
    workDir,
    briefWorktree,
    worktreeLine,
) where

import Control.Applicative ((<|>))
import Control.Monad (foldM)
import Data.Bifunctor (first)
import Data.Either (isRight)
import Data.Foldable (toList)
import Data.Graph (SCC (..), stronglyConnComp)
import Data.List (find, genericLength)
import Data.List.NonEmpty (NonEmpty)
import Data.List.NonEmpty qualified as NonEmpty
import Data.Map.Strict (Map)
import Data.Map.Strict qualified as Map
import Data.Maybe (isJust, isNothing, listToMaybe, mapMaybe)
import Data.Set (Set)
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as Text
import Numeric.Natural (Natural)
import State.Artifact (AbsPath, absPath, absPathText)
import State.Category.Flow (AgentRole)
import State.Category.Fuel (Fuel, PerFuel (..), atFuel)
import State.Run.Ask (QId, Weight (Routine))
import State.Run.Event (
    AgentGone,
    Child (..),
    ChildTask (..),
    RunId,
    Said (..),
    Stop,
 )

{- | What one kind of work is: its nodes' shape, its statuses' meaning and
its caps. @w@ is how its worker runs ('AsSpan' or 'AsChildRun'), @i@ a
node's id, @a@ a node, @s@ a status.
-}
data Kind w i a s = Kind
    { noun :: Text
    -- ^ What one node is called: @task@.
    , workers :: Set AgentRole
    {- ^ The roles' families sent to a node: one per kind, but a slice's job
    picks its own ("State.Run.Work.Slice"'s 'State.Run.Work.Slice.roleOf').
    -}
    , runsAs :: w
    , key :: a -> i
    , after :: a -> [i]
    -- ^ The nodes it waits on: it is ready once each 'enables'.
    , buildsOn :: a -> [i]
    {- ^ The nodes it builds on without waiting on them, as on a base it
    starts from: known and in no cycle, as 'after''s are.
    -}
    , withAfter :: [i] -> a -> a
    -- ^ The node waiting on these instead.
    , childNode :: Child -> ChildTask i
    -- ^ The node a child run took, as its @spawned@ names it.
    , settles :: s -> Settling
    , finishedAs :: Settling
    {- ^ How a node settles once its worker finished, while no status is
    recorded: settled, or waiting on the lead's record.
    -}
    , enables :: s -> Bool
    -- ^ The statuses that free the nodes waiting on it.
    , releases :: Releases
    , seed :: [a]
    -- ^ The nodes every plan of the kind starts with.
    }

{- | A kind whose worker is a span of the lead's session, with the caps per
Fuel only spans have.
-}
data AsSpan = AsSpan
    { respawns :: Respawns
    , perPlan :: PerFuel Natural
    -- ^ The live nodes a plan holds at most.
    , inFlight :: InFlight
    }

-- | How many span workers a node takes.
data Respawns
    = {- | Per brief version, each counted from its workers' endings: those
      sent after one failed or was stopped, and those sent after one handed
      it over unfinished.
      -}
      PerVersion {retries :: PerFuel Natural, successors :: PerFuel Natural}
    | {- | This many workers in all, the first included, whatever the Fuel,
      the version or how each ended, a respawn on a running one too: gRPC
      A6's @maxAttempts@.
      -}
      MaxAttempts Natural
    deriving stock (Eq, Show)

-- | The live nodes a plan of spans holds at most at Max.
perPlanAtMax :: Natural
perPlanAtMax = 150

{- | How many of a span kind's nodes the advice sends workers to at once,
whatever the Fuel. A worker spawned past it by hand is still recorded.
-}
data InFlight = Unbounded | AtMost Natural
    deriving stock (Eq, Show)

{- | What frees the nodes waiting on a node: a status that 'enables', or
also its worker finished with no status, or the node dropped.
-}
data Releases = OnDone | OnDoneOrDrop
    deriving stock (Eq, Show)

-- | A cap per Fuel, named as its row in a role's Fuel rows.
data Cap = Cap {name :: Text, bounds :: Bounds, limit :: PerFuel Natural}
    deriving stock (Eq, Show)

-- | What a cap bounds, so its row says it.
data Bounds
    = -- | A count, up to the limit.
      UpTo
    | -- | A node's workers in all, the first and its respawns.
      Attempts
    deriving stock (Eq, Show)

-- | A child-run kind's caps per Fuel: its retries.
caps :: Kind AsChildRun i a s -> [Cap]
caps k = [Cap ("Retries per " <> k.noun) UpTo k.runsAs.retries]

{- | A span kind's caps per Fuel: its live nodes per plan, its workers per
node, and its nodes in flight, alike at every Fuel.
-}
spanCaps :: Kind AsSpan i a s -> [Cap]
spanCaps k =
    [Cap (Text.toTitle k.noun <> "s per plan") UpTo k.runsAs.perPlan]
        <> case k.runsAs.respawns of
            PerVersion {retries, successors} ->
                [ Cap ("Retries per " <> k.noun) UpTo retries
                , Cap ("Successors per " <> k.noun) UpTo successors
                ]
            MaxAttempts most -> [Cap ("Attempts per " <> k.noun) Attempts (PerFuel most most most)]
        <> case k.runsAs.inFlight of
            AtMost most -> [Cap (Text.toTitle k.noun <> "s in flight") UpTo (PerFuel most most most)]
            Unbounded -> []

-- | A kind whose worker is a child run.
newtype AsChildRun = AsChildRun
    { retries :: PerFuel Natural
    -- ^ The children sent to a node after its first one stopped.
    }

-- | When a status ends the await, by what its workers do.
data Settling
    = {- | Settled whatever its workers do: set aside. A new worker clears it,
      so the await waits on that worker again.
      -}
      Aside
    | -- | Settled once no worker of it runs.
      OnceIdle
    | -- | Open: its lead still has work on it.
      Open
    | {- | Open on something outside: once its latest worker finished, none is
      sent while it holds.
      -}
      Awaited
    deriving stock (Eq, Show)

data Work i a s n = Work
    { breakdown :: Maybe (Breakdown a)
    -- ^ None before the first node.
    , dropped :: Set i
    -- ^ The tombstones: the nodes dropped, whose ids are never used again.
    , marks :: Map i (Map Revision (Mark s))
    -- ^ Each node's status at each of its revisions.
    , children :: [ChildRun]
    -- ^ Oldest first.
    , atWork :: Set i
    -- ^ The nodes with a worker at work: sent or resumed, and not handed back since.
    , versions :: Map i Revision
    -- ^ A span node's brief version once a change made it past its first.
    , spans :: Map i [Attempt]
    -- ^ Each span node's workers, oldest first.
    , notes :: n
    -- ^ The kind's own facts of the plan.
    , replaced :: [Replaced i a s n]
    -- ^ The plans a later one replaced, oldest first.
    }
    deriving stock (Eq, Show)

{- | A plan a later one replaced, as it ended: its nodes' facts, read only.
Nothing works on it, so it holds no worker at work, and no history of its
own. A node of it is never sent a worker again: a node of the same id in
the new plan is another node. Its fields are 'Work''s, so it names none:
'asWork' reads it.
-}
data Replaced i a s n
    = Replaced
        (Breakdown a)
        (Set i)
        (Map i (Map Revision (Mark s)))
        [ChildRun]
        n
    deriving stock (Eq, Show)

-- | A replaced plan as a work graph with no worker at work, so the graph's views read it.
asWork :: (Monoid n) => Replaced i a s n -> Work i a s n
asWork (Replaced listed dropped marks children notes) =
    empty {breakdown = Just listed, dropped, marks, children, notes}

{- | The plan's nodes, dropped ones too, in the order they were added, and the
seq of the event that started it: each node's events name it beside the node.
-}
data Breakdown a = Breakdown {seq :: Natural, nodes :: NonEmpty a}
    deriving stock (Eq, Show)

{- | A child run, its hand-backs, oldest first, the weightiest ruling the
lead made on its questions, and where its agent is.
-}
data ChildRun = ChildRun {child :: Child, said :: [Heard], ruled :: Weight, agent :: ChildAgent}
    deriving stock (Eq, Show)

{- | A child's agent is a subagent of the lead's session: it lives, at work
or idle after a hand-back, until that session ends or the agent itself
goes. A message reaches it only while it lives; once lost or gone, a fresh
agent rejoins the child's run.
-}
data ChildAgent = InSession | LostAtRestart | Gone AgentGone
    deriving stock (Eq, Show)

{- | A hand-back as the graph keeps it: a stop, once the lead put it as a
question of its own (@state ask --from@), is triaged. A triaged stop the lead
reopened runs again under the child's id: it is no hand-back, so the child
has said nothing since.
-}
data Heard = Heard Said | TriagedStop Stop | ReopenedFrom
    deriving stock (Eq, Show)

-- | The seq of the event that wrote a status: the later write wins.
newtype Stamp = Stamp Natural
    deriving stock (Eq, Ord, Show)

-- | A node's version: a status is recorded for one.
newtype Revision = Revision Natural
    deriving stock (Eq, Ord, Show)

{- | A span worker sent to a node, briefed at one of its versions. Its
key is (node, version, its place among that version's attempts).
-}
data Attempt = Attempt {briefed :: Revision, life :: Life}
    deriving stock (Eq, Show)

-- | Where a child run stands, by 'standing'.
data Standing
    = -- | No hand-back yet: its agent at work, or its node settled.
      Running
    | -- | No hand-back, and no worker at its unsettled node: a fresh agent resumes it.
      Orphaned
    | -- | What it said last.
      HandedBack Said
    deriving stock (Eq, Show)

-- | An attempt runs until its hand-back or its stop is recorded.
data Life
    = Runs
    | -- | Ended so, counted toward this version.
      Over Revision Ending
    deriving stock (Eq, Show)

{- | How a span worker ended. A hand-back counts toward the version it
names, a stop toward the version the worker was briefed at.
-}
data Ending
    = -- | @READY@: the version is done.
      Completed
    | -- | @FAILED@: a retry of the version may follow.
      Failed
    | -- | A context hand-back, its commit saying what remains: a successor may follow.
      HandedOver
    | -- | Stopped by the lead: a retry of the version may follow.
      Halted
    deriving stock (Eq, Show)

-- | A status written, or 'Nothing' for one cleared, by the write's stamp.
data Mark s = Mark {stamp :: Stamp, value :: Maybe s}
    deriving stock (Eq, Show)

{- | Why the plan refuses an edit or a view, whatever runs its kind's
workers: the refusals every kind meets.
-}
data Refusal i
    = -- | The plan has no such node.
      Unknown i
    | -- | A node added under an id the plan has already.
      Exists i
    | -- | The node was dropped: its id is never used again.
      Dropped i
    | -- | The edit would make these nodes build on each other in a cycle: each builds on itself.
      Cycle (NonEmpty i)
    | -- | The node was not dropped: these live nodes build on it.
      Needed i (NonEmpty i)
    deriving stock (Eq, Show)

-- | Why a kind whose worker is a child run refuses: the plan's refusals, and its children's.
data ChildRefusal i
    = ChildGraph (Refusal i)
    | -- | The node's child is still running: a second one is not spawned.
      StillRunning i RunId
    | SpawnedTwice RunId
    | -- | No child of that run was spawned: the runs of the children running.
      UnknownChild RunId [RunId]
    | -- | The child finished or stopped: it hands back nothing more.
      ChildOver RunId
    | -- | A worker works on the node already, its child run not started: one worker per node.
      AtWork i
    | -- | This child run's agent works on the node already: one worker per node.
      ChildAtWork i RunId
    | -- | The child run took no node: no worker is ever at work for it, so none goes.
      NotTasked RunId
    | -- | The child stopped and its stop is not triaged yet: no retry before it.
      StopUntriaged RunId
    | -- | The child's question is open with the user: no retry before its answer.
      AwaitsUser RunId
    | -- | A new plan while these nodes have a worker at work: it would orphan them.
      Busy (NonEmpty i)
    deriving stock (Eq, Show)

-- | Why a kind whose worker is a span of the lead's session refuses: the plan's refusals, and its spans'.
data SpanRefusal i
    = SpanGraph (Refusal i)
    | -- | The plan is not done while these nodes are not settled ('leave').
      Unsettled (NonEmpty i)
    | -- | The plan holds this many live nodes, its cap at the run's Fuel.
      Full Natural
    | -- | A span worker runs on the node: its stop is recorded first.
      Unstopped i
    | -- | The node's live version is another: its brief changed.
      NotLive i Revision
    | -- | The version is done: a change makes a new one.
      VersionDone i Revision
    | -- | The version's retries are spent at the run's Fuel.
      OutOfRetries i Revision
    | -- | The version's successors are spent at the run's Fuel.
      OutOfSuccessors i Revision
    | -- | The node took its cap of workers in all, this many, the first included.
      OutOfAttempts i Natural
    | -- | A hand-back for the version, but no worker of it was sent.
      NeverSent i Revision
    | {- | A hand-back for the version once each of its workers ended,
      of another word than theirs: theirs is recorded.
      -}
      EndedAlready i Revision
    deriving stock (Eq, Show)

empty :: (Monoid n) => Work i a s n
empty =
    Work
        { breakdown = Nothing
        , dropped = Set.empty
        , marks = Map.empty
        , children = []
        , atWork = Set.empty
        , versions = Map.empty
        , spans = Map.empty
        , notes = mempty
        , replaced = []
        }

{- | An edit of the plan. A node's id is its 'key': a change names it by the
node it becomes.
-}
data Edit i a
    = -- | A node joins, last. With no plan yet, it starts one at this seq.
      Add Natural a
    | Change a
    | -- | The node waits on these nodes from here on, and on no other.
      Depend i [i]
    deriving stock (Eq, Show)

{- | The plan edited, or the edit refused: every node it builds on is a live
node, none comes to build on itself, and a node added takes an id never
used. A change to a span node a worker was sent to makes its brief's next
version; one that changes nothing makes none. A drop is the runner's
('dropChild', 'dropSpan'): what keeps a node from leaving depends on it.
-}
edit ::
    (Ord i, Eq a) =>
    Kind w i a s -> Edit i a -> Work i a s n -> Either (Refusal i) (Work i a s n)
edit kind change work = case change of
    Add n node -> case ( lookupNode kind work (kind.key node)
                       , Set.member (kind.key node) work.dropped
                       , unknownIn node
                       ) of
        (Just _, _, _) -> Left (Exists (kind.key node))
        (Nothing, True, _) -> Left (Dropped (kind.key node))
        (Nothing, False, unknown : _) -> Left (Unknown unknown)
        (Nothing, False, []) -> Right work {breakdown = Just (appended n node)}
    Change node -> do
        found <- known kind (kind.key node) work
        rebriefed found node <$> changed node
    Depend node deps -> known kind node work >>= changed . kind.withAfter deps
  where
    unknownIn node = filter (isNothing . lookupNode kind work) (refs kind node)
    appended n node = case work.breakdown of
        Just listed -> listed {nodes = listed.nodes <> pure node}
        Nothing -> Breakdown n (pure node)
    changed node =
        let edited = withNode node
         in case (unknownIn node, cycleIn kind (nodesOf kind edited)) of
                (unknown : _, _) -> Left (Unknown unknown)
                ([], Just ring) -> Left (Cycle ring)
                ([], Nothing) -> Right edited
    withNode node =
        work
            { breakdown =
                (\listed -> listed {nodes = swap node <$> listed.nodes}) <$> work.breakdown
            }
    swap node found
        | kind.key found == kind.key node = node
        | otherwise = found
    rebriefed found node edited = case (found == node, attemptsOf work (kind.key node)) of
        (False, _ : _) ->
            edited
                { versions =
                    Map.insert (kind.key node) (next (versionOf work (kind.key node))) work.versions
                }
        (False, []) -> edited
        (True, _) -> edited
    next (Revision version) = Revision (version + 1)

{- | The child-run kind's node leaves the plan, its id never used again:
refused while a child of it runs or a worker is at work on it ('idle'), or
a live node builds on it. Dropping a dropped node holds already.
-}
dropChild ::
    (Ord i) =>
    Kind AsChildRun i a s ->
    i ->
    Work i a s n ->
    Either (ChildRefusal i) (Work i a s n)
dropChild kind node work = withdrawn ChildGraph (idle kind node work) kind node work

{- | The span kind's node leaves the plan, as 'dropChild' drops one: refused
while a span worker of it runs unstopped.
-}
dropSpan ::
    (Ord i) =>
    Kind AsSpan i a s -> i -> Work i a s n -> Either (SpanRefusal i) (Work i a s n)
dropSpan kind node work = withdrawn SpanGraph unstopped kind node work
  where
    unstopped = case spanning work node of
        True -> Left (Unstopped node)
        False -> Right ()

{- | The node dropped, or why not: @idleNow@ is the runner's refusal of a
live node's drop, met before a live node building on it is.
-}
withdrawn ::
    (Ord i) =>
    (Refusal i -> r) ->
    Either r () ->
    Kind w i a s ->
    i ->
    Work i a s n ->
    Either r (Work i a s n)
withdrawn graph idleNow kind node work =
    case (lookupNode kind work node, Set.member node work.dropped) of
        (Nothing, True) -> Right work
        (Nothing, False) -> Left (graph (Unknown node))
        (Just _, _) -> do
            idleNow
            case (kind.releases, NonEmpty.nonEmpty needing) of
                (OnDone, Just waiters) -> Left (graph (Needed node waiters))
                (OnDone, Nothing) -> Right tombstoned
                -- A drop frees the nodes waiting on it, so none keeps it.
                (OnDoneOrDrop, _) -> Right tombstoned
  where
    needing = [kind.key other | other <- nodesOf kind work, node `elem` refs kind other]
    tombstoned = work {dropped = Set.insert node work.dropped}

-- | The nodes a node builds on: those it waits on, then the others.
refs :: Kind w i a s -> a -> [i]
refs kind node = kind.after node <> kind.buildsOn node

{- | The nodes of a cycle, if any: each builds on itself through the others
(a strongly connected component, Tarjan's).
-}
cycleIn :: (Ord i) => Kind w i a s -> [a] -> Maybe (NonEmpty i)
cycleIn kind nodes =
    listToMaybe
        [ ring
        | NECyclicSCC ring <-
            stronglyConnComp
                [(kind.key node, kind.key node, refs kind node) | node <- nodes]
        ]

{- | A new plan, logged at this seq, replaces the current one: refused while
a worker is at work on it. The plan is the fold of its nodes' additions,
so the same refusals hold. The old plan joins the replaced ones with every
fact of its nodes.
-}
replace ::
    (Ord i, Eq a, Monoid n) =>
    Kind AsChildRun i a s ->
    Natural ->
    NonEmpty a ->
    Work i a s n ->
    Either (ChildRefusal i) (Work i a s n)
replace kind n nodes work = case NonEmpty.nonEmpty (map kind.key (busy kind work)) of
    Just working -> Left (Busy working)
    Nothing ->
        ( \fresh ->
            fresh {replaced = work.replaced <> foldMap (pure . replacedBy) work.breakdown}
        )
            <$> first ChildGraph (foldM (flip (edit kind)) empty (Add n <$> nodes))
  where
    replacedBy listed = Replaced listed work.dropped work.marks work.children work.notes

{- | The status recorded for the node at this revision, joined to what the
node holds there: the later stamp wins, and an equal one keeps what is
held, as one event writes one status.
-}
record :: (Ord i) => Stamp -> i -> Revision -> s -> Work i a s n -> Work i a s n
record stamp node revision status = written node revision (Mark stamp (Just status))

-- | The node's status at this revision cleared, joined as 'record' joins.
reset :: (Ord i) => Stamp -> i -> Revision -> Work i a s n -> Work i a s n
reset stamp node revision = written node revision (Mark stamp Nothing)

written :: (Ord i) => i -> Revision -> Mark s -> Work i a s n -> Work i a s n
written node revision mark work =
    work
        { marks =
            Map.insertWith
                (Map.unionWith lastWriter)
                node
                (Map.singleton revision mark)
                work.marks
        }
  where
    lastWriter new old
        | new.stamp > old.stamp = new
        | otherwise = old

{- | The node's status at its latest revision: none before one is recorded,
once it is cleared, or once its brief's version passed the status's.
-}
statusOf :: (Ord i) => Work i a s n -> i -> Maybe s
statusOf work node =
    Map.lookup node work.marks >>= Map.lookup (revisionOf work node) >>= (.value)

-- | Each live node's status, as 'statusOf' reads it: a node with none is absent.
statuses :: (Ord i) => Work i a s n -> Map i s
statuses work =
    Map.mapMaybeWithKey (\node _ -> statusOf work node) work.marks
        `Map.withoutKeys` work.dropped

{- | The node's latest revision: the latest a status was recorded at, or its
brief's version when later. 0 before any.
-}
revisionOf :: (Ord i) => Work i a s n -> i -> Revision
revisionOf work node =
    max
        (maybe (Revision 0) fst (Map.lookup node work.marks >>= Map.lookupMax))
        (Map.findWithDefault (Revision 0) node work.versions)

{- | The node frees the nodes waiting on it, as its kind 'releases' them.
Monotone for 'OnDoneOrDrop': a finished worker and a drop are never undone.
-}
enabled :: (Ord i) => Kind w i a s -> Work i a s n -> i -> Bool
enabled kind work node = case kind.releases of
    OnDone -> done
    OnDoneOrDrop -> done || finished kind work node || Set.member node work.dropped
  where
    done = maybe False kind.enables (statusOf work node)

{- | A node added as 'edit' adds it, refused past the span kind's cap of
live nodes at this Fuel. A span kind adds through it.
-}
grow ::
    (Ord i, Eq a) =>
    Kind AsSpan i a s ->
    Fuel ->
    Natural ->
    a ->
    Work i a s n ->
    Either (SpanRefusal i) (Work i a s n)
grow kind fuel n node work = do
    grown <- first SpanGraph (edit kind (Add n node) work)
    case compare (fromIntegral (length (nodesOf kind grown))) cap of
        GT -> Left (Full cap)
        EQ -> Right grown
        LT -> Right grown
  where
    cap = atFuel fuel kind.runsAs.perPlan

{- | A span worker sent to the node, briefed at this version, as the lead
records it. While an attempt at the version runs, this is that attempt: a
second record of one spawn holds. Otherwise it is the node's next attempt
('started'). An older version's attempt may still run: the lead restarts
the node at its new version.
-}
sent ::
    (Ord i) =>
    Kind AsSpan i a s ->
    Fuel ->
    i ->
    Revision ->
    Work i a s n ->
    Either (SpanRefusal i) (Work i a s n)
sent kind fuel node version work = do
    _ <- first SpanGraph (known kind node work)
    case Attempt version Runs `elem` attemptsOf work node of
        True -> Right work
        False -> started kind fuel node version work

{- | A span worker started on the node, briefed at this version: the node's
next attempt, one running or not, as each started worker is a worker of its
own. Refused for a version not live, or one closed at this Fuel ('closed').
-}
started ::
    (Ord i) =>
    Kind AsSpan i a s ->
    Fuel ->
    i ->
    Revision ->
    Work i a s n ->
    Either (SpanRefusal i) (Work i a s n)
started kind fuel node version work = do
    _ <- first SpanGraph (known kind node work)
    case (compare version (versionOf work node), closed kind fuel work node version) of
        (LT, _) -> Left (NotLive node version)
        (GT, _) -> Left (NotLive node version)
        (EQ, Just VersionCompleted) -> Left (VersionDone node version)
        (EQ, Just RetriesSpent) -> Left (OutOfRetries node version)
        (EQ, Just SuccessorsSpent) -> Left (OutOfSuccessors node version)
        (EQ, Just (AttemptsSpent most)) -> Left (OutOfAttempts node most)
        (EQ, Nothing) ->
            Right
                work
                    { spans =
                        Map.insert node (attemptsOf work node <> [Attempt version Runs]) work.spans
                    }

-- | Why a version of a span node takes no further worker at this Fuel.
data Closed
    = -- | A worker completed it: a change makes the next version.
      VersionCompleted
    | -- | Its retries are spent.
      RetriesSpent
    | -- | Its successors are spent.
      SuccessorsSpent
    | -- | The node took its cap of workers in all, this many: it failed.
      AttemptsSpent Natural
    deriving stock (Eq, Show)

{- | Why this version of the node takes no further worker at this Fuel, if
it is closed: a completed version first, then the kind's cap of workers.
-}
closed ::
    (Ord i) =>
    Kind AsSpan i a s -> Fuel -> Work i a s n -> i -> Revision -> Maybe Closed
closed kind fuel work node version =
    case (Completed `elem` endingsAt work node version, kind.runsAs.respawns) of
        (True, _) -> Just VersionCompleted
        (False, PerVersion {retries, successors}) ->
            case ( retriesAt work node version > atFuel fuel retries
                 , successorsAt work node version > atFuel fuel successors
                 ) of
                (True, _) -> Just RetriesSpent
                (False, True) -> Just SuccessorsSpent
                (False, False) -> Nothing
        (False, MaxAttempts most) ->
            case compare (genericLength (attemptsOf work node)) most of
                LT -> Nothing
                EQ -> Just (AttemptsSpent most)
                GT -> Just (AttemptsSpent most)

{- | A span worker's hand-back for this version of the node: the latest
running attempt briefed at it or before ends so, a worker steered to a
newer brief handing back for that one. A hand-back again, with no attempt
running, holds. Refused for a version past the live one, for one no
worker was sent to, and for one whose workers all ended on other words.

Two hand-backs alike for one version with no spawn recorded between are
one: a missed spawn hook makes a real second hand-back look like the first.
-}
ended ::
    (Ord i) =>
    Kind AsSpan i a s ->
    i ->
    Revision ->
    Ending ->
    Work i a s n ->
    Either (SpanRefusal i) (Work i a s n)
ended kind node version ending work = do
    _ <- first SpanGraph (known kind node work)
    case ( version > versionOf work node
         , closing (\attempt -> attempt.briefed <= version) (Over version ending) tried
         , ending `elem` endingsAt work node version
         ) of
        (True, _, _) -> Left (NotLive node version)
        (False, Just over, _) -> Right work {spans = Map.insert node over work.spans}
        (False, Nothing, True) -> Right work
        (False, Nothing, False)
            | null (endingsAt work node version) -> Left (NeverSent node version)
            | otherwise -> Left (EndedAlready node version)
  where
    tried = attemptsOf work node

{- | A real hand-back replaced the hand-back-less end of the node's last
attempt, which failed it: that attempt ends so instead, counted toward the
same version. Any other last attempt holds: a retry sent since runs, or
ended, by its own worker.
-}
amended :: (Ord i) => i -> Ending -> Work i a s n -> Work i a s n
amended node ending work = work {spans = Map.adjust amend node work.spans}
  where
    amend attempts = case reverse attempts of
        Attempt briefed (Over counted Failed) : older ->
            reverse older <> [Attempt briefed (Over counted ending)]
        Attempt _ (Over _ Completed) : _ -> attempts
        Attempt _ (Over _ HandedOver) : _ -> attempts
        Attempt _ (Over _ Halted) : _ -> attempts
        Attempt _ Runs : _ -> attempts
        [] -> attempts

{- | The lead stopped the node's span workers: each attempt running ends
'Halted' at the version it was briefed at. With none running it holds.
-}
halt ::
    (Ord i) =>
    Kind AsSpan i a s -> i -> Work i a s n -> Either (Refusal i) (Work i a s n)
halt kind node work = case (lookupNode kind work node, Set.member node work.dropped) of
    (Nothing, False) -> Left (Unknown node)
    (Nothing, True) -> Right halted
    (Just _, _) -> Right halted
  where
    halted = work {spans = Map.adjust (map halting) node work.spans}

-- | The attempt stopped, if it runs: it ends 'Halted' at the version it was briefed at.
halting :: Attempt -> Attempt
halting attempt = case attempt.life of
    Runs -> attempt {life = Over attempt.briefed Halted}
    Over _ _ -> attempt

{- | The attempts with the latest running one that matches ended so, or
'Nothing' when none runs that matches.
-}
closing :: (Attempt -> Bool) -> Life -> [Attempt] -> Maybe [Attempt]
closing matches life = fmap reverse . go . reverse
  where
    go = \case
        [] -> Nothing
        attempt : older -> case (attempt.life, matches attempt) of
            (Runs, True) -> Just (attempt {life} : older)
            (Runs, False) -> (attempt :) <$> go older
            (Over _ _, _) -> (attempt :) <$> go older

-- | The node's brief version: 1 until a change made a later one.
versionOf :: (Ord i) => Work i a s n -> i -> Revision
versionOf work node = max (Revision 1) (revisionOf work node)

-- | The span workers sent to the node, oldest first.
attemptsOf :: (Ord i) => Work i a s n -> i -> [Attempt]
attemptsOf work node = Map.findWithDefault [] node work.spans

-- | The endings counted toward this version of the node, oldest first.
endingsAt :: (Ord i) => Work i a s n -> i -> Revision -> [Ending]
endingsAt work node version =
    [ ending
    | Attempt _ (Over counted ending) <- attemptsOf work node
    , counted == version
    ]

-- | The version's retries so far: its workers that failed or were stopped.
retriesAt :: (Ord i) => Work i a s n -> i -> Revision -> Natural
retriesAt work node version =
    fromIntegral (length (filter retried (endingsAt work node version)))

-- | The ending counts as a retry: the worker failed or was stopped.
retried :: Ending -> Bool
retried = \case
    Failed -> True
    Halted -> True
    Completed -> False
    HandedOver -> False

-- | The version's successors so far: its workers that handed it over unfinished.
successorsAt :: (Ord i) => Work i a s n -> i -> Revision -> Natural
successorsAt work node version =
    fromIntegral (length (filter (== HandedOver) (endingsAt work node version)))

-- | A span worker of the node runs, at any version.
spanning :: (Ord i) => Work i a s n -> i -> Bool
spanning work node = any ((== Runs) . (.life)) (attemptsOf work node)

{- | The lead sends a worker to the node: refused as 'vacant' refuses.
@asking@ is the children whose question is still open. A node set aside and
sent one runs again.
-}
spawning ::
    (Ord i) =>
    Kind AsChildRun i a s ->
    Stamp ->
    [RunId] ->
    i ->
    Work i a s n ->
    Either (ChildRefusal i) (Work i a s n)
spawning kind stamp asking node work = do
    _ <- first ChildGraph (known kind node work)
    vacant kind asking node work
    Right (takenUp kind stamp node work)

-- | The node may take a new worker: none works on it, and it is 'free'.
vacant ::
    (Ord i) =>
    Kind w i a s -> [RunId] -> i -> Work i a s n -> Either (ChildRefusal i) ()
vacant kind asking node work = case ( Set.member node work.atWork || spanning work node
                                    , runningOn kind node work
                                    ) of
    (True, Just child) -> Left (ChildAtWork node child.child.run)
    (True, Nothing) -> Left (AtWork node)
    (False, _) -> free kind asking node work

{- | The child's @init@: its node has a worker at work, sent by the lead or
not, and runs again if it was set aside. A child of no node takes none: it
runs until it finishes or stops.
-}
spawned ::
    (Ord i) =>
    Kind AsChildRun i a s ->
    Stamp ->
    [RunId] ->
    Child ->
    Work i a s n ->
    Either (ChildRefusal i) (Work i a s n)
spawned kind stamp asking child work = case kind.childNode child of
    Tasked node -> do
        _ <- first ChildGraph (known kind node work)
        new
        free kind asking node work
        Right (joining (takenUp kind stamp node work))
    Untasked -> joining work <$ new
  where
    new = case lookupChild work child.run of
        Just _ -> Left (SpawnedTwice child.run)
        Nothing -> Right ()
    joining before = before {children = before.children <> [ChildRun child [] Routine InSession]}

{- | A new child may take the node: no child of it runs on, its last child's
stop is triaged, and no question of its children is open (@asking@).
-}
free ::
    (Ord i) =>
    Kind w i a s -> [RunId] -> i -> Work i a s n -> Either (ChildRefusal i) ()
free kind asking node work = case ( runningOn kind node work
                                  , find ((== Tasked node) . kind.childNode . fst) (untriaged kind work)
                                  , askingUp
                                  ) of
    (Just other, _, _) -> Left (StillRunning node other.child.run)
    (Nothing, Just (stopped, _), _) -> Left (StopUntriaged stopped.run)
    (Nothing, Nothing, Just run) -> Left (AwaitsUser run)
    (Nothing, Nothing, Nothing) -> Right ()
  where
    askingUp = find (`elem` asking) (map (.child.run) (childrenOf kind work node))

-- | A worker takes the node up: it is at work on it, and the node runs again if it was set aside.
takenUp :: (Ord i) => Kind w i a s -> Stamp -> i -> Work i a s n -> Work i a s n
takenUp kind stamp node work = (unparked kind stamp node work) {atWork = Set.insert node work.atWork}

{- | A node set aside that a worker takes again is set aside no more: with
no status, it runs while its worker or child does. Setting it aside
settled its last child's stop, so that stop stays triaged and blocks no new
child. Any other status stays.
-}
unparked ::
    (Ord i) => Kind w i a s -> Stamp -> i -> Work i a s n -> Work i a s n
unparked kind stamp node work = case kind.settles <$> statusOf work node of
    Just Aside -> stopSettled (reset stamp node (revisionOf work node) work)
    Just OnceIdle -> work
    Just Open -> work
    Just Awaited -> work
    Nothing -> work
  where
    stopSettled after = case latestChildOf kind work node of
        Just lastChild -> triaged lastChild.child.run after
        Nothing -> after

{- | The lead resumes a child that waits on it: refused while a worker works
on its node. A node set aside and resumed runs again, as one sent a new child does.
Its agent is of this session again: the lead's message, or the fresh agent it sent.

A stopped child is reopened instead, under its id: only its node's latest
child, once the lead triaged its stop, and while a retry is left, as a new
child would take one ('retryLeft'). It then waits on the lead, which sends
an agent to rejoin it, as to a child lost at a restart.
-}
resumed ::
    (Ord i) =>
    Kind AsChildRun i a s ->
    Fuel ->
    Stamp ->
    RunId ->
    Work i a s n ->
    Either (ChildRefusal i) (Work i a s n)
resumed kind fuel stamp run work = case lookupChild work run of
    Nothing -> Left (unknownChild run work)
    Just found -> case (live found, kind.childNode found.child) of
        (True, Tasked node)
            | Set.member node work.atWork -> Left (ChildAtWork node run)
            | otherwise -> Right (rejoined (takenUp kind stamp node work))
        (True, Untasked) -> Right (rejoined work)
        (False, Tasked node) -> reopen node (reverse found.said)
        (False, Untasked) -> Left (ChildOver run)
  where
    reopen node = \case
        TriagedStop _ : _
            | ((.child.run) <$> latestChildOf kind work node) == Just run
                && retryLeft kind fuel work node ->
                Right
                    ( onChild
                        run
                        (\childRun -> childRun {said = childRun.said <> [ReopenedFrom]})
                        work
                    )
        TriagedStop _ : _ -> Left (ChildOver run)
        Heard _ : _ -> Left (ChildOver run)
        ReopenedFrom : _ -> Left (ChildOver run)
        [] -> Left (ChildOver run)
    rejoined = onChild run (\childRun -> childRun {agent = InSession})

-- | The child of this run changed so, every other as it was.
onChild :: RunId -> (ChildRun -> ChildRun) -> Work i a s n -> Work i a s n
onChild run change work =
    work
        { children =
            map
                (\childRun -> if childRun.child.run == run then change childRun else childRun)
                work.children
        }

-- | A question the lead asked from this child: after the child stopped, it triages the stop.
triaged :: RunId -> Work i a s n -> Work i a s n
triaged run work = work {children = map mark work.children}
  where
    mark childRun = case reverse childRun.said of
        Heard (Ended stop) : before
            | childRun.child.run == run ->
                childRun {said = reverse (TriagedStop stop : before)}
        _ -> childRun

-- | The lead ruled on a question of this child, at this weight.
weighed :: RunId -> Weight -> Work i a s n -> Work i a s n
weighed run weight work = work {children = map weigh work.children}
  where
    weigh childRun
        | childRun.child.run == run = childRun {ruled = max weight childRun.ruled}
        | otherwise = childRun

-- | A child's hand-back: its node has no worker at work until the lead sends one.
handedBack ::
    (Ord i) =>
    Kind AsChildRun i a s ->
    RunId ->
    Said ->
    Work i a s n ->
    Either (ChildRefusal i) (Work i a s n)
handedBack kind run said work = case lookupChild work run of
    Nothing -> Left (unknownChild run work)
    Just found
        | live found ->
            Right
                work
                    { children = map add work.children
                    , atWork = foldr Set.delete work.atWork (kind.childNode found.child)
                    }
        | otherwise -> Left (ChildOver run)
  where
    add childRun
        | childRun.child.run == run = childRun {said = childRun.said <> [Heard said]}
        | otherwise = childRun

{- | A live tasked child's agent is gone, so its node has no worker at work:
the child reads orphaned, and a fresh agent resumes it. Its run goes on,
and no try is spent. Gone again is the same: its latest cause stands.
-}
gone ::
    (Ord i) =>
    Kind AsChildRun i a s ->
    RunId ->
    AgentGone ->
    Work i a s n ->
    Either (ChildRefusal i) (Work i a s n)
gone kind run cause work = case lookupChild work run of
    Nothing -> Left (unknownChild run work)
    Just found -> case (live found, kind.childNode found.child) of
        (True, Tasked node) ->
            Right
                (release node (onChild run (\childRun -> childRun {agent = Gone cause}) work))
        (True, Untasked) -> Left (NotTasked run)
        (False, _) -> Left (ChildOver run)

-- | No child of that run was spawned: the refusal names the children running.
unknownChild :: RunId -> Work i a s n -> ChildRefusal i
unknownChild run work = UnknownChild run (map (.child.run) (running work))

{- | Every worker at work died with the lead's session: their children wait
on the lead, and each span worker, of that session, ends as if stopped.
Every child's agent died with it, idle ones too.
-}
restarted :: Work i a s n -> Work i a s n
restarted work =
    work
        { atWork = Set.empty
        , spans = Map.map (map halting) work.spans
        , children = map (\childRun -> childRun {agent = LostAtRestart}) work.children
        }

-- | The node has no worker at work: setting it aside settles even a lost child.
release :: (Ord i) => i -> Work i a s n -> Work i a s n
release node work = work {atWork = Set.delete node work.atWork}

-- | No child of the node runs and no worker is at work on it.
idle ::
    (Ord i) =>
    Kind AsChildRun i a s -> i -> Work i a s n -> Either (ChildRefusal i) ()
idle kind node work = case (runningOn kind node work, Set.member node work.atWork) of
    (Just child, _) -> Left (StillRunning node child.child.run)
    (Nothing, True) -> Left (AtWork node)
    (Nothing, False) -> Right ()

-- | The plan's live nodes, in its order: none before it.
nodesOf :: (Ord i) => Kind w i a s -> Work i a s n -> [a]
nodesOf kind work =
    [ node
    | listed <- toList work.breakdown
    , node <- toList listed.nodes
    , Set.notMember (kind.key node) work.dropped
    ]

-- | The plan's live node of this id.
lookupNode :: (Ord i) => Kind w i a s -> Work i a s n -> i -> Maybe a
lookupNode kind work node = find ((== node) . kind.key) (nodesOf kind work)

{- | The seq of the plan that names this id, dropped nodes too: the current
plan first, then the ones it replaced, oldest first. None when no plan of
the work ever named it.
-}
namedBy :: (Eq i) => Kind w i a s -> Work i a s n -> i -> Maybe Natural
namedBy kind work node =
    listToMaybe
        [ listed.seq
        | listed <- toList work.breakdown <> [old | Replaced old _ _ _ _ <- work.replaced]
        , any ((== node) . kind.key) listed.nodes
        ]

-- | The live node of this id, or why there is none.
known :: (Ord i) => Kind w i a s -> i -> Work i a s n -> Either (Refusal i) a
known kind node work = case (lookupNode kind work node, Set.member node work.dropped) of
    (Just found, _) -> Right found
    (Nothing, True) -> Left (Dropped node)
    (Nothing, False) -> Left (Unknown node)

-- | The children not yet finished or stopped, oldest first.
running :: Work i a s n -> [ChildRun]
running work = filter live work.children

-- | The node's running child, if one runs.
runningOn :: (Eq i) => Kind w i a s -> i -> Work i a s n -> Maybe ChildRun
runningOn kind node work = find ((== Tasked node) . kind.childNode . (.child)) (running work)

-- | The running children no worker is at work for: each waits on the lead.
waiting :: (Ord i) => Kind w i a s -> Work i a s n -> [ChildRun]
waiting kind work =
    [ childRun
    | childRun <- running work
    , Tasked node <- [kind.childNode childRun.child]
    , Set.notMember node work.atWork
    ]

{- | Where a child stands: what it said last, else whether a restart lost
its agent. A child that never handed back lost it when its node is
unsettled and no worker is at work for it. At a settled node it reads
'Running', since no one resumes it there.
-}
standing :: (Ord i) => Kind w i a s -> Work i a s n -> ChildRun -> Standing
standing kind work childRun = case (latest childRun, kind.childNode childRun.child) of
    (Just said, _) -> HandedBack said
    (Nothing, Tasked node)
        | Set.notMember node work.atWork && not (settledAt kind work node) ->
            Orphaned
        | otherwise -> Running
    (Nothing, Untasked) -> Running

-- | The stopped children whose stop the lead has yet to triage, oldest first: each its node's latest child.
untriaged :: (Ord i) => Kind w i a s -> Work i a s n -> [(Child, Stop)]
untriaged kind work =
    [ (childRun.child, stop)
    | (childRun, stop) <- stoppedRuns kind work
    , Heard _ : _ <- [reverse childRun.said]
    ]

-- | The stopped children, their stop triaged or not, oldest first: each its node's latest child.
stoppedChildren :: (Ord i) => Kind w i a s -> Work i a s n -> [(Child, Stop)]
stoppedChildren kind work = [(childRun.child, stop) | (childRun, stop) <- stoppedRuns kind work]

{- | The latest child of each unsettled node whose last word is a stop,
triaged or not, oldest first.
-}
stoppedRuns :: (Ord i) => Kind w i a s -> Work i a s n -> [(ChildRun, Stop)]
stoppedRuns kind work =
    [ (childRun, stop)
    | node <- nodesOf kind work
    , not (settledAt kind work (kind.key node))
    , Just childRun <- [latestChildOf kind work (kind.key node)]
    , Just (Ended stop) <- [latest childRun]
    ]

-- | A child is over once it finished or stopped; asking up or awaiting, it runs on.
live :: ChildRun -> Bool
live childRun = case latest childRun of
    Nothing -> True
    Just said -> case said of
        Finished _ _ -> False
        AsksUp _ -> True
        Awaits _ _ -> True
        Ended _ -> False

{- | What the child said last, triaged or not; 'Nothing' while it has not
handed back since it started or was reopened.
-}
latest :: ChildRun -> Maybe Said
latest childRun = case reverse childRun.said of
    Heard said : _ -> Just said
    TriagedStop stop : _ -> Just (Ended stop)
    ReopenedFrom : _ -> Nothing
    [] -> Nothing

-- | The child was reopened, and has not handed back since.
reopened :: ChildRun -> Bool
reopened childRun = case reverse childRun.said of
    ReopenedFrom : _ -> True
    Heard _ : _ -> False
    TriagedStop _ : _ -> False
    [] -> False

{- | The child whose latest hand-back asks this question up: the one its
answer goes down to, and the one resumed with it.
-}
askedBy :: Work i a s n -> QId -> Maybe ChildRun
askedBy work qid = find ((== Just (AsksUp qid)) . latest) work.children

{- | The live child that asked this question up in any hand-back: the one
its answer goes down to, even after it asked another. Only 'askedBy' resumes
it, so a child is never resumed with an answer it asked before its latest.
-}
askerOf :: Work i a s n -> QId -> Maybe ChildRun
askerOf work qid =
    find
        (\childRun -> live childRun && Heard (AsksUp qid) `elem` childRun.said)
        work.children

-- | The child of this run id.
lookupChild :: Work i a s n -> RunId -> Maybe ChildRun
lookupChild work run = find ((== run) . (.child.run)) work.children

-- | The node's children, oldest first.
childrenOf :: (Eq i) => Kind w i a s -> Work i a s n -> i -> [ChildRun]
childrenOf kind work node =
    [ childRun
    | childRun <- work.children
    , kind.childNode childRun.child == Tasked node
    ]

-- | The node's latest child, if any child was sent to it.
latestChildOf :: (Eq i) => Kind w i a s -> Work i a s n -> i -> Maybe ChildRun
latestChildOf kind work node = listToMaybe (reverse (childrenOf kind work node))

{- | The node is settled, by its 'Settling': with no status, open until its
worker finished. A stopped child leaves it open: another child may take it,
or the lead sets it aside.
-}
settledAt :: (Ord i) => Kind w i a s -> Work i a s n -> i -> Bool
settledAt kind work node = case settlingAt kind work node of
    Just Aside -> True
    Just OnceIdle -> not (any live (childrenOf kind work node))
    Just Open -> False
    Just Awaited -> False
    Nothing -> False

{- | How the node settles: by its status, else by the kind's 'finishedAs'
once its worker finished, else not yet.
-}
settlingAt :: (Ord i) => Kind w i a s -> Work i a s n -> i -> Maybe Settling
settlingAt kind work node = case (statusOf work node, finished kind work node) of
    (Just status, _) -> Just (kind.settles status)
    (Nothing, True) -> Just kind.finishedAs
    (Nothing, False) -> Nothing

-- | The await may end: every live node is settled.
settled :: (Ord i) => Kind w i a s -> Work i a s n -> Bool
settled kind = null . unsettled kind

{- | The plan may be left: every live node is settled ('settled'). Only a
span kind's step refuses to leave: a child-run kind's fan-out awaits instead.
-}
leave :: (Ord i) => Kind w i a s -> Work i a s n -> Either (SpanRefusal i) ()
leave kind work = maybe (Right ()) (Left . Unsettled) (NonEmpty.nonEmpty (unsettled kind work))

-- | The node's latest child finished, or a span worker completed its live version.
finished :: (Ord i) => Kind w i a s -> Work i a s n -> i -> Bool
finished kind work node =
    Completed `elem` endingsAt work node (versionOf work node) || childFinished
  where
    childFinished = case latest =<< latestChildOf kind work node of
        Just (Finished _ _) -> True
        Just (AsksUp _) -> False
        Just (Awaits _ _) -> False
        Just (Ended _) -> False
        Nothing -> False

-- | The node's latest child finished and no status of it is recorded: the lead records one.
unrecorded :: (Ord i) => Kind w i a s -> Work i a s n -> i -> Bool
unrecorded kind work node = finished kind work node && isNothing (statusOf work node)

-- | The live nodes not settled, in the plan's order.
unsettled :: (Ord i) => Kind w i a s -> Work i a s n -> [i]
unsettled kind work =
    [ kind.key node
    | node <- nodesOf kind work
    , not (settledAt kind work (kind.key node))
    ]

{- | The nodes to send a worker to now, in the plan's order: unsettled, not
'Awaited' past its finished child, 'vacant', and every node it waits on
'enabled'. No cap here: a span kind's 'inFlight' trims its own sends,
and otherwise how many run at once is the lead's call, made by the edges it
draws.
-}
ready :: (Ord i) => Kind w i a s -> [RunId] -> Work i a s n -> [a]
ready kind asking work = readyWhen (enabled kind work) kind asking work

-- | 'ready', with each node it waits on freeing it when this holds of it.
readyWhen ::
    (Ord i) => (i -> Bool) -> Kind w i a s -> [RunId] -> Work i a s n -> [a]
readyWhen released kind asking work =
    [ node
    | node <- nodesOf kind work
    , let this = kind.key node
    , not (settledAt kind work this)
    , not (awaited this && finished kind work this)
    , isRight (vacant kind asking this work)
    , all released (kind.after node)
    ]
  where
    awaited this = case settlingAt kind work this of
        Just Awaited -> True
        Just Aside -> False
        Just OnceIdle -> False
        Just Open -> False
        Nothing -> False

-- | The live nodes with a worker at work, a child or a span worker running, in the plan's order.
busy :: (Ord i) => Kind w i a s -> Work i a s n -> [a]
busy kind work =
    [ node
    | node <- nodesOf kind work
    , Set.member (kind.key node) work.atWork
        || isJust (runningOn kind (kind.key node) work)
        || spanning work (kind.key node)
    ]

-- | The node's tries so far: each child spawned for it, and each reopen of one.
tries :: (Eq i) => Kind w i a s -> Work i a s n -> i -> Int
tries kind work node =
    sum
        [ 1 + length [() | ReopenedFrom <- childRun.said]
        | childRun <- childrenOf kind work node
        ]

{- | The node may take another child after a stop: its first child's stop
gets the kind's retries at this Fuel; past them the lead asks, re-plans or
sets it aside.
-}
retryLeft ::
    (Eq i) => Kind AsChildRun i a s -> Fuel -> Work i a s n -> i -> Bool
retryLeft kind fuel work node =
    toInteger (tries kind work node) <= toInteger (atFuel fuel kind.runsAs.retries)

{- | The node a worker of this family works, by its brief's first line that
opens with the prefix and names one: only the kind's workers' families work
one, so another role's prompt quoting the line names none. Which of them
a node takes is the caller's to check, with the node in hand.
-}
briefNode ::
    Kind w i a s -> Text -> (Text -> Maybe i) -> AgentRole -> Text -> Maybe i
briefNode kind prefix parse family brief
    | Set.member family kind.workers =
        listToMaybe (mapMaybe parse (linesAfter prefix brief))
    | otherwise = Nothing

-- | What follows the prefix on each line that opens with it, stripped.
linesAfter :: Text -> Text -> [Text]
linesAfter prefix text =
    [ Text.strip rest
    | line <- Text.lines text
    , Just rest <- [Text.stripPrefix prefix (Text.strip line)]
    ]

{- | The directory a worker works in, the first that names one: its slice's
worktree as the lead cut it, the @Worktree:@ its prompt names
('briefWorktree'), else the run's own.
-}
workDir :: Maybe AbsPath -> Text -> FilePath -> FilePath
workDir sliceTree prompt runTree =
    maybe runTree absPathText (sliceTree <|> briefWorktree prompt)

{- | The first absolute path a prompt names after @Worktree:@, at a line's
start or inline, as a 10x fixer's @Fuel: Max. Worktree: <path>, use it@: the
word that follows, its quotes and trailing punctuation dropped.
-}
briefWorktree :: Text -> Maybe AbsPath
briefWorktree prompt =
    listToMaybe (mapMaybe pathAfter (drop 1 (Text.splitOn worktreeKey prompt)))
  where
    pathAfter rest = case Text.words rest of
        word : _ ->
            absPath
                (Text.unpack (Text.dropWhileEnd trailing (Text.dropWhile (== '`') word)))
        [] -> Nothing
    trailing c = c `elem` (",.;:)`" :: String)

{- | The @Worktree:@ line a brief names its worker's directory by, which
'briefWorktree' reads back. Skipped edge: that parser takes the first word
and drops trailing punctuation, so a path with a space or ending in @,.;:)@
or a backtick does not round-trip; lead-cut worktrees have neither.
-}
worktreeLine :: AbsPath -> Text
worktreeLine path = worktreeKey <> " " <> Text.pack (absPathText path)

-- | The key a prompt names its worker's directory by.
worktreeKey :: Text
worktreeKey = "Worktree:"
