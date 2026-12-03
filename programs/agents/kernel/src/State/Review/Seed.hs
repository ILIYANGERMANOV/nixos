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
    factSwitches,
    factsBy,
    GroupCount (..),
    lockedReviewers,
    lockedNames,
) where

import Data.Text (Text)
import Data.Text qualified as Text
import Numeric.Natural (Natural)
import State.Category.Fuel (Fuel (..))
import State.Review.Reviewer (Depth (..), LockedReviewer (..), lockedText)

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

-- | The switch of each fact, as @tier.done@ and @state reviewers@ take them.
factSwitches :: [Text]
factSwitches = map switchText [minBound .. maxBound]

-- | The facts whose switches are on, each by its name in 'factSwitches'.
factsBy :: (Text -> Bool) -> DiffFacts
factsBy on =
    DiffFacts
        { changesModel = switched ChangesModel
        , changesTests = switched ChangesTests
        , sweepHit = switched SweepHit
        , trivial = switched Trivial
        }
  where
    switched = on . switchText

-- | A fact's switch: one per field of 'DiffFacts'.
data Switch = ChangesModel | ChangesTests | SweepHit | Trivial
    deriving stock (Enum, Bounded)

switchText :: Switch -> Text
switchText = \case
    ChangesModel -> "changes-model"
    ChangesTests -> "changes-tests"
    SweepHit -> "sweep-hit"
    Trivial -> "trivial"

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

-- | The locked reviewers named for the lead: none means it sweeps the diff alone.
lockedNames :: [LockedReviewer] -> Text
lockedNames = \case
    [] -> "none - you sweep the diff alone"
    locked -> Text.intercalate ", " (map lockedText locked)
