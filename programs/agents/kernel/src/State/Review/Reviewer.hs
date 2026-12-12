{- | A review run's reviewers as nodes of its work graph: each by where it
comes from. The kernel's rule seeds the locked ones, one per lane, and the
lead's requirement groups one each. A reviewer's id follows from it: its
lane's name, or @G<n>@ for group @n@.
-}
module State.Review.Reviewer (
    Reviewer (..),
    LockedReviewer (..),
    Depth (..),
    depthText,
    Lane (..),
    spawnable,
    laneText,
    laneRole,
    groupRole,
    laneOf,
    lockedText,
    ReviewerId (..),
    reviewerId,
    reviewerIdText,
    aspectText,
    ruleText,
    parseReviewerId,
    originText,
) where

import Data.Foldable (toList)
import Data.List.NonEmpty (NonEmpty)
import Data.Text (Text)
import Data.Text qualified as Text
import Numeric.Natural (Natural)
import State.Category.Flow (AgentRole (..))
import State.Category.Fuel (parseByName)
import State.Requirement.Id (RequirementId, requirementIdText)
import State.Show (parsePositive, tshow)

-- | A reviewer node: seeded by the kernel's rule, or one requirement group's.
data Reviewer
    = Locked LockedReviewer
    | -- | Group @n@ and the requirements it reviews.
      Grouped Natural (NonEmpty RequirementId)
    deriving stock (Eq, Show)

-- | A reviewer the kernel's rule seeds: it is never dropped.
data LockedReviewer
    = Blockers Depth
    | Regressions
    | HouseRules
    | DataModel
    | {- | Retired: old logs name it, so it still decodes. No seed plants it
      and its name is never reused (protobuf's "reserved").
      -}
      Scream
    | Tests
    deriving stock (Eq, Show)

-- | How deep the blockers reviewer reads, as the review-lead role names it.
data Depth = Standard | Deep
    deriving stock (Eq, Show, Enum, Bounded)

depthText :: Depth -> Text
depthText = \case
    Standard -> "standard"
    Deep -> "deep"

-- | A locked reviewer's lane: one reviewer per lane, whatever its depth.
data Lane
    = BlockersLane
    | RegressionsLane
    | HouseRulesLane
    | DataModelLane
    | -- | Retired, decode only: see 'Scream' and 'spawnable'.
      ScreamLane
    | TestsLane
    deriving stock (Eq, Ord, Show, Enum, Bounded)

{- | Whether a lane's reviewer can run in a new review: a retired lane
decodes from old logs but has no role.
-}
spawnable :: Lane -> Bool
spawnable = \case
    BlockersLane -> True
    RegressionsLane -> True
    HouseRulesLane -> True
    DataModelLane -> True
    ScreamLane -> False
    TestsLane -> True

laneText :: Lane -> Text
laneText = \case
    BlockersLane -> "blockers"
    RegressionsLane -> "regressions"
    HouseRulesLane -> "house-rules"
    DataModelLane -> "data-model"
    ScreamLane -> "scream"
    TestsLane -> "tests"

{- | The role a lane's reviewer runs as: @<lane>-reviewer@. TableSpec pins
each 'spawnable' lane's in the roles list.
-}
laneRole :: Lane -> AgentRole
laneRole lane = AgentRole (laneText lane <> "-reviewer")

-- | The role a requirement group's reviewer runs as. TableSpec pins it too.
groupRole :: AgentRole
groupRole = AgentRole "requirement-reviewer"

laneOf :: LockedReviewer -> Lane
laneOf = \case
    Blockers _ -> BlockersLane
    Regressions -> RegressionsLane
    HouseRules -> HouseRulesLane
    DataModel -> DataModelLane
    Scream -> ScreamLane
    Tests -> TestsLane

-- | A locked reviewer as the advice names it: its lane, and a deep blockers' depth.
lockedText :: LockedReviewer -> Text
lockedText = \case
    Blockers Deep -> laneText BlockersLane <> " (" <> depthText Deep <> ")"
    Blockers Standard -> laneText BlockersLane
    Regressions -> laneText RegressionsLane
    HouseRules -> laneText HouseRulesLane
    DataModel -> laneText DataModelLane
    Scream -> laneText ScreamLane
    Tests -> laneText TestsLane

-- | A reviewer's id: a locked one's lane, or a group's number.
data ReviewerId = LaneId Lane | GroupId Natural
    deriving stock (Eq, Ord, Show)

reviewerId :: Reviewer -> ReviewerId
reviewerId = \case
    Locked locked -> LaneId (laneOf locked)
    Grouped n _ -> GroupId n

-- | As the log and @state show@ spell it: @blockers@, @G2@.
reviewerIdText :: ReviewerId -> Text
reviewerIdText = \case
    LaneId lane -> laneText lane
    GroupId n -> "G" <> tshow n

{- | The aspect a reviewer checks, as the posted review and the store's
coverage name it: its id, a group's too. A group's number is this round's
alone: 'ruleText' names the aspect across rounds.
-}
aspectText :: ReviewerId -> Text
aspectText = reviewerIdText

{- | The rule a reviewer's findings break, the same in every round, as a
finding's fingerprint and a SARIF @ruleId@ name it: a lane's name, and
@requirements@ for any group, since groups are numbered anew each round.
No value holds a @/@ (SARIF 2.1.0 §3.27.5 reserves it for a sub-rule).
-}
ruleText :: ReviewerId -> Text
ruleText = \case
    LaneId lane -> laneText lane
    GroupId _ -> "requirements"

-- | A lane's name, or @G@ and a number from 1 with no leading zero: one id has one spelling.
parseReviewerId :: Text -> Maybe ReviewerId
parseReviewerId raw = case parseByName laneText raw of
    Just lane -> Just (LaneId lane)
    Nothing -> GroupId <$> (Text.stripPrefix "G" raw >>= parsePositive)

-- | Where the reviewer comes from, in words: @locked, deep@, @group of R1 R3@.
originText :: Reviewer -> Text
originText = \case
    Locked (Blockers depth) -> "locked, " <> depthText depth
    Locked Regressions -> "locked"
    Locked HouseRules -> "locked"
    Locked DataModel -> "locked"
    Locked Scream -> "locked"
    Locked Tests -> "locked"
    Grouped _ requirements ->
        "group of " <> Text.unwords (map requirementIdText (toList requirements))
