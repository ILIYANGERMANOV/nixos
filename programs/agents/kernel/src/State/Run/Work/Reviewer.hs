{- | A review run's reviewers as a kind of work ("State.Run.Work"): a
slot per node, a reviewer on a shard ("State.Review.Slot"), each a span of
the lead's session, waiting on the slots of its shard's @after@ shards.
Any finished or dropped slot frees the slots waiting on it, and so does one
whose retries or successors are spent ('sendable').

A reviewer moves Planned, Running, Done, read off its workers alone: no
status is recorded. Its workers move by their spans, or by the lead's
record when a hook missed one ('moved'); a move recorded twice holds.
Done once a worker completed its live version, it is then settled; spent,
it settles as dropped ('unsettled').

The kernel's rule plants the locked reviewers, one per lane on each shard,
and the lead's requirement groups one reviewer each, on the last shard. A
locked reviewer is never dropped. A regroup drops the live group reviewers
and plants one per new group, numbered past every group the plan ever had,
so no id comes back.
-}
module State.Run.Work.Reviewer (
    ReviewerWork,
    kind,
    roleOf,
    Refusal (..),
    planted,
    PastCap (..),
    pastCap,
    unplanned,
    dropped,
    planting,
    liveSlots,
    briefPrefix,
    briefSlot,
    sent,
    ended,
    replaced,
    moved,
    holds,
    sendable,
    unsettled,
    failed,
    Lifecycle (..),
    lifecycle,
    reviewerLine,
) where

import Data.Bifunctor (first)
import Data.Foldable (toList)
import Data.List (genericLength)
import Data.List.NonEmpty (NonEmpty)
import Data.Maybe (isJust, isNothing)
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Void (Void, absurd)
import Numeric.Natural (Natural)
import State.Category.Flow (AgentRole)
import State.Category.Fuel (Fuel, PerFuel (..), atFuel)
import State.Requirement.Id (RequirementId)
import State.Review.Reviewer (
    LockedReviewer,
    Reviewer (..),
    ReviewerId (..),
    groupRole,
    laneOf,
    laneRole,
    originText,
    reviewerId,
 )
import State.Review.Slot (
    Placed (..),
    ShardRef,
    Slot (..),
    parseSlot,
    placedSlot,
    slotText,
 )
import State.Run.Event (
    ChildTask (..),
    Event (ReviewerDropped, ReviewerPlanted),
    ReviewerMove (..),
    SpanEnding (..),
    TokenWord (..),
    Told,
    toldWord,
 )
import State.Run.Work (
    AsSpan (..),
    Closed (..),
    Edit (Add),
    Ending (..),
    InFlight (..),
    Kind (..),
    Releases (..),
    Settling (..),
    SpanRefusal (SpanGraph),
    Work (breakdown),
 )
import State.Run.Work qualified as Work
import State.Step.Fan qualified as Fan

-- | No status is recorded of a slot: its lifecycle is its workers'.
type ReviewerWork = Work Slot Placed Void ()

{- | The role a reviewer runs as: a lane's own role, or the requirement
reviewer for a group. Each is in the kind's worker's family.
-}
roleOf :: ReviewerId -> AgentRole
roleOf = \case
    LaneId lane -> laneRole lane
    GroupId _ -> groupRole

{- | A slot per node, as a span. Its caps by Fuel: live slots per plan
('pastCap'); retries and successors of a version. The advice sends at most
24 workers at once ('sendable'), whatever the Fuel.
-}
kind :: Kind AsSpan Slot Placed Void
kind =
    Kind
        { noun = "reviewer"
        , worker = Fan.reviewer
        , runsAs =
            AsSpan
                { successors = PerFuel {low = 1, balanced = 2, max = 3}
                , perPlan = PerFuel {low = 8, balanced = 24, max = 80}
                , inFlight = AtMost 24
                }
        , key = placedSlot
        , after = (.after)
        , buildsOn = const []
        , withAfter = \slots (Placed reviewer shard _) -> Placed reviewer shard slots
        , -- A span is no child run: no child takes a reviewer.
          childNode = const Untasked
        , settles = absurd
        , finishedAs = OnceIdle
        , enables = absurd
        , releases = OnDoneOrDrop
        , seed = []
        , retries = PerFuel {low = 1, balanced = 1, max = 2}
        }

-- | Why a reviewer's event is refused.
data Refusal
    = -- | A locked reviewer's slot: the kernel's rule seeded it, so it is never dropped.
      KeptLocked Slot
    | SpanRefused (SpanRefusal Slot)
    deriving stock (Eq, Show)

{- | A slot planted at seq @n@ joins the plan, last: refused under an id the
plan has or had, or waiting on a slot it lacks. No cap refuses it here:
'pastCap' is checked as the plants are recorded, so a log planted past
today's cap still replays.
-}
planted :: Natural -> Placed -> ReviewerWork -> Either Refusal ReviewerWork
planted n placed = first (SpanRefused . SpanGraph) . Work.edit kind (Add n placed)

-- | A plan of this many live slots, past its cap at the run's Fuel.
data PastCap = PastCap {slots :: Natural, cap :: Natural}
    deriving stock (Eq, Show)

{- | The plan these reviewers' events leave, past the cap of live slots at
this Fuel: checked as they are recorded, never in the fold.
-}
pastCap :: Fuel -> [Event] -> ReviewerWork -> Maybe PastCap
pastCap fuel events work = case compare slots (toInteger cap) of
    GT -> Just (PastCap (fromInteger slots) cap)
    EQ -> Nothing
    LT -> Nothing
  where
    cap = atFuel fuel kind.runsAs.perPlan
    slots =
        genericLength (Work.nodesOf kind work)
            + genericLength [() | ReviewerPlanted _ <- events]
            - genericLength [() | ReviewerDropped _ <- events]

{- | A worker's record naming this slot, refused when the plan holds
reviewers but not this slot: checked as it is recorded, since the fold
skips it ('sent'). A run with no reviewer planted refuses none: a
review-lead working as another run's worker spawns reviewers its run never
planted.
-}
unplanned :: Slot -> ReviewerWork -> Maybe Refusal
unplanned slot work = case (work.breakdown, Work.lookupNode kind work slot) of
    (Just _, Nothing) -> Just (SpanRefused (SpanGraph (Work.Unknown slot)))
    (Just _, Just _) -> Nothing
    (Nothing, _) -> Nothing

{- | A group's reviewer's slot leaves the plan, its id never used again:
refused for a locked reviewer's slot, or while its worker runs unstopped.
-}
dropped :: Slot -> ReviewerWork -> Either Refusal ReviewerWork
dropped slot work = case slot.reviewer of
    LaneId _ -> Left (KeptLocked slot)
    GroupId _ -> first SpanRefused (Work.dropSpan kind slot work)

{- | The events that plant a review's plan, its shards in dependency order
each with those it waits on ("State.Review.Log.shardOrder"): each live
group reviewer dropped, then on each shard in order a reviewer for each
locked lane it lacks there, and, on each shard no other waits on, one per
group, numbered past every group the plan ever had, so no id comes back.
Each slot waits on every slot of its shard's @after@ shards. The locked
slots planted stay.
-}
planting ::
    NonEmpty (ShardRef, [ShardRef]) ->
    [LockedReviewer] ->
    [NonEmpty RequirementId] ->
    ReviewerWork ->
    [Event]
planting shards locked groups work =
    [ReviewerDropped slot | slot@Slot {reviewer = GroupId _} <- live]
        <> [ ReviewerPlanted (Placed reviewer shard (concatMap slotsOn after))
           | (shard, after) <- toList shards
           , reviewer <- newOn shard
           ]
  where
    live = liveSlots work
    kept = [slot | slot@Slot {reviewer = LaneId _} <- live]
    newOn shard =
        [ Locked reviewer
        | reviewer <- locked
        , Slot (LaneId (laneOf reviewer)) shard `notElem` kept
        ]
            <> [ Grouped n group
               | shard `notElem` concatMap snd shards
               , (n, group) <- zip [next ..] groups
               ]
    slotsOn shard =
        [slot | slot <- kept, slot.shard == shard]
            <> map (\reviewer -> Slot (reviewerId reviewer) shard) (newOn shard)
    next =
        1
            + maximum
                (0 : [n | Slot {reviewer = GroupId n} <- live <> Set.toList work.dropped])

-- | The plan's slots no drop took, in its order, done ones too.
liveSlots :: ReviewerWork -> [Slot]
liveSlots = map placedSlot . Work.nodesOf kind

-- | The line in a reviewer's brief, @Reviewer: <slot>@, names the slot it works.
briefPrefix :: Text
briefPrefix = "Reviewer:"

-- | The slot a worker of this family works, by its first @Reviewer: <slot>@ line.
briefSlot :: AgentRole -> Text -> Maybe Slot
briefSlot = Work.briefNode kind briefPrefix parseSlot

{- | A worker's span started on the slot its brief names: its next attempt,
refused once its retries or successors are spent. A brief naming no slot of
the plan moves none: a review-lead working as another run's worker spawns
reviewers the run never planted, and an older log may hold such a span. The
record of one is refused instead ('unplanned'). A spawn the lead recorded
already holds ('moved').
-}
sent :: Fuel -> Slot -> ReviewerWork -> Either Refusal ReviewerWork
sent fuel reviewer work = case Work.lookupNode kind work reviewer of
    Just _ -> moved fuel reviewer ReviewerSent work
    Nothing -> Right work

{- | A reviewer's worker's span ended: @READY@ does the reviewer, @FAILED@
or @BLOCKED@ or no hand-back, a closing message too, fails it, so a retry
may follow, and a question or an @AWAIT@ hands it over. A reviewer the plan no longer holds
moves none, nor one no worker of runs: the lead recorded its hand-back
first.
-}
ended :: Slot -> SpanEnding -> ReviewerWork -> Either Refusal ReviewerWork
ended reviewer ending work = case (Work.lookupNode kind work reviewer, Work.spanning work reviewer) of
    (Just _, True) ->
        first
            SpanRefused
            ( Work.ended
                kind
                reviewer
                (Work.versionOf work reviewer)
                (spanEndingOf ending)
                work
            )
    (Just _, False) -> Right work
    (Nothing, _) -> Right work
  where
    spanEndingOf = \case
        WithHandback told _ -> endingOf told
        NoHandback -> Failed
        FinalMessage _ -> Failed

{- | A reviewer's worker handed back so after its span ended on a closing
message: the failure that message counted ('ended') ends as the hand-back
says, so a @READY@ does the reviewer.
-}
replaced :: Slot -> Told -> ReviewerWork -> ReviewerWork
replaced reviewer told = Work.amended reviewer (endingOf told)

{- | The lead's record of a reviewer's worker, when a hook missed it: sent,
or handed back with this token. Refused for a reviewer the plan lacks. A
move that holds already, the hook's or the lead's, leaves the work as it
is ('holds').
-}
moved ::
    Fuel ->
    Slot ->
    ReviewerMove ->
    ReviewerWork ->
    Either Refusal ReviewerWork
moved fuel reviewer move work =
    first SpanRefused $ case move of
        ReviewerSent -> Work.sent kind fuel reviewer version work
        ReviewerHandedBack told _ -> Work.ended kind reviewer version (endingOf told) work
  where
    version = Work.versionOf work reviewer

{- | The move holds already on a live reviewer, so recording it again logs
nothing. A reviewer the plan lacks holds nothing: the record is refused.
-}
holds :: Fuel -> Slot -> ReviewerMove -> ReviewerWork -> Bool
holds fuel reviewer move work = moved fuel reviewer move work == Right work

-- | A hand-back as the work graph counts it: a rejected one failed.
endingOf :: Told -> Ending
endingOf told = case toldWord told of
    ReadyWord -> Completed
    FailedWord -> Failed
    BlockedWord -> Failed
    NeedsDecisionWord -> HandedOver
    AwaitWord -> HandedOver

{- | The slots to send a worker to now, in the plan's order: none of its
workers runs, none completed it, each slot it waits on finished, dropped or
closed to workers at this Fuel, and its own retries and successors are not
spent at this Fuel. No more than the kind's 'inFlight' less the workers
running.
-}
sendable :: Fuel -> ReviewerWork -> [Placed]
sendable fuel work =
    trimmed
        [ placed
        | placed <- Work.readyWhen released kind [] work
        , isNothing (closedAt fuel work (placedSlot placed))
        ]
  where
    -- A slot no worker takes again frees its dependents, as a finished one does.
    released slot = Work.enabled kind work slot || isJust (closedAt fuel work slot)
    trimmed = case kind.runsAs.inFlight of
        Unbounded -> id
        AtMost most -> take (fromIntegral most - length (Work.busy kind work))

{- | The live slots the reviewers' await waits on, in the plan's order: those
not settled ('Work.unsettled'), less each whose retries or successors are
spent at this Fuel. A spent slot takes no worker again ('sent' refuses one),
so it settles as dropped, with no event: its files stay uncovered. A spent
slice does not settle so: it waits on the lead.
-}
unsettled :: Fuel -> ReviewerWork -> [Slot]
unsettled fuel work = filter (not . spent fuel work) (Work.unsettled kind work)

-- | The live slots whose retries or successors are spent at this Fuel, in the plan's order.
failed :: Fuel -> ReviewerWork -> [Slot]
failed fuel work = filter (spent fuel work) (liveSlots work)

-- | No worker takes the slot again, and none completed its live version.
spent :: Fuel -> ReviewerWork -> Slot -> Bool
spent fuel work slot = case closedAt fuel work slot of
    Just RetriesSpent -> True
    Just SuccessorsSpent -> True
    Just VersionCompleted -> False
    Nothing -> False

-- | Why the slot's live version takes no worker again at this Fuel, if it is closed.
closedAt :: Fuel -> ReviewerWork -> Slot -> Maybe Closed
closedAt fuel work slot = Work.closed kind fuel work slot (Work.versionOf work slot)

-- | Where a reviewer stands, in order.
data Lifecycle
    = -- | No worker of its live version runs or completed it.
      Planned
    | -- | A worker of it runs.
      Running
    | -- | A worker completed its live version.
      Done
    deriving stock (Eq, Ord, Show, Enum, Bounded)

lifecycle :: ReviewerWork -> Slot -> Lifecycle
lifecycle work reviewer =
    case ( Completed `elem` Work.endingsAt work reviewer (Work.versionOf work reviewer)
         , Work.spanning work reviewer
         ) of
        (True, _) -> Done
        (False, True) -> Running
        (False, False) -> Planned

-- | A slot as @state show@ and @state tasks@ list it: @blockers\@api (locked, deep): planned@.
reviewerLine :: ReviewerWork -> Placed -> Text
reviewerLine work placed =
    slotText (placedSlot placed)
        <> " ("
        <> originText placed.reviewer
        <> "): "
        <> lifecycleText (lifecycle work (placedSlot placed))

lifecycleText :: Lifecycle -> Text
lifecycleText = \case
    Planned -> "planned"
    Running -> "running"
    Done -> "done"
