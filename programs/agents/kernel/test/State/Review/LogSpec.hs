module State.Review.LogSpec (spec) where

import Control.Monad (foldM, void)
import Data.List (nubBy)
import Data.List.NonEmpty (NonEmpty (..))
import Data.List.NonEmpty qualified as NonEmpty
import Data.Map.Strict qualified as Map
import Data.Maybe (isJust)
import Data.Set qualified as Set
import Hedgehog (Gen, cover, forAll, (===))
import Hedgehog.Gen qualified as Gen
import Hedgehog.Range qualified as Range
import State.Category.Fuel (Fuel (..))
import State.Review.Finding (
    Decision (..),
    DropReason (..),
    Finding (..),
    FindingId (..),
    Location (..),
    NewReason (..),
    Path,
    Round,
    Severity (..),
    roundNumber,
 )
import State.Review.FindingGen (
    genDecision,
    genFinding,
    genFindingId,
    genLocation,
    genPath,
    genReviewerId,
    genRound,
 )
import State.Review.Fixtures (findingAt, line, path, rid, round', text)
import State.Review.Log (
    BodyKind (..),
    Change (..),
    Diff (..),
    DiffFile (..),
    Logged (..),
    RaisedIn (..),
    Refusal (..),
    ReviewLog (..),
    ShardRef (..),
    Source (..),
    SourceKind (..),
    SourceOrigin (..),
    Triage (..),
    currentRound,
    decided,
    empty,
    gatherComplete,
    gathered,
    hunks,
    planned,
    raised,
    reviewView,
    reviewed,
    settled,
    triaged,
 )
import State.Review.Render (Hunk (..), ReviewView (..))
import State.Review.Reviewer (Lane (..), ReviewerId (..))
import State.Run.EventGen (Split (..), genSplitRef, shardId, splitPlan)
import State.Step.Artifact (Judgement (..))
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

        it
            "folds findings of distinct ids the same in any order, the earlier rounds' gathered first"
            . hedgehog
            $ do
                split <- forAll Gen.enumBounded
                (earlier, ours) <- forAll (genRaises split)
                earlier' <- forAll (Gen.shuffle earlier)
                ours' <- forAll (Gen.shuffle ours)
                raiseAll split (earlier' <> ours') === raiseAll split (earlier <> ours)

        it "keeps the last of any decisions on an earlier round's finding" . hedgehog $ do
            finding <- forAll (genFinding genFindingId genLocation)
            decisions <- forAll (Gen.nonEmpty (Range.linear 1 6) genDecision)
            let decided' =
                    raised (PostedIn (round' 1)) finding empty
                        >>= \start -> foldM (flip (triaged finding.id)) start decisions
            (fmap (.triage) . Map.lookup finding.id . (.found) <$> decided')
                === Right (Just (Triaged (NonEmpty.last decisions)))

        it "refuses a finding raised this round under another round's id" $
            raised (ThisRound WholeDiff) (findingAt "2.G1.1" (InFile api) Minor) empty
                `shouldBe` Left (NotThisRound (findingAt "2.G1.1" (InFile api) Minor).id)

        it
            "keeps or rejects a finding raised this round, and refuses it fixed or refuted"
            . hedgehog
            $ do
                finding <- forAll (thisRound (round' 1) <$> genFinding genFindingId genLocation)
                decision <- forAll genDecision
                let new = case decision of
                        Kept _ -> True
                        Dropped (Rejected _) -> True
                        Dropped Fixed -> False
                        Dropped Refuted -> False
                cover 10 "fixed or refuted" (not new)
                ( fmap (.triage) . Map.lookup finding.id . (.found)
                        <$> (raised (ThisRound WholeDiff) finding empty >>= triaged finding.id decision)
                    )
                    === if new then Right (Just (Triaged decision)) else Left (NotNew finding.id)

    describe "settled" $ do
        it "stays settled after any decision added" . hedgehog $ do
            split <- forAll Gen.enumBounded
            (earlier, ours) <- forAll (genRaises split)
            let raises = earlier <> ours
            decisions <- forAll (traverse (\(_, f) -> (f.id,) <$> genNewDecision) raises)
            again <-
                forAll
                    ( (,)
                        <$> Gen.element (Nothing : map (Just . (.id) . snd) raises)
                        <*> genNewDecision
                    )
            let once = raiseAll split raises >>= decideAll decisions
                more = case again of
                    (Just fid, d) -> triaged fid d
                    (Nothing, _) -> Right
            cover 10 "some finding" (not (null decisions))
            void (once >>= settled) === Right ()
            void (once >>= more >>= settled) === Right ()

        it "refuses a finding raised undecided, naming it" . hedgehog $ do
            split <- forAll Gen.enumBounded
            (earlier, ours) <- forAll (genRaises split)
            let raises = earlier <> ours
            decisions <- forAll (traverse (\(_, f) -> (f.id,) <$> genNewDecision) raises)
            undecided <-
                forAll
                    ( Gen.filter
                        ((`notElem` map ((.id) . snd) raises) . (.id))
                        (genFinding genFindingId genLocation)
                    )
            ( raiseAll split raises
                    >>= decideAll decisions
                    >>= raised (PostedIn (round' 1)) undecided
                    >>= settled
                )
                === Left (Unsettled (undecided.id :| []))

        it "holds each finding with its latest decision" $
            ( decided
                <$> settled
                    (decide resets (Kept Nit) (decide resets (Kept Minor) (raise resets empty)))
            )
                `shouldBe` Right [(resets, Kept Nit)]

    describe "the round" $ do
        let postedIn n fid = raised (PostedIn (round' n)) (findingAt fid (InFile api) Minor)
        it "is the first while no earlier round posted a finding" $
            ( currentRound
                <$> raised (ThisRound WholeDiff) (findingAt "1.G1.1" (InFile api) Minor) empty
            )
                `shouldBe` Right (round' 1)
        it "is one past the latest round that posted a finding" $
            (currentRound <$> (postedIn 3 "1.tests.1" empty >>= postedIn 1 "1.G1.1"))
                `shouldBe` Right (round' 4)
        it "is one past the latest posted round, whatever this round raised" . hedgehog $ do
            split <- forAll Gen.enumBounded
            (earlier, ours) <- forAll (genRaises split)
            let findings = earlier <> ours
                rounds = [roundNumber r | (PostedIn r, _) <- findings]
            cover 10 "an earlier round posted one" (not (null rounds))
            (roundNumber . currentRound <$> raiseAll split findings)
                === Right (if null rounds then 1 else 1 + maximum rounds)
        it "is one past a round that posted its summary alone" $
            (currentRound <$> gathered Gathered (diffPosted (Just (round' 2))) empty)
                `shouldBe` Right (round' 3)
        it "is one past the latest round its summary or a finding names" . hedgehog $ do
            summary <- forAll (Gen.maybe genRound)
            earlier <-
                forAll
                    (distinct <$> Gen.list (Range.linear 0 4) (genFinding genFindingId genLocation))
            rounds <- forAll (traverse (const genRound) earlier)
            let logged =
                    gathered Gathered (diffPosted summary) empty
                        >>= \log' -> foldM (\l (r, f) -> raised (PostedIn r) f l) log' (zip rounds earlier)
                named = map roundNumber (maybe rounds (: rounds) summary)
            cover 10 "a summary posted" (isJust summary)
            (roundNumber . currentRound <$> logged)
                === Right (if null named then 1 else 1 + maximum named)

    describe "shards"
        $ it
            "never mixes an earlier round's findings with this round's shards, in any order"
            . hedgehog
        $ do
            split <- forAll Gen.enumBounded
            earlier <-
                forAll
                    (distinct <$> Gen.list (Range.linear 1 4) (genFinding genFindingId genLocation))
            ours <-
                forAll
                    ( traverse (\f -> (,thisRound (round' 2) f) <$> genSplitRef split)
                        . filter (\f -> f.id `notElem` map (.id) earlier)
                        . distinct
                        =<< Gen.list (Range.linear 0 4) (genFinding genFindingId genLocation)
                    )
            steps <-
                forAll
                    ( Gen.shuffle
                        (map Left (splitPlan split) <> map Right earlier)
                    )
            let step log' = either (`planned` log') (\f -> raised (PostedIn (round' 1)) f log')
                logged =
                    foldM step empty steps
                        >>= \log' -> foldM (\l (shard, f) -> raised (ThisRound shard) f l) log' ours
            (Map.keysSet . (.found) <$> logged)
                === Right (Set.fromList (map (.id) earlier <> map ((.id) . snd) ours))

    describe "the gather" $ do
        let index = diffPosted Nothing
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
        it "gives each file's hunks of the diff it gathered, none before" $ do
            hunks empty `shouldBe` Map.empty
            (hunks <$> gathered Gathered (DiffIndex limiterDiff) empty)
                `shouldBe` Right
                    (Map.fromList [(limiter, [Hunk 30 20]), (api, [Hunk 1 40]), (lockfile, [])])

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
                        >>= gathered Gathered (DiffIndex limiterDiff)
                )
                `shouldBe` Right
                    ReviewView
                        { round = round' 1
                        , fuel = Balanced
                        , run = "r7f2"
                        , shards = 2
                        , reviewers = 3
                        , assessment = Just (text "the limiter is sound")
                        , findings = []
                        , requirements = Map.empty
                        , checked =
                            Map.fromList
                                [ (LaneId BlockersLane, Set.fromList [limiter, api])
                                , (GroupId 1, Set.singleton limiter)
                                ]
                        , skipped = [lockfile]
                        }

        it "shows the round after the latest that posted a finding" $
            fmap
                (.round)
                (view (decide resets (Kept Major) (posted resets empty)))
                `shouldBe` Right (round' 3)

        it "shows each finding with the lead's decision" $
            fmap
                (.findings)
                (view (decide resets (Dropped (Rejected OutOfScope)) (raise resets empty)))
                `shouldBe` Right [(resets, Dropped (Rejected OutOfScope))]

        it
            "shows a finding demoted at triage with the reviewer's severity beside the triage's"
            $ fmap
                (map (\(finding, decision) -> (finding.severity, decision)) . (.findings))
                (view (decide resets (Kept Minor) (raise resets empty)))
                `shouldBe` Right [(Major, Kept Minor)]

        it "shows each verdict with the reviewers' reason, alone when they gave none" $
            fmap
                (.requirements)
                ( reviewView
                    Balanced
                    "r7f2"
                    Nothing
                    (Map.fromList [(rid "R1", Met), (rid "R2", NotMet)])
                    (Map.fromList [(rid "R1", text "each client has its own count")])
                    empty
                )
                `shouldBe` Right
                    ( Map.fromList
                        [ (rid "R1", (Met, Just (text "each client has its own count")))
                        , (rid "R2", (NotMet, Nothing))
                        ]
                    )

        it "is refused, naming them, while findings are untriaged" $
            fmap
                (.findings)
                (view (raise leaks (decide resets (Kept Major) (raise resets empty))))
                `shouldBe` Left (Unsettled (leaks.id :| []))
  where
    view =
        reviewView
            Balanced
            "r7f2"
            (Just (text "the limiter is sound"))
            Map.empty
            Map.empty
    raise finding = either (error . show) id . raised (ThisRound WholeDiff) finding
    posted finding = either (error . show) id . raised (PostedIn (round' 2)) finding
    decide finding decision = either (error . show) id . triaged finding.id decision
    resets = findingAt "1.blockers.1" (AtLine limiter (line 42)) Major
    leaks = findingAt "1.G1.1" (InFile (path "src/Pool.hs")) Major

-- | The reads, logged after the split's plan.
readAll :: Split -> [(ReviewerId, ShardRef, Path)] -> Either Refusal ReviewLog
readAll split =
    foldM
        (\log' (reviewer, shard, file) -> reviewed reviewer shard file log')
        (plannedFor split)

-- | The raises, logged after the split's plan.
raiseAll :: Split -> [(RaisedIn, Finding FindingId)] -> Either Refusal ReviewLog
raiseAll split =
    foldM
        (\log' (raisedIn, finding) -> raised raisedIn finding log')
        (plannedFor split)

-- | The decisions, logged in order.
decideAll :: [(FindingId, Decision)] -> ReviewLog -> Either Refusal ReviewLog
decideAll decisions log' = foldM (\l (fid, d) -> triaged fid d l) log' decisions

{- | The raises of a review of the split, distinct by id: the earlier
rounds' findings it gathered, then this round's, each in a shard of it
and under an id of the round past the latest earlier one.
-}
genRaises ::
    Split -> Gen ([(RaisedIn, Finding FindingId)], [(RaisedIn, Finding FindingId)])
genRaises split = do
    findings <-
        distinct <$> Gen.list (Range.linear 0 8) (genFinding genFindingId genLocation)
    raisedIns <-
        traverse
            (const (Gen.choice [Left <$> genSplitRef split, Right <$> genRound]))
            findings
    let earlier = [(PostedIn r, f) | (Right r, f) <- zip raisedIns findings]
        current = currentRound (either (error . show) id (raiseAll Whole earlier))
        ours =
            [ (ThisRound shard, thisRound current f)
            | (Left shard, f) <- zip raisedIns findings
            ]
    pure (earlier, distinctRaises (map snd earlier) ours)
  where
    -- Findings moved to this round may take one id: the first, or an earlier round's, keeps it.
    distinctRaises earlier =
        filter (\(_, f) -> f.id `notElem` map (.id) earlier)
            . nubBy (\(_, a) (_, b) -> a.id == b.id)

-- | The finding under its id in this round.
thisRound :: Round -> Finding FindingId -> Finding FindingId
thisRound r f = f {id = FindingId r f.id.reviewer f.id.n}

-- | A decision the lead may take on any finding, of this round or an earlier one.
genNewDecision :: Gen Decision
genNewDecision = Gen.choice [Kept <$> Gen.enumBounded, Dropped . Rejected <$> Gen.enumBounded]

-- | The findings, the first of each id.
distinct :: [Finding FindingId] -> [Finding FindingId]
distinct = nubBy (\a b -> a.id == b.id)

plannedFor :: Split -> ReviewLog
plannedFor split =
    either (error . show) id (foldM (flip planned) empty (splitPlan split))

-- | A diff with no files, after the round given posted, if any.
diffPosted :: Maybe Round -> Source
diffPosted lastPosted = DiffIndex Diff {headSha = Nothing, lastPosted, files = []}

{- | The limiter's diff: its code, and two generated files, one a reviewer
reads and one none does.
-}
limiterDiff :: Diff
limiterDiff =
    Diff
        { headSha = Nothing
        , lastPosted = Nothing
        , files =
            [ DiffFile
                { path = limiter
                , change = Modified
                , generated = False
                , hunks = [Hunk 30 20]
                }
            , DiffFile {path = api, change = Added, generated = True, hunks = [Hunk 1 40]}
            , DiffFile {path = lockfile, change = Modified, generated = True, hunks = []}
            ]
        }

limiter, api, lockfile :: Path
limiter = path "src/Limiter.hs"
api = path "src/Api.hs"
lockfile = path "package-lock.json"
