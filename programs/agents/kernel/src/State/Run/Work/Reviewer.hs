{- | A review run's reviewers as a kind of work ("State.Run.Work"): a
reviewer per node, each a span of the lead's session, none waiting on
another.

A reviewer moves Planned, Running, Done, read off its workers alone: no
status is recorded. Done once a worker completed its live version, it is
then settled.

The kernel's rule plants the locked reviewers, one per lane, and the
lead's requirement groups one reviewer each. A locked reviewer is never
dropped. A regroup drops the live group reviewers and plants one per new
group, numbered past every group the plan ever had, so no id comes back.
-}
module State.Run.Work.Reviewer (
    ReviewerWork,
    kind,
    Refusal (..),
    planted,
    dropped,
    seeding,
    regrouped,
    briefPrefix,
    briefLine,
    briefReviewer,
    sent,
    ended,
    sendable,
    Lifecycle (..),
    lifecycle,
    reviewerLine,
) where

import Data.Bifunctor (first)
import Data.List.NonEmpty (NonEmpty)
import Data.Maybe (isNothing, listToMaybe)
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Void (Void, absurd)
import Numeric.Natural (Natural)
import State.Category.Flow (AgentRole (..))
import State.Category.Fuel (Fuel, PerFuel (..))
import State.Requirement.Id (RequirementId)
import State.Review.Reviewer (
    LockedReviewer,
    Reviewer (..),
    ReviewerId (..),
    laneOf,
    originText,
    parseReviewerId,
    reviewerId,
    reviewerIdText,
 )
import State.Run.Event (
    ChildTask (..),
    Event (ReviewerDropped, ReviewerPlanted),
    SpanEnding (..),
    TokenWord (..),
 )
import State.Run.Work (
    AsSpan (..),
    Attempt (..),
    Ending (..),
    Kind (..),
    Life (..),
    Settling (..),
    SpanRefusal,
    Work,
 )
import State.Run.Work qualified as Work

-- | No status is recorded of a reviewer: its lifecycle is its workers'.
type ReviewerWork = Work ReviewerId Reviewer Void ()

{- | A reviewer per node, as a span. Its caps by Fuel: live reviewers per
plan, the four locked lanes and the requirement-groups cap (1, 4, all),
Max's "all" as the slices' Max; retries and successors of a version.
-}
kind :: Kind AsSpan ReviewerId Reviewer Void
kind =
    Kind
        { noun = "reviewer"
        , worker = AgentRole "reviewer"
        , runsAs =
            AsSpan
                { successors = PerFuel {low = 1, balanced = 2, max = 3}
                , perPlan = PerFuel {low = 5, balanced = 8, max = 100}
                }
        , key = reviewerId
        , after = const []
        , buildsOn = const []
        , withAfter = const id
        , -- A span is no child run: no child takes a reviewer.
          childNode = const Untasked
        , settles = absurd
        , finishedAs = OnceIdle
        , enables = absurd
        , seed = []
        , retries = PerFuel {low = 1, balanced = 1, max = 2}
        }

-- | Why a reviewer's event is refused.
data Refusal
    = -- | A locked reviewer's id: the kernel's rule seeded it, so it is never dropped.
      KeptLocked ReviewerId
    | SpanRefused (SpanRefusal ReviewerId)
    deriving stock (Eq, Show)

{- | A reviewer planted at seq @n@ joins the plan, last: refused under an id
the plan has or had, or past the plan's cap at this Fuel.
-}
planted ::
    Fuel -> Natural -> Reviewer -> ReviewerWork -> Either Refusal ReviewerWork
planted fuel n reviewer = first SpanRefused . Work.grow kind fuel n reviewer

{- | A group's reviewer leaves the plan, its id never used again: refused
for a locked reviewer's id, or while its worker runs unstopped.
-}
dropped :: ReviewerId -> ReviewerWork -> Either Refusal ReviewerWork
dropped reviewer work = case reviewer of
    LaneId _ -> Left (KeptLocked reviewer)
    GroupId _ -> first SpanRefused (Work.dropSpan kind reviewer work)

{- | The events that plant the locked set: a reviewer for each lane the plan
lacks, a lane planted already kept as it is.
-}
seeding :: [LockedReviewer] -> ReviewerWork -> [Event]
seeding locked work =
    [ ReviewerPlanted (Locked reviewer)
    | reviewer <- locked
    , Set.notMember (LaneId (laneOf reviewer)) held
    ]
  where
    held = Set.fromList (map reviewerId (Work.nodesOf kind work))

{- | The events that regroup the plan: each live group reviewer dropped,
then one planted per group, numbered past every group the plan ever had.
The locked reviewers stay.
-}
regrouped :: [NonEmpty RequirementId] -> ReviewerWork -> [Event]
regrouped groups work =
    [ReviewerDropped (GroupId n) | Grouped n _ <- Work.nodesOf kind work]
        <> zipWith (\n group -> ReviewerPlanted (Grouped n group)) [next ..] groups
  where
    next = 1 + maximum (0 : [n | GroupId n <- Set.toList (Set.union live work.dropped)])
    live = Set.fromList (map reviewerId (Work.nodesOf kind work))

{- | The line a reviewer's brief opens with, naming the reviewer it works:
the spawn hook reads it back ('briefReviewer').
-}
briefLine :: ReviewerId -> Text
briefLine reviewer = briefPrefix <> " " <> reviewerIdText reviewer

briefPrefix :: Text
briefPrefix = "Reviewer:"

{- | The reviewer a worker of this role works, by its first @Reviewer: <id>@
line ('briefLine'): only the kind's worker works one.
-}
briefReviewer :: AgentRole -> Text -> Maybe ReviewerId
briefReviewer role brief
    | role == kind.worker =
        listToMaybe
            [ reviewer
            | line <- Text.lines brief
            , Just rest <- [Text.stripPrefix briefPrefix (Text.strip line)]
            , Just reviewer <- [parseReviewerId (Text.strip rest)]
            ]
    | otherwise = Nothing

{- | A worker's span started on the reviewer its brief names: its next
attempt, refused once its retries or successors are spent. A brief naming
no reviewer of the plan moves none: a review-lead working as another
run's worker spawns reviewers the run never planted.
-}
sent :: Fuel -> ReviewerId -> ReviewerWork -> Either Refusal ReviewerWork
sent fuel reviewer work = case Work.lookupNode kind work reviewer of
    Just _ ->
        first
            SpanRefused
            (Work.sent kind fuel reviewer (Work.versionOf work reviewer) work)
    Nothing -> Right work

{- | A reviewer's worker's span ended: @READY@ does the reviewer, @FAILED@
or @BLOCKED@ or no hand-back fails it, so a retry may follow, and a
question or an @AWAIT@ hands it over. A reviewer the plan no longer holds
moves none.
-}
ended :: ReviewerId -> SpanEnding -> ReviewerWork -> Either Refusal ReviewerWork
ended reviewer ending work = case Work.lookupNode kind work reviewer of
    Just _ ->
        first
            SpanRefused
            (Work.ended kind reviewer (Work.versionOf work reviewer) (endingOf ending) work)
    Nothing -> Right work
  where
    endingOf = \case
        WithHandback ReadyWord _ -> Completed
        WithHandback FailedWord _ -> Failed
        WithHandback BlockedWord _ -> Failed
        WithHandback NeedsDecisionWord _ -> HandedOver
        WithHandback AwaitWord _ -> HandedOver
        NoHandback -> Failed

{- | The reviewers to send a worker to now, in the plan's order: none of
its workers runs, none completed it, and its retries and successors are
not spent at this Fuel.
-}
sendable :: Fuel -> ReviewerWork -> [Reviewer]
sendable fuel work =
    [ reviewer
    | reviewer <- Work.ready kind [] work
    , let this = reviewerId reviewer
    , isNothing (Work.closed kind fuel work this (Work.versionOf work this))
    ]

-- | Where a reviewer stands, in order.
data Lifecycle
    = -- | No worker of its live version runs or completed it.
      Planned
    | -- | A worker of it runs.
      Running
    | -- | A worker completed its live version.
      Done
    deriving stock (Eq, Ord, Show, Enum, Bounded)

lifecycle :: ReviewerWork -> ReviewerId -> Lifecycle
lifecycle work reviewer =
    case ( Completed `elem` Work.endingsAt work reviewer (Work.versionOf work reviewer)
         , any ((== Runs) . (.life)) (Work.attemptsOf work reviewer)
         ) of
        (True, _) -> Done
        (False, True) -> Running
        (False, False) -> Planned

-- | A reviewer as @state show@ and @state tasks@ list it: @blockers (locked, deep): planned@.
reviewerLine :: ReviewerWork -> Reviewer -> Text
reviewerLine work reviewer =
    reviewerIdText (reviewerId reviewer)
        <> " ("
        <> originText reviewer
        <> "): "
        <> lifecycleText (lifecycle work (reviewerId reviewer))

lifecycleText :: Lifecycle -> Text
lifecycleText = \case
    Planned -> "planned"
    Running -> "running"
    Done -> "done"
