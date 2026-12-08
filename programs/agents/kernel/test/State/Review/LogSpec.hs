module State.Review.LogSpec (spec) where

import Control.Monad (foldM)
import Data.List (nubBy)
import Data.List.NonEmpty (NonEmpty (..))
import Data.List.NonEmpty qualified as NonEmpty
import Data.Map.Strict (Map)
import Data.Map.Strict qualified as Map
import Data.Set qualified as Set
import Hedgehog (forAll, (===))
import Hedgehog.Gen qualified as Gen
import Hedgehog.Range qualified as Range
import State.Category.Fuel (Fuel (..))
import State.Requirement.Id (RequirementId)
import State.Review.Finding (
    Decision (..),
    DropReason (..),
    Finding (..),
    FindingId,
    Location (..),
    Path,
    Severity (..),
 )
import State.Review.FindingGen (
    genDecision,
    genFinding,
    genFindingId,
    genLocation,
    genPath,
    genReviewerId,
 )
import State.Review.Fixtures (findingAt, line, path, round', text)
import State.Review.Log (
    BodyKind (..),
    Logged (..),
    Refusal (..),
    ReviewLog (..),
    ShardRef (..),
    Source (..),
    SourceKind (..),
    SourceOrigin (..),
    Triage (..),
    empty,
    gatherComplete,
    gathered,
    planned,
    raised,
    reviewView,
    reviewed,
    triaged,
 )
import State.Review.Render (ReviewView (..))
import State.Review.Reviewer (Lane (..), ReviewerId (..))
import State.Run.EventGen (Split (..), genSplitRef, shardId, splitPlan)
import State.Step.Artifact (Judgement, NonBlank)
import Test.Hspec (Spec, describe, it, shouldBe)
import Test.Hspec.Hedgehog (hedgehog)

spec :: Spec
spec = describe "State.Review.Log" $ do
    describe "the fold" $ do
        it "gives the same coverage for any order or repeat of the same reads"
            . hedgehog
            $ do
                split <- forAll Gen.enumBounded
                reads' <-
                    forAll
                        ( Gen.list
                            (Range.linear 0 12)
                            ((,,) <$> genReviewerId <*> genSplitRef split <*> genPath)
                        )
                repeats <- forAll (Gen.subsequence reads')
                reordered <- forAll (Gen.shuffle (reads' <> repeats))
                ((.coverage) <$> readAll split reordered)
                    === ((.coverage) <$> readAll split reads')

        it "folds findings of distinct ids the same in any order" . hedgehog $ do
            split <- forAll Gen.enumBounded
            findings <-
                nubBy (\(_, a) (_, b) -> a.id == b.id)
                    <$> forAll
                        ( Gen.list
                            (Range.linear 0 8)
                            ((,) <$> genSplitRef split <*> genFinding genFindingId genLocation)
                        )
            reordered <- forAll (Gen.shuffle findings)
            raiseAll split reordered === raiseAll split findings

        it "keeps the last of any decisions on one finding" . hedgehog $ do
            finding <- forAll (genFinding genFindingId genLocation)
            decisions <- forAll (Gen.nonEmpty (Range.linear 1 6) genDecision)
            let decided =
                    raised WholeDiff finding empty
                        >>= \start -> foldM (flip (triaged finding.id)) start decisions
            (fmap (.triage) . Map.lookup finding.id . (.found) <$> decided)
                === Right (Just (Triaged (NonEmpty.last decisions)))

    describe "the gather" $ do
        let index = DiffIndex []
            pr = Body PrBody "adds a limiter"
        it "refuses another source of a kind gathered already, though inherited" $
            (gathered Gathered pr empty >>= gathered Inherited (Body PrBody "older"))
                `shouldBe` Left (GatheredTwice (BodyOf PrBody))
        it "is incomplete, naming each kind missing in order" $
            (gathered Gathered index empty >>= gathered Gathered pr >>= gatherComplete)
                `shouldBe` Left
                    ( GatherIncomplete
                        ( BodyOf LinkedIssue
                            :| map BodyOf [RepoRules, SimilarPrs, EarlierThreads, CodeContext, Risk]
                        )
                    )

    describe "the view" $ do
        it
            "shows the facts given, the files each reviewer read, and the shards and reviewers that read one"
            $ view
                ( either (error . show) id $
                    readAll
                        Sharded
                        [ (LaneId BlockersLane, Planned (shardId "db"), limiter)
                        , (LaneId BlockersLane, Planned (shardId "api"), api)
                        , (GroupId 1, Planned (shardId "db"), limiter)
                        ]
                )
                `shouldBe` Right
                    ReviewView
                        { round = round' 2
                        , fuel = Balanced
                        , run = "r7f2"
                        , shards = 2
                        , reviewers = 3
                        , assessment = text "the limiter is sound"
                        , findings = []
                        , requirements = noVerdicts
                        , checked =
                            Map.fromList
                                [ (LaneId BlockersLane, Set.fromList [limiter, api])
                                , (GroupId 1, Set.singleton limiter)
                                ]
                        , skipped = [lockfile]
                        }

        it "shows each finding with the lead's decision" $
            fmap (.findings) (view (decide resets (Dropped Fixed) (raise resets empty)))
                `shouldBe` Right [(resets, Dropped Fixed)]

        it "is refused, naming them, while findings are untriaged" $
            fmap
                (.findings)
                (view (raise leaks (decide resets (Kept Major) (raise resets empty))))
                `shouldBe` Left (leaks.id :| [])
  where
    view =
        reviewView
            (round' 2)
            Balanced
            "r7f2"
            (text "the limiter is sound")
            noVerdicts
            [lockfile]
    raise finding = either (error . show) id . raised WholeDiff finding
    decide finding decision = either (error . show) id . triaged finding.id decision
    resets = findingAt "2.blockers.1" (AtLine limiter (line 42)) Major
    leaks = findingAt "2.G1.1" (InFile (path "src/Pool.hs")) Major

-- | The reads, logged after the split's plan.
readAll :: Split -> [(ReviewerId, ShardRef, Path)] -> Either Refusal ReviewLog
readAll split =
    foldM
        (\log' (reviewer, shard, file) -> reviewed reviewer shard file log')
        (plannedFor split)

-- | The raises, logged after the split's plan.
raiseAll :: Split -> [(ShardRef, Finding FindingId)] -> Either Refusal ReviewLog
raiseAll split =
    foldM (\log' (shard, finding) -> raised shard finding log') (plannedFor split)

plannedFor :: Split -> ReviewLog
plannedFor split =
    either (error . show) id (foldM (flip planned) empty (splitPlan split))

noVerdicts :: Map RequirementId (Judgement, NonBlank)
noVerdicts = Map.empty

limiter, api, lockfile :: Path
limiter = path "src/Limiter.hs"
api = path "src/Api.hs"
lockfile = path "package-lock.json"
