{- | A review run's reviewers as a kind of work ("State.Run.Work"): a
reviewer per node, each a span of the lead's session, none waiting on
another.

A reviewer moves Planned, Running, Done, read off its workers alone: no
status is recorded. Its workers move by their spans, or by the lead's
record when a hook missed one ('moved'); a move recorded twice holds.
Done once a worker completed its live version, it is then settled.

The kernel's rule plants the locked reviewers, one per lane, and the
lead's requirement groups one reviewer each. A locked reviewer is never
dropped. A regroup drops the live group reviewers and plants one per new
group, numbered past every group the plan ever had, so no id comes back.
-}
module State.Run.Work.Reviewer (
    ReviewerWork,
    kind,
    roleOf,
    Refusal (..),
    planted,
    dropped,
    seeding,
    regrouped,
    briefPrefix,
    briefReviewer,
    sent,
    ended,
    replaced,
    moved,
    holds,
    sendable,
    Lifecycle (..),
    lifecycle,
    reviewerLine,
) where

import Data.Bifunctor (first)
import Data.List (genericLength)
import Data.List.NonEmpty (NonEmpty)
import Data.Maybe (isNothing)
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Void (Void, absurd)
import Numeric.Natural (Natural)
import State.Category.Flow (AgentRole)
import State.Category.Fuel (Fuel, PerFuel (..))
import State.Category.Meter (Limit (..))
import State.Requirement qualified as Requirement
import State.Requirement.Id (RequirementId)
import State.Review.Reviewer (
    Lane,
    LockedReviewer,
    Reviewer (..),
    ReviewerId (..),
    groupRole,
    laneOf,
    laneRole,
    originText,
    parseReviewerId,
    reviewerId,
    reviewerIdText,
 )
import State.Run.Event (
    ChildTask (..),
    Event (ReviewerDropped, ReviewerPlanted),
    ReviewerMove (..),
    SpanEnding (..),
    TokenWord (..),
 )
import State.Run.Work (
    AsSpan (..),
    Ending (..),
    Kind (..),
    Settling (..),
    SpanRefusal,
    Work,
 )
import State.Run.Work qualified as Work
import State.Step.Fan qualified as Fan

-- | No status is recorded of a reviewer: its lifecycle is its workers'.
type ReviewerWork = Work ReviewerId Reviewer Void ()

{- | The role a reviewer runs as: a lane's own role, or the requirement
reviewer for a group. Each is in the kind's worker's family.
-}
roleOf :: ReviewerId -> AgentRole
roleOf = \case
    LaneId lane -> laneRole lane
    GroupId _ -> groupRole

{- | A reviewer per node, as a span. Its caps by Fuel: live reviewers per
plan ('reviewersAt'); retries and successors of a version.
-}
kind :: Kind AsSpan ReviewerId Reviewer Void
kind =
    Kind
        { noun = "reviewer"
        , worker = Fan.reviewer
        , runsAs =
            AsSpan
                { successors = PerFuel {low = 1, balanced = 2, max = 3}
                , perPlan = reviewersAt <$> Requirement.requirementGroups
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

{- | The live reviewers a plan holds at a requirement-groups cap: a locked
reviewer per lane and one per group. Max's "all" is a group per
requirement, a count no cap knows ahead: its plan holds 'Work.perPlanAtMax',
as a plan of slices does at Max.
-}
reviewersAt :: Limit -> Natural
reviewersAt = \case
    UpTo groups -> genericLength [minBound .. maxBound :: Lane] + groups
    PerGroup -> Work.perPlanAtMax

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

-- | The line in a reviewer's brief, @Reviewer: <id>@, names the reviewer it works.
briefPrefix :: Text
briefPrefix = "Reviewer:"

-- | The reviewer a worker of this family works, by its first @Reviewer: <id>@ line.
briefReviewer :: AgentRole -> Text -> Maybe ReviewerId
briefReviewer = Work.briefNode kind briefPrefix parseReviewerId

{- | A worker's span started on the reviewer its brief names: its next
attempt, refused once its retries or successors are spent. A brief naming
no reviewer of the plan moves none: a review-lead working as another
run's worker spawns reviewers the run never planted. A spawn the lead
recorded already holds ('moved').
-}
sent :: Fuel -> ReviewerId -> ReviewerWork -> Either Refusal ReviewerWork
sent fuel reviewer work = case Work.lookupNode kind work reviewer of
    Just _ -> moved fuel reviewer ReviewerSent work
    Nothing -> Right work

{- | A reviewer's worker's span ended: @READY@ does the reviewer, @FAILED@
or @BLOCKED@ or no hand-back, a closing message too, fails it, so a retry
may follow, and a question or an @AWAIT@ hands it over. A reviewer the plan no longer holds
moves none, nor one no worker of runs: the lead recorded its hand-back
first.
-}
ended :: ReviewerId -> SpanEnding -> ReviewerWork -> Either Refusal ReviewerWork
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
        WithHandback word _ -> endingOf word
        NoHandback -> Failed
        FinalMessage _ -> Failed

{- | A reviewer's worker handed back with this token after its span ended
on a closing message: the failure that message counted ('ended') ends as
the hand-back says, so a @READY@ does the reviewer.
-}
replaced :: ReviewerId -> TokenWord -> ReviewerWork -> ReviewerWork
replaced reviewer word = Work.amended reviewer (endingOf word)

{- | The lead's record of a reviewer's worker, when a hook missed it: sent,
or handed back with this token. Refused for a reviewer the plan lacks. A
move that holds already, the hook's or the lead's, leaves the work as it
is ('holds').
-}
moved ::
    Fuel ->
    ReviewerId ->
    ReviewerMove ->
    ReviewerWork ->
    Either Refusal ReviewerWork
moved fuel reviewer move work =
    first SpanRefused $ case move of
        ReviewerSent -> Work.sent kind fuel reviewer version work
        ReviewerHandedBack word _ -> Work.ended kind reviewer version (endingOf word) work
  where
    version = Work.versionOf work reviewer

{- | The move holds already on a live reviewer, so recording it again logs
nothing. A reviewer the plan lacks holds nothing: the record is refused.
-}
holds :: Fuel -> ReviewerId -> ReviewerMove -> ReviewerWork -> Bool
holds fuel reviewer move work = moved fuel reviewer move work == Right work

-- | A hand-back's token as the work graph counts it.
endingOf :: TokenWord -> Ending
endingOf = \case
    ReadyWord -> Completed
    FailedWord -> Failed
    BlockedWord -> Failed
    NeedsDecisionWord -> HandedOver
    AwaitWord -> HandedOver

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
         , Work.spanning work reviewer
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
