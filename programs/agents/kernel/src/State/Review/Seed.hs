{- | The rule that seeds a review run's locked reviewers: from the run's
Fuel, the tier and the diff's facts the review-lead records at @review_plan@, and
how many requirement groups it draws. The one place it lives:
the review-lead reads the set off the run, never this rule.
-}
module State.Review.Seed (
    Tier (..),
    Sweep (..),
    Triviality (..),
    tierText,
    tierChoices,
    sweepOf,
    triviality,
    tierNamed,
    DiffFacts (..),
    Tiered (..),
    TierRefusal (..),
    tieredBy,
    noFacts,
    factSwitches,
    GroupCount (..),
    takesNoGroup,
    reviewAgents,
    lockedReviewers,
    lockedNames,
    Reach (..),
    shardsPerReviewer,
    reachOf,
) where

import Data.Foldable (toList)
import Data.List.NonEmpty (NonEmpty (..))
import Data.Text (Text)
import Data.Text qualified as Text
import Numeric.Natural (Natural)
import State.Category.Fuel (Fuel (..), PerFuel, byLevel)
import State.Review.Reviewer (
    Depth (..),
    Lane (..),
    LockedReviewer (..),
    ReviewerId (..),
    lockedText,
 )

{- | How much a diff risks, as the review-lead judges it. A sensitive diff
is never trivial, so only the others carry whether Low's sweep judged them
trivial. Only a docs-only diff gets the blockers sweep, so only it carries
the sweep's result.
-}
data Tier = DocsOnly Sweep Triviality | Code Triviality | Sensitive
    deriving stock (Eq, Show)

-- | What the docs-only blockers sweep found.
data Sweep = SweepClean | SweepHit
    deriving stock (Eq, Show, Enum, Bounded)

-- | Whether Low's sweep judged the diff trivial.
data Triviality = NotTrivial | Trivial
    deriving stock (Eq, Show, Enum, Bounded)

-- | As @state record review_plan.done@ takes it.
tierText :: Tier -> Text
tierText = \case
    DocsOnly _ _ -> "docs-only"
    Code _ -> "code"
    Sensitive -> "sensitive"

-- | Every tier's name, as a usage line offers them: @a|b|c@.
tierChoices :: Text
tierChoices = Text.intercalate "|" (map tierText (tiers SweepClean NotTrivial))

{- | Every tier at this sweep and triviality; only a docs-only diff is
swept, and a sensitive diff is never trivial.
-}
tiers :: Sweep -> Triviality -> [Tier]
tiers sweep trivial = [DocsOnly sweep trivial, Code trivial, Sensitive]

-- | What the tier's sweep found: only a docs-only diff is swept.
sweepOf :: Tier -> Sweep
sweepOf = \case
    DocsOnly sweep _ -> sweep
    Code _ -> SweepClean
    Sensitive -> SweepClean

-- | Whether the tier is trivial: a sensitive one never is.
triviality :: Tier -> Triviality
triviality = \case
    DocsOnly _ trivial -> trivial
    Code trivial -> trivial
    Sensitive -> NotTrivial

{- | The tier of this name at this sweep and triviality, as a log reads it
back. A tier drops what it cannot carry: logs from before 'TrivialSensitive'
and 'SweepOffDocs' were refused hold such facts, which the seed rule ignored
then too.
-}
tierNamed :: Sweep -> Triviality -> Text -> Maybe Tier
tierNamed sweep trivial raw =
    lookup raw [(tierText tier, tier) | tier <- tiers sweep trivial]

{- | What the review-lead read in the diff, each a fact it judges and the
kernel cannot: the diff changes the data model; it changes tests, or a
mutant survived.
-}
data DiffFacts = DiffFacts
    { changesModel :: Bool
    , changesTests :: Bool
    }
    deriving stock (Eq, Show)

-- | A diff's tier and its facts, as the review-lead records them at @review_plan@.
data Tiered = Tiered {tier :: Tier, facts :: DiffFacts}
    deriving stock (Eq, Show)

-- | Why a tier and its switches name no 'Tiered'.
data TierRefusal
    = -- | No tier has this name.
      NoTier Text
    | -- | A sensitive diff called trivial: a sensitive diff never is.
      TrivialSensitive
    | -- | A sweep hit on a tier that is not docs-only: only docs-only is swept.
      SweepOffDocs
    deriving stock (Eq, Show)

{- | The tier of this name and the facts whose switches are on, each by
its name in 'factSwitches': how @review_plan.done@ and @state reviewers@ read them.
-}
tieredBy :: (Text -> Bool) -> Text -> Either TierRefusal Tiered
tieredBy on raw = case tierNamed sweep trivial raw of
    Nothing -> Left (NoTier raw)
    Just tier
        | triviality tier /= trivial -> Left TrivialSensitive
        | sweepOf tier /= sweep -> Left SweepOffDocs
        | otherwise -> Right (Tiered tier facts)
  where
    sweep = if switched HitSweep then SweepHit else SweepClean
    trivial = if switched TrivialDiff then Trivial else NotTrivial
    facts =
        DiffFacts
            { changesModel = switched ChangesModel
            , changesTests = switched ChangesTests
            }
    switched = on . switchText

-- | A diff with none of the facts.
noFacts :: DiffFacts
noFacts = DiffFacts False False

-- | The switch of each fact, as @review_plan.done@ and @state reviewers@ take them.
factSwitches :: [Text]
factSwitches = map switchText [minBound .. maxBound]

-- | A fact's switch: one per field of 'DiffFacts', the tier's 'Sweep' and its 'Triviality'.
data Switch = ChangesModel | ChangesTests | HitSweep | TrivialDiff
    deriving stock (Enum, Bounded)

switchText :: Switch -> Text
switchText = \case
    ChangesModel -> "changes-model"
    ChangesTests -> "changes-tests"
    HitSweep -> "sweep-hit"
    TrivialDiff -> "trivial"

-- | How many requirement groups the review-lead drew.
newtype GroupCount = GroupCount Natural
    deriving stock (Eq, Show)

{- | Low's sweep of a trivial diff: it takes no requirement group, so only
house-rules reviews it and the lead judges each requirement itself.
-}
takesNoGroup :: Fuel -> Tier -> Bool
takesNoGroup fuel tier = case fuel of
    Low -> triviality tier == Trivial
    Balanced -> False
    Max -> False

{- | Where the review-lead gets its review agents at each level, as
'lockedReviewers' seeds them: @state reviewers@, plus one per requirement
group unless a trivial diff takes none ('takesNoGroup').
-}
reviewAgents :: PerFuel Text
reviewAgents = byLevel agentsAt
  where
    agentsAt level =
        if any (takesNoGroup level) (tiers SweepClean Trivial)
            then "`state reviewers`, one per group unless trivial"
            else "`state reviewers`, one per group"

{- | The locked reviewers, one per lane: house-rules on every review, the
align lane that judges the diff by the repo's rules, then the lanes gated by
Fuel, tier and facts. Low on a trivial diff gates every other lane off
('takesNoGroup'); Low otherwise reviews as Balanced. Balanced's regressions
reviewer runs only with no requirement group: the first group's reviewer
carries it.
-}
lockedReviewers ::
    Fuel -> Tier -> DiffFacts -> GroupCount -> NonEmpty LockedReviewer
lockedReviewers fuel tier facts (GroupCount groups) = HouseRules :| gated
  where
    gated = case fuel of
        Low
            | takesNoGroup fuel tier -> []
            | otherwise -> balanced
        Balanced -> balanced
        Max -> case tier of
            DocsOnly sweep _ -> swept sweep <> modelLanes
            Code _ -> everyLane
            Sensitive -> everyLane
    balanced = case tier of
        DocsOnly sweep _ -> swept sweep <> changedModel
        Code _ -> codeRow
        Sensitive -> codeRow
    codeRow =
        [Blockers depth]
            <> [Regressions | groups == 0]
            <> changedModel
            <> [Tests | facts.changesTests]
    everyLane = [Blockers depth, Regressions] <> modelLanes <> [Tests]
    changedModel = [lane | facts.changesModel, lane <- modelLanes]
    -- The two lanes that judge the data model: each runs wherever the other does.
    modelLanes = [DataModel, Scream]
    swept = \case
        SweepHit -> [Blockers Standard]
        SweepClean -> []
    depth = case tier of
        Sensitive -> Deep
        Code _ -> Standard
        DocsOnly _ _ -> Standard

-- | The locked reviewers named for the lead.
lockedNames :: NonEmpty LockedReviewer -> Text
lockedNames = Text.intercalate ", " . map lockedText . toList

{- | How many shards one reviewer reads: one, or two adjacent ones
("State.Review.Slot.readings"). A bug hides in detail, so a bug lane reads
one; the repo's rules and the tests read alike across files, so house-rules
and tests read two, and a big plan takes fewer slots.
-}
data Reach = Single | Paired
    deriving stock (Eq, Show, Enum, Bounded)

shardsPerReviewer :: Lane -> Reach
shardsPerReviewer = \case
    BlockersLane -> Single
    RegressionsLane -> Single
    HouseRulesLane -> Paired
    DataModelLane -> Single
    ScreamLane -> Single
    TestsLane -> Paired

-- | A reviewer's reach: its lane's, and a requirement group's one shard.
reachOf :: ReviewerId -> Reach
reachOf = \case
    LaneId lane -> shardsPerReviewer lane
    GroupId _ -> Single
