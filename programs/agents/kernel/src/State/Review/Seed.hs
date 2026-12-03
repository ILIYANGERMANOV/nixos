{- | The rule that seeds a review run's locked reviewers: from the run's
Fuel, the tier and the diff's facts the review-lead records at @tier@, and
how many requirement groups it draws. The one place it lives:
pragmatic-review reads the set off the run, never this rule.
-}
module State.Review.Seed (
    Tier (..),
    tierText,
    DiffFacts (..),
    Tiered (..),
    noFacts,
    GroupCount (..),
    lockedReviewers,
) where

import Data.Text (Text)
import Numeric.Natural (Natural)
import State.Category.Fuel (Fuel (..))
import State.Review.Reviewer (Depth (..), LockedReviewer (..))

-- | How much a diff risks, as the review-lead judges it.
data Tier = DocsOnly | Code | Sensitive
    deriving stock (Eq, Show, Enum, Bounded)

-- | As @state record tier.done@ takes it.
tierText :: Tier -> Text
tierText = \case
    DocsOnly -> "docs-only"
    Code -> "code"
    Sensitive -> "sensitive"

{- | What the review-lead read in the diff, each a fact it judges and the
kernel cannot: the diff changes the data model; it changes tests, or a
mutant survived; the docs-only sweep hit; it is trivial, as Low's sweep
judges.
-}
data DiffFacts = DiffFacts
    { changesModel :: Bool
    , changesTests :: Bool
    , sweepHit :: Bool
    , trivial :: Bool
    }
    deriving stock (Eq, Show)

-- | A diff's tier and its facts, as the review-lead records them at @tier@.
data Tiered = Tiered {tier :: Tier, facts :: DiffFacts}
    deriving stock (Eq, Show)

-- | A diff with none of the facts.
noFacts :: DiffFacts
noFacts = DiffFacts False False False False

-- | How many requirement groups the review-lead drew.
newtype GroupCount = GroupCount Natural
    deriving stock (Eq, Show)

{- | The locked reviewers, one per lane, in lane order. Low on a trivial
diff seeds none, as the lead sweeps it alone, but a sensitive diff is never
trivial. Low otherwise reviews as Balanced. Balanced's regressions reviewer
runs only with no requirement group: the first group's reviewer carries it.
-}
lockedReviewers :: Fuel -> Tier -> DiffFacts -> GroupCount -> [LockedReviewer]
lockedReviewers fuel tier facts (GroupCount groups) = case fuel of
    Low -> case (tier, facts.trivial) of
        (DocsOnly, True) -> []
        (Code, True) -> []
        (Sensitive, _) -> balanced
        (_, False) -> balanced
    Balanced -> balanced
    Max -> case tier of
        DocsOnly -> swept <> [HouseRules]
        Code -> everyLane
        Sensitive -> everyLane
  where
    balanced = case tier of
        DocsOnly -> swept <> [HouseRules | facts.changesModel]
        Code -> codeRow
        Sensitive -> codeRow
    codeRow =
        [Blockers depth]
            <> [Regressions | groups == 0]
            <> [HouseRules | facts.changesModel]
            <> [Tests | facts.changesTests]
    everyLane = [Blockers depth, Regressions, HouseRules, Tests]
    swept = [Blockers Standard | facts.sweepHit]
    depth = case tier of
        Sensitive -> Deep
        Code -> Standard
        DocsOnly -> Standard
