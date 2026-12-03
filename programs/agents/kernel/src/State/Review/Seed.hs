{- | The rule that seeds a review run's locked reviewers: from the run's
Fuel, the tier and the diff's facts the review-lead records at @tier@, and
how many requirement groups it draws. The one place it lives:
pragmatic-review reads the set off the run, never this rule.
-}
module State.Review.Seed (
    Tier (..),
    Triviality (..),
    tierText,
    tierChoices,
    triviality,
    tierNamed,
    DiffFacts (..),
    Tiered (..),
    TierRefusal (..),
    tieredBy,
    noFacts,
    factSwitches,
    GroupCount (..),
    sweptAlone,
    lockedReviewers,
    lockedNames,
) where

import Data.Text (Text)
import Data.Text qualified as Text
import Numeric.Natural (Natural)
import State.Category.Fuel (Fuel (..))
import State.Review.Reviewer (Depth (..), LockedReviewer (..), lockedText)

{- | How much a diff risks, as the review-lead judges it. A sensitive diff
is never trivial, so only the others carry whether Low's sweep judged them
trivial.
-}
data Tier = DocsOnly Triviality | Code Triviality | Sensitive
    deriving stock (Eq, Show)

-- | Whether Low's sweep judged the diff trivial.
data Triviality = NotTrivial | Trivial
    deriving stock (Eq, Show, Enum, Bounded)

-- | As @state record tier.done@ takes it.
tierText :: Tier -> Text
tierText = \case
    DocsOnly _ -> "docs-only"
    Code _ -> "code"
    Sensitive -> "sensitive"

-- | Every tier's name, as a usage line offers them: @a|b|c@.
tierChoices :: Text
tierChoices = Text.intercalate "|" (map tierText (tiers NotTrivial))

-- | Every tier at this triviality; a sensitive diff is never trivial.
tiers :: Triviality -> [Tier]
tiers trivial = [DocsOnly trivial, Code trivial, Sensitive]

-- | Whether the tier is trivial: a sensitive one never is.
triviality :: Tier -> Triviality
triviality = \case
    DocsOnly trivial -> trivial
    Code trivial -> trivial
    Sensitive -> NotTrivial

{- | The tier of this name at this triviality, as a log reads it back. A
sensitive tier drops its triviality: logs from before 'TrivialSensitive'
was refused hold one, which the seed rule ignored then too.
-}
tierNamed :: Triviality -> Text -> Maybe Tier
tierNamed trivial raw = lookup raw [(tierText tier, tier) | tier <- tiers trivial]

{- | What the review-lead read in the diff, each a fact it judges and the
kernel cannot: the diff changes the data model; it changes tests, or a
mutant survived; the docs-only sweep hit.
-}
data DiffFacts = DiffFacts
    { changesModel :: Bool
    , changesTests :: Bool
    , sweepHit :: Bool
    }
    deriving stock (Eq, Show)

-- | A diff's tier and its facts, as the review-lead records them at @tier@.
data Tiered = Tiered {tier :: Tier, facts :: DiffFacts}
    deriving stock (Eq, Show)

-- | Why a tier and its switches name no 'Tiered'.
data TierRefusal
    = -- | No tier has this name.
      NoTier Text
    | -- | A sensitive diff called trivial: a sensitive diff never is.
      TrivialSensitive
    deriving stock (Eq, Show)

{- | The tier of this name and the facts whose switches are on, each by
its name in 'factSwitches': how @tier.done@ and @state reviewers@ read them.
-}
tieredBy :: (Text -> Bool) -> Text -> Either TierRefusal Tiered
tieredBy on raw = case (tierNamed trivial raw, trivial) of
    (Just Sensitive, Trivial) -> Left TrivialSensitive
    (Just tier, _) -> Right (Tiered tier facts)
    (Nothing, _) -> Left (NoTier raw)
  where
    trivial = if switched TrivialDiff then Trivial else NotTrivial
    facts =
        DiffFacts
            { changesModel = switched ChangesModel
            , changesTests = switched ChangesTests
            , sweepHit = switched SweepHit
            }
    switched = on . switchText

-- | A diff with none of the facts.
noFacts :: DiffFacts
noFacts = DiffFacts False False False

-- | The switch of each fact, as @tier.done@ and @state reviewers@ take them.
factSwitches :: [Text]
factSwitches = map switchText [minBound .. maxBound]

-- | A fact's switch: one per field of 'DiffFacts', and the tier's 'Triviality'.
data Switch = ChangesModel | ChangesTests | SweepHit | TrivialDiff
    deriving stock (Enum, Bounded)

switchText :: Switch -> Text
switchText = \case
    ChangesModel -> "changes-model"
    ChangesTests -> "changes-tests"
    SweepHit -> "sweep-hit"
    TrivialDiff -> "trivial"

-- | How many requirement groups the review-lead drew.
newtype GroupCount = GroupCount Natural
    deriving stock (Eq, Show)

{- | Low's sweep of a trivial diff: the lead judges it alone, with no
reviewer and no requirement group.
-}
sweptAlone :: Fuel -> Tier -> Bool
sweptAlone fuel tier = case fuel of
    Low -> triviality tier == Trivial
    Balanced -> False
    Max -> False

{- | The locked reviewers, one per lane, in lane order. Low on a trivial
diff seeds none ('sweptAlone'). Low otherwise reviews as Balanced.
Balanced's regressions reviewer runs only with no requirement group: the
first group's reviewer carries it.
-}
lockedReviewers :: Fuel -> Tier -> DiffFacts -> GroupCount -> [LockedReviewer]
lockedReviewers fuel tier facts (GroupCount groups) = case fuel of
    Low
        | sweptAlone fuel tier -> []
        | otherwise -> balanced
    Balanced -> balanced
    Max -> case tier of
        DocsOnly _ -> swept <> [HouseRules]
        Code _ -> everyLane
        Sensitive -> everyLane
  where
    balanced = case tier of
        DocsOnly _ -> swept <> [HouseRules | facts.changesModel]
        Code _ -> codeRow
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
        Code _ -> Standard
        DocsOnly _ -> Standard

-- | The locked reviewers named for the lead: none means it sweeps the diff alone.
lockedNames :: [LockedReviewer] -> Text
lockedNames = \case
    [] -> "none - you sweep the diff alone"
    locked -> Text.intercalate ", " (map lockedText locked)
