module State.Review.LogSpec (spec) where

import Control.Monad (foldM, void)
import Data.Foldable (for_)
import Data.Functor ((<&>))
import Data.List (nubBy)
import Data.List.NonEmpty (NonEmpty (..), nonEmpty)
import Data.List.NonEmpty qualified as NonEmpty
import Data.Map.Strict qualified as Map
import Data.Maybe (isJust, isNothing, mapMaybe)
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as Text
import Hedgehog (Gen, annotateShow, assert, cover, failure, forAll, (===))
import Hedgehog.Gen qualified as Gen
import Hedgehog.Range qualified as Range
import State.Category.Fuel (Fuel (..))
import State.Review.Cause qualified as Cause
import State.Review.Finding (
    Category (..),
    ConcernId (..),
    Coverage (..),
    Decision (..),
    Discard (..),
    DiscardReason (..),
    DropReason (..),
    Finding (..),
    FindingId (..),
    Location (..),
    Path,
    Round,
    Severity (..),
    Shortfall (..),
    Undecided (..),
    atLine,
    pathText,
    roundNumber,
 )
import State.Review.FindingGen (
    genCategory,
    genDecision,
    genDiscard,
    genFinding,
    genFindingId,
    genLocation,
    genPath,
    genReviewerId,
    genRound,
 )
import State.Review.Fixtures (
    bareRun,
    findingAt,
    line,
    no,
    path,
    prUrl,
    rid,
    round',
    text,
 )
import State.Review.Handback (Concern (..))
import State.Review.Log (
    BodyKind (..),
    Change (..),
    Diff (..),
    DiffFile (..),
    Logged (..),
    OrderedShard (..),
    Raise (..),
    RaisedIn (..),
    ReadOf (..),
    Refusal (..),
    Remaining (..),
    ReviewLog (..),
    Shard (Shard, ports, scope),
    ShardRef (..),
    ShardScope (TestsOnly),
    SlotStanding (..),
    Source (..),
    SourceKind (..),
    SourceOrigin (..),
    Staffing (..),
    Triage (..),
    causeOwned,
    concernDropped,
    concerned,
    covers,
    currentRound,
    decided,
    deferrable,
    deferred,
    empty,
    freshFindingIds,
    gatherComplete,
    gathered,
    hunks,
    judged,
    maxShardFiles,
    openConcerns,
    planHolds,
    plannable,
    planned,
    raiseFrom,
    raised,
    raisedBy,
    remaining,
    reviewView,
    reviewed,
    settled,
    shardDropped,
    shardOrder,
    shardPath,
    shortfalls,
    skip,
    toCover,
    toPlan,
    triaged,
    unassigned,
    uncovered,
 )
import State.Review.Log qualified as ReviewLog
import State.Review.Render (Hunk (..), ReviewView (..))
import State.Review.Reviewer (
    Depth (..),
    Lane (..),
    LockedReviewer (..),
    ReviewerId (..),
 )
import State.Review.Reviewer qualified as Locked
import State.Review.Seed (
    DiffFacts (..),
    Reach (..),
    Tier (..),
    Tiered (..),
    Triviality (..),
    shardsPerReviewer,
 )
import State.Review.Skip (Filter (..), Skip (..))
import State.Review.Slot (Slot (..), placedSlot)
import State.Run.Event (Event (ReviewerPlanted))
import State.Run.EventGen (
    Split (..),
    causeId,
    genNonBlank,
    genOwner,
    genSplitRef,
    shardId,
    splitPlan,
    titled,
 )
import State.Run.Work qualified as Work
import State.Run.Work.Reviewer qualified as Reviewer
import State.Step.Artifact (Judgement (..), NonBlank)
import Test.Hspec (Spec, describe, it, shouldBe)
import Test.Hspec.Hedgehog (hedgehog)

spec :: Spec
spec = describe "State.Review.Log" $ do
    describe "the fold" $ do
        it
            "law Coverage: a slot covers the union of the files its attempts read, whatever their order or repeats"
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
                cover 10 "a file read twice" (not (null repeats))
                ((.coverage) <$> readAll split reordered)
                    === Right
                        ( Map.fromListWith
                            Set.union
                            [(Slot reviewer shard, Set.singleton file) | (reviewer, shard, file) <- reads']
                        )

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
            raised
                (ThisRound WholeDiff Nothing)
                (findingAt "2.G1.1" (InFile api) Minor)
                empty
                `shouldBe` Left (NotThisRound (findingAt "2.G1.1" (InFile api) Minor).id)

        it
            "keeps or rejects a finding raised this round, and refuses it fixed or refuted"
            . hedgehog
            $ do
                finding <- forAll (thisRound (round' 1) <$> genFinding genFindingId genLocation)
                decision <- forAll genDecision
                let new = case decision of
                        Kept _ _ -> True
                        Dropped (Discarded _) -> True
                        Dropped Fixed -> False
                        Dropped Refuted -> False
                cover 10 "fixed or refuted" (not new)
                ( fmap (.triage) . Map.lookup finding.id . (.found)
                        <$> ( raised (ThisRound WholeDiff Nothing) finding empty
                                >>= triaged finding.id decision
                            )
                    )
                    === if new then Right (Just (Triaged decision)) else Left (NotNew finding.id)

    describe "the files a slot has left" $ do
        let onApi = Slot (LaneId TestsLane) (Planned (shardId "api"))
            apiPlan = plannedAll [planShard "api" ["src"] []]
        it
            "leaves each file its shard assigns, none filtered, deferred nor deleted, less those an attempt read"
            $ let log' =
                    apiPlan
                        `withIndex` [ changed "src/Api.hs"
                                    , changed "src/Db.hs"
                                    , changed "docs/Guide.md"
                                    , changed "src/Fixture.hs"
                                    , DiffFile (path "src/Gen.hs") Modified (Just Generated) []
                                    , DiffFile (path "src/Old.hs") Deleted Nothing []
                                    ]
               in remaining onApi
                    <$> ( deferred (path "src/Fixture.hs") (titled "test data") log'
                            >>= reviewed onApi.reviewer onApi.shard (path "src/Api.hs")
                        )
                    `shouldBe` Right (Remaining (Set.fromList [path "src/Db.hs"]))

        it
            "never hands over a group's slot, a lane reading the whole diff, or a shard the plan lacks"
            $ let log' = apiPlan `withIndex` [changed "src/Api.hs"]
               in map
                    (`remaining` log')
                    [ Slot (GroupId 1) (Planned (shardId "api"))
                    , Slot (LaneId TestsLane) WholeDiff
                    , Slot (LaneId TestsLane) (Planned (shardId "ui"))
                    ]
                    `shouldBe` replicate 3 NeverHandsOver

        it "law: a read never grows the files a slot has left, and none left was read"
            . hedgehog
            $ do
                names <- forAll (Gen.set (Range.linear 1 8) genSegment)
                files <-
                    forAll
                        ( traverse
                            ( \name ->
                                DiffFile (path ("src/" <> name))
                                    <$> Gen.element [Added, Modified, Deleted]
                                    <*> genFiltered
                                    <*> pure []
                            )
                            (Set.toList names)
                        )
                reads' <- forAll (Gen.list (Range.linear 0 8) (Gen.element (map (.path) files)))
                let logs =
                        scanl
                            ( \log' file -> either (error . show) id (reviewed onApi.reviewer onApi.shard file log')
                            )
                            (apiPlan `withIndex` files)
                            reads'
                    left log' = case remaining onApi log' of
                        Remaining files' -> files'
                        NeverHandsOver -> error "a lane's slot on a planned shard hands over"
                    read' log' = Map.findWithDefault Set.empty onApi log'.coverage
                cover
                    10
                    "a read narrowed what is left"
                    (or (zipWith (/=) (map left logs) (drop 1 (map left logs))))
                assert (and (zipWith Set.isSubsetOf (drop 1 (map left logs)) (map left logs)))
                assert (all (\log' -> Set.disjoint (left log') (read' log')) logs)

        it
            "law: each lane's slots, as planting plants them, leave every file to plan to exactly one slot"
            . hedgehog
            $ do
                count <- forAll (Gen.int (Range.linear 0 7))
                lane <- forAll Gen.enumBounded
                let ids = ["s" <> Text.pack (show n) | n <- [1 .. count]]
                    fileOf id' = "src/" <> id' <> ".hs"
                    log' =
                        plannedAll
                            ( [planShard id' [fileOf id'] [] | id' <- ids]
                                <> [planShard "seams" [fileOf "seams"] []]
                            )
                            `withIndex` map (changed . fileOf) ("seams" : ids)
                    slots =
                        [ placedSlot placed
                        | ReviewerPlanted placed <-
                            Reviewer.planting (shardOrder log') [lockedOf lane] [] Work.empty
                        ]
                    lefts = [files | slot <- slots, Remaining files <- [remaining slot log']]
                cover 10 "a paired lane" (shardsPerReviewer lane == Paired)
                cover 10 "an odd count of named shards" (odd count)
                length lefts === length slots
                sum (map Set.size lefts) === length (toPlan log')
                Set.unions lefts === Set.fromList (toPlan log')

    describe "the ids a reviewer's findings take" $ do
        it
            "law: numbers a reviewer's findings of the round 1, 2, ... across its attempts and shards"
            . hedgehog
            $ do
                split <- forAll Gen.enumBounded
                attempts <-
                    forAll
                        ( Gen.list
                            (Range.linear 0 6)
                            ( (,,)
                                <$> Gen.element [LaneId TestsLane, GroupId 1]
                                <*> genSplitRef split
                                <*> Gen.list (Range.linear 0 4) (genFinding genFindingId genLocation)
                            )
                        )
                let attempted log' (reviewer, shard, findings) =
                        foldM
                            (\now (fid, finding) -> raised (ThisRound shard Nothing) finding {id = fid} now)
                            log'
                            (zip (freshFindingIds reviewer log') findings)
                    raisedOf reviewer = sum [length findings | (who, _, findings) <- attempts, who == reviewer]
                    numbered log' reviewer =
                        Set.fromList [fid | fid <- Map.keys log'.found, fid.reviewer == reviewer]
                cover 10 "a reviewer raised in two attempts" (length attempts > 2)
                case foldM attempted (plannedFor split) attempts of
                    Left refusal -> annotateShow refusal >> failure
                    Right log' ->
                        for_ [LaneId TestsLane, GroupId 1] $ \reviewer ->
                            numbered log' reviewer
                                === Set.fromList
                                    (take (raisedOf reviewer) (freshFindingIds reviewer (plannedFor split)))

        it "starts past the highest number the reviewer holds this round" $
            take 1 . freshFindingIds (GroupId 1)
                <$> raised
                    (ThisRound WholeDiff Nothing)
                    (findingAt "1.G1.4" (InFile api) Minor)
                    empty
                `shouldBe` Right [(findingAt "1.G1.5" (InFile api) Minor).id]

    describe "a requirement's judgement" $ do
        it "keeps the latest judgement of each requirement, and its reason" $
            ( foldM
                ( \log' (rid', judgement, reason) -> judged (Slot (GroupId 1) WholeDiff) (rid rid') judgement (text reason) log'
                )
                empty
                [ ("R1", Met, "the guard checks it")
                , ("R2", Unverified, "no test runs it")
                , ("R1", NotMet, "the retry skips it")
                ]
                <&> (.judged)
            )
                `shouldBe` Right
                    ( Map.fromList
                        [ (rid "R1", (NotMet, text "the retry skips it"))
                        , (rid "R2", (Unverified, text "no test runs it"))
                        ]
                    )

        it "is refused in a shard the plan lacks" $
            judged
                (Slot (GroupId 1) (Planned (shardId "ui")))
                (rid "R1")
                Met
                (text "ok")
                empty
                `shouldBe` Left (UnknownShard (shardId "ui"))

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
                === Left (Unsettled (OnFinding undecided.id :| []))

        it "holds each finding with its latest decision" $
            ( decided
                <$> settled
                    ( decide
                        resets
                        (Kept Nit Other)
                        (decide resets (Kept Minor Other) (raise resets empty))
                    )
            )
                `shouldBe` Right [(resets, Kept Nit Other)]

    describe "a reviewer's concern" $ do
        let concernOf = Concern ("the limiter resets on restart" :| [])
            cid reviewer k = ConcernId (round' 1) reviewer (no k)
        it
            "numbers a reviewer's concerns of the round c1, c2, ..., and the review settles none open"
            $ let log' =
                    concerned
                        (Slot (GroupId 1) WholeDiff)
                        concernOf
                        (concerned (Slot (GroupId 1) WholeDiff) concernOf empty)
               in settled log'
                    `shouldBe` Left
                        (Unsettled (OnConcern (cid (GroupId 1) 1) :| [OnConcern (cid (GroupId 1) 2)]))

        it
            "law: a concern raised from or dropped is settled, and refuses another raise or drop"
            . hedgehog
            $ do
                reviewer <- forAll genReviewerId
                finding <- forAll (genFinding genFindingId genLocation)
                reason <- forAll genDiscard
                again <- forAll genDiscard
                byRaise <- forAll Gen.bool
                let open = concerned (Slot reviewer WholeDiff) concernOf empty
                    raiseOnce log' = do
                        raises <- raiseFrom (cid reviewer 1) (finding :| []) log'
                        foldM
                            (\acc (by, f) -> raisedBy by f acc >>= triaged f.id (Kept Minor Other))
                            log'
                            raises
                    settle
                        | byRaise = raiseOnce
                        | otherwise = concernDropped (cid reviewer 1) reason
                cover 10 "raised from" byRaise
                cover 10 "dropped" (not byRaise)
                case settle open of
                    Left refusal -> annotateShow refusal >> failure
                    Right once -> do
                        void (settled once) === Right ()
                        concernDropped (cid reviewer 1) again once
                            === Left (ConcernSettled (cid reviewer 1))
                        void (raiseFrom (cid reviewer 1) (finding :| []) once)
                            === Left (ConcernSettled (cid reviewer 1))

        it
            "raises a concern's findings in its reviewer's shard under the reviewer's next ids"
            $ let slot = Slot (GroupId 1) WholeDiff
               in ( raised
                        (ThisRound WholeDiff Nothing)
                        (findingAt "1.G1.1" (InFile api) Minor)
                        (concerned slot concernOf empty)
                        >>= raiseFrom (cid (GroupId 1) 1) (resets :| [resets])
                  )
                    `shouldBe` Right
                        [ (FromConcern (no 1), findingAt "1.G1.2" (atLine limiter (line 42)) Major)
                        , (FromConcern (no 1), findingAt "1.G1.3" (atLine limiter (line 42)) Major)
                        ]

        it
            "logs a finding raised from a concern in the concern's slot's shard, settling it"
            $ let slot = Slot (GroupId 1) (Planned (shardId "api"))
                  finding = findingAt "1.G1.1" (InFile api) Minor
               in ( raisedBy
                        (FromConcern (no 1))
                        finding
                        (concerned slot concernOf (plannedFor Sharded))
                        <&> \log' ->
                            ( (.place) <$> Map.lookup finding.id log'.found
                            , map fst (openConcerns log')
                            )
                  )
                    `shouldBe` Right (Just (ThisRound (Planned (shardId "api")) Nothing), [])

        it "refuses a raise from or a drop of a concern no hand-back left" $
            ( concernDropped (cid (GroupId 1) 1) (Discard OutsideDiff Nothing) empty
            , raiseFrom (cid (GroupId 1) 1) (resets :| []) empty
            )
                `shouldBe` ( Left (UnknownConcern (cid (GroupId 1) 1))
                           , Left (UnknownConcern (cid (GroupId 1) 1))
                           )

    describe "a cause's owner" $ do
        let listed n = empty {ReviewLog.causes = Cause.Listing (replicate n (titled "a cause")) 0}
        it "keeps the latest owner per cause, whatever came before" . hedgehog $ do
            owned <-
                forAll
                    ( Gen.list
                        (Range.linear 0 8)
                        ((,) . causeId <$> Gen.integral (Range.linear 1 3) <*> genOwner)
                    )
            ( (.owners)
                    <$> foldM (\log' (cause, owner) -> causeOwned cause owner log') (listed 3) owned
                )
                -- Map.fromList keeps the last value of a key.
                === Right (Map.fromList owned)
        it
            "refuses a cause the skeptics never listed, and any in a log older than causes"
            $ map
                (causeOwned (causeId 3) (Cause.Settled (titled "no lane fits")))
                [listed 2, empty]
                `shouldBe` replicate 2 (Left (UnknownCause (causeId 3)))

    describe "the round" $ do
        let postedIn n fid = raised (PostedIn (round' n)) (findingAt fid (InFile api) Minor)
        it "is the first while no earlier round posted a finding" $
            ( currentRound
                <$> raised
                    (ThisRound WholeDiff Nothing)
                    (findingAt "1.G1.1" (InFile api) Minor)
                    empty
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
                        >>= \log' ->
                            foldM (\l (r, f) -> raised (PostedIn r) f l) log' (zip rounds earlier)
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
                        >>= \log' -> foldM (\l (shard, f) -> raised (ThisRound shard Nothing) f l) log' ours
            (Map.keysSet . (.found) <$> logged)
                === Right (Set.fromList (map (.id) earlier <> map ((.id) . snd) ours))

    describe "a deferral" $ do
        let index =
                [ changed "src/Api.hs"
                , changed "src/Db.hs"
                , DiffFile (path "gen/Api.hs") Modified (Just Generated) []
                , DiffFile (path "src/Old.hs") Deleted Nothing []
                ]
            log' = empty `withIndex` index
        it "is taken for a file or directory covering a file a reviewer would read" $
            map (`deferrable` log') [path "src/Api.hs", path "src"]
                `shouldBe` [Right (), Right ()]

        it
            "is refused for a path covering only filtered, deleted or no files of the diff"
            $ map
                (`deferrable` log')
                [path "gen", path "src/Old.hs", path "docs", path "sr"]
                `shouldBe` map
                    (Left . NothingToDefer . path)
                    ["gen", "src/Old.hs", "docs", "sr"]

        it "is logged once: the same again is a no-op, another reason refused" $
            let once = deferred (path "src") (titled "a reason") log'
             in ( (once >>= deferred (path "src") (titled "a reason")) == once
                , once >>= deferred (path "src") (titled "another reason")
                )
                    `shouldBe` (True, Left (DeferredTwice (path "src")))

        it
            "skips each file under a deferred directory, for the longest deferred path over it"
            $ let files =
                    [ DiffFile (path p) Modified Nothing [Hunk 1 1]
                    | p <- ["src/Api.hs", "src/db/Pool.hs", "docs/a.md"]
                    ]
                  later =
                    either (error . show) id $
                        deferred (path "src/db") (titled "the pool") (empty `withIndex` files)
                            >>= deferred (path "src") (titled "the sources")
               in map (skip later.deferred) files
                    `shouldBe` [ Just (Deferred (titled "the sources"))
                               , Just (Deferred (titled "the pool"))
                               , Nothing
                               ]

        it "leaves the plan but stays in the coverage count" $
            let later =
                    either (error . show) id (deferred (path "src/Db.hs") (titled "a fixture") log')
             in ((toPlan log', toCover log'), (toPlan later, toCover later))
                    `shouldBe` ( ([path "src/Api.hs", path "src/Db.hs"], [path "src/Api.hs", path "src/Db.hs"])
                               , ([path "src/Api.hs"], [path "src/Api.hs", path "src/Db.hs"])
                               )

        it
            "law: a file's skip is the same in any order of the deferrals, a filter's first, else its own path's reason"
            . hedgehog
            $ do
                files <- forAll genSkipFiles
                deferrals <- forAll (genDeferrals files)
                orders <- forAll (traverse (const (Gen.shuffle deferrals)) [1 .. 3 :: Int])
                let skips order =
                        (\l -> map (skip l.deferred) files)
                            <$> foldM (\l (p, why) -> deferred p why l) (empty `withIndex` files) order
                cover 10 "a filtered file deferred too" $
                    or
                        [isJust file.filtered && any ((== file.path) . fst) deferrals | file <- files]
                cover 10 "a file under a deferred directory" $
                    or
                        [ any (\(p, _) -> p /= file.path && covers p file.path) deferrals | file <- files
                        ]
                for_ orders $ \order -> skips order === skips deferrals
                for_ (skips deferrals) $ \skipped ->
                    for_ (zip files skipped) $ \(file, got) -> case (file.filtered, lookup file.path deferrals) of
                        (Just kind, _) -> got === Just (Filtered kind)
                        (Nothing, Just why) -> got === Just (Deferred why)
                        (Nothing, Nothing) ->
                            isJust got === any (\(p, _) -> covers p file.path) deferrals

        it "law: deferring never changes the coverage, so it never raises it" . hedgehog $ do
            files <- forAll genSkipFiles
            deferrals <- forAll (genDeferrals files)
            reads' <- forAll (Gen.subsequence (map (.path) files))
            let read' l = foldM (flip (reviewed (LaneId BlockersLane) WholeDiff)) l reads'
                before = read' (empty `withIndex` files)
                after' = before >>= \l -> foldM (\acc (p, why) -> deferred p why acc) l deferrals
                coverage l = (.filesRead) <$> (view =<< l)
            cover 10 "a deferral" (not (null deferrals))
            coverage after' === coverage before

    describe "a plan's shards" $ do
        it "plans a shard only after shards planned already" $
            planned (planShard "api" ["src/Api.hs"] ["ui"]) empty
                `shouldBe` Left (UnknownShard (shardId "ui"))

        it
            "drops a shard once no shard waits on it, seams whatever after it stored, and one it lacks as a no-op"
            $ let three =
                    plannedAll
                        [ planShard "api" ["src"] []
                        , planShard "ui" ["ui"] ["api"]
                        , planShard "seams" ["src"] ["api", "ui"]
                        ]
               in ( shardDropped [] (shardId "api") three
                  , Map.keys . (.plan) <$> shardDropped [] (shardId "ui") three
                  , shardDropped [] (shardId "docs") three
                  )
                    `shouldBe` ( Left (ShardNeeded (shardId "api") (shardId "ui" :| []))
                               , Right [shardId "api", shardId "seams"]
                               , Right three
                               )

        it "refuses to drop a shard a live reviewer's slot sits on, naming those slots" $
            let two = plannedAll [planShard "api" ["src"] [], planShard "seams" ["src"] ["api"]]
                onSeams = Slot (GroupId 1) (Planned (shardId "seams"))
                onApi = Slot (GroupId 2) (Planned (shardId "api"))
             in shardDropped [onApi, onSeams] (shardId "seams") two
                    `shouldBe` Left (ShardReviewed (shardId "seams") (onSeams :| []))

        it "law Partition: refused exactly when a file is in no shard, naming each one"
            . hedgehog
            $ do
                areas <- forAll genAreas
                overlap <- forAll Gen.bool
                let files = concatMap (.files) areas
                    entries = NonEmpty.fromList (concatMap assignedIn areas)
                    -- The files the generator left in no shard, in the index's order.
                    left =
                        [ file.path
                        | area <- areas
                        , file <- area.files
                        , isNothing file.filtered
                        , not (isAssigned area.assignment file.path)
                        ]
                    shards = shardsOf overlap entries
                    log' = plannedAll shards `withIndex` files
                cover 10 "a file left out" (not (null left))
                cover 10 "every file in a shard" (null left)
                cover 5 "a left area's name extends an assigned one" (prefixTrap areas)
                unassigned (toPlan log') shards === left
                planHolds log'
                    === maybe (Right ()) (Left . Unassigned) (nonEmpty left)

        it "refuses an assigned path that covers no file of the diff" $
            planHolds
                ( plannedAll [planShard "api" ["src/Api.hs", "src/Gone.hs"] []]
                    `withIndex` [changed "src/Api.hs"]
                )
                `shouldBe` Left (Unmatched (path "src/Gone.hs" :| []))

        it
            "holds with no shard over a diff one reviewer reads whole, or with no diff index to cover"
            $ ( planHolds (empty `withIndex` [changed "src/Api.hs"])
              , planHolds (plannedAll [planShard "api" ["src/Gone.hs"] []])
              )
                `shouldBe` (Right (), Right ())

        it
            "refuses no shard over more files to plan than one reviewer reads, naming them"
            $ let index =
                    [ changed ("src/F" <> Text.pack (show n) <> ".hs") | n <- [1 .. maxShardFiles + 1]
                    ]
                  filtered' = case index of
                    file : rest -> file {filtered = Just Vendored} : rest
                    [] -> []
               in ( planHolds (empty `withIndex` index)
                  , planHolds (empty `withIndex` filtered')
                  , planHolds
                        =<< deferred (path "src/F1.hs") (titled "a fixture") (empty `withIndex` index)
                  )
                    `shouldBe` ( Left (ShardTooLarge ReadWhole (NonEmpty.fromList (map (.path) index)))
                               , Right ()
                               , Right ()
                               )

        it
            "law Seams: two or more shards hold seams, planned anywhere and with any after an older kernel stored"
            $ let index = [changed "src/Api.hs", changed "ui/App.tsx"]
                  holds = planHolds . (`withIndex` index) . plannedAll
                  api' = planShard "api" ["src"] []
                  ui = planShard "ui" ["ui"] []
               in map
                    holds
                    [ [planShard "api" ["src", "ui"] []]
                    , [api', ui]
                    , [planShard "seams" ["src"] [], api', ui]
                    , [api', ui, planShard "seams" ["src"] ["api"]]
                    ]
                    `shouldBe` [ Right ()
                               , Left (SeamsMissing (api' :| [ui]))
                               , Right ()
                               , Right ()
                               ]

        it
            "law: seams waits on no shard, wherever it is planned and whatever after an older kernel stored"
            . hedgehog
            $ do
                count <- forAll (Gen.int (Range.linear 1 5))
                at <- forAll (Gen.int (Range.linear 0 count))
                let (before, after) = splitAt at ["s" <> Text.pack (show n) | n <- [1 .. count]]
                stored <- forAll (Gen.subsequence before)
                let shards ids = [planShard id' ["src"] [] | id' <- ids]
                    seams = planShard "seams" ["src"] stored
                    order = shardOrder (plannedAll (shards before <> [seams] <> shards after))
                lookup
                    (Planned (shardId "seams"))
                    [(ordered.ref, ordered.waitsFor) | ordered <- NonEmpty.toList order]
                    === Just []

        it "law: dropping any shard but seams keeps a plan that holds" . hedgehog $ do
            count <- forAll (Gen.int (Range.linear 2 5))
            dropped <- forAll (Gen.int (Range.linear 1 count))
            let ids = ["s" <> Text.pack (show n) | n <- [1 .. count]]
                log' =
                    plannedAll
                        ([planShard id' ["src"] [] | id' <- ids] <> [planShard "seams" ["src"] []])
            (shardDropped [] (shardId ("s" <> Text.pack (show dropped))) log' >>= planHolds)
                === Right ()

        describe "a shard state shard add plans" $ do
            let index =
                    [ changed ("src/F" <> Text.pack (show n) <> ".hs")
                    | n <- [1 .. maxShardFiles + 1 :: Int]
                    ]
                many' =
                    (empty `withIndex` index)
                        { plan = (plannedAll [planShard "api" ["lib"] []]).plan
                        }
                -- A child of an engineer run: its code context is inherited, so its shards may wait.
                child =
                    either (error . show) id $
                        gathered Inherited (Body CodeContext "## researcher\n\ncallers") many'
            it "refuses seams after named shards: it starts with the first reviewers" $
                plannable onDisk (planShard "seams" ["src/F1.hs"] ["api"]) child
                    `shouldBe` Left (SeamsAfter (planShard "seams" ["src/F1.hs"] ["api"]))

            it "refuses a shard after seams, which reviews alongside every shard" $
                plannable onDisk (planShard "ui" ["src/F1.hs"] ["api", "seams"]) child
                    `shouldBe` Left (AfterSeams (planShard "ui" ["src/F1.hs"] ["api", "seams"]))

            it "refuses seams tests-only, and takes a named shard tests-only" $
                let testsOnly id' = (planShard id' ["src/F1.hs"] []) {scope = TestsOnly}
                 in ( plannable onDisk (testsOnly "seams") child
                    , plannable onDisk (testsOnly "ui") child
                    )
                        `shouldBe` (Left (SeamsTests (testsOnly "seams")), Right ())

            it
                "refuses a shard after named shards in a review of its own research, and takes it under an engineer run"
                $ let ui = planShard "ui" ["src/F1.hs"] ["api"]
                   in (plannable onDisk ui many', plannable onDisk ui child)
                        `shouldBe` (Left (SeamsAfter ui), Right ())

            it "refuses a shard covering more files of the diff than its cap, naming them" $
                plannable onDisk (planShard "ui" ["src"] []) many'
                    `shouldBe` Left
                        ( ShardTooLarge
                            (ReadShard (planShard "ui" ["src"] []))
                            (NonEmpty.fromList (map (.path) index))
                        )

            it
                "takes a shard at its cap, a filtered, deferred or deleted file left out of the count"
                $ let marked change' = case index of
                        file : rest -> change' file : rest
                        [] -> []
                      ui = plannable onDisk (planShard "ui" ["src"] [])
                   in ( ui (empty `withIndex` marked (\file -> file {filtered = Just Generated}))
                      , ui (empty `withIndex` marked (\file -> file {change = Deleted}))
                      , ui
                            =<< deferred (path "src/F1.hs") (titled "a fixture") (empty `withIndex` index)
                      , ui empty
                      )
                        `shouldBe` (Right (), Right (), Right (), Right ())

            it
                "refuses a shard porting from a path neither on disk nor deleted, naming it, and takes the others"
                $ let porting from = (planShard "ui" ["src/F1.hs"] []) {ports = map path from}
                      gone =
                        empty
                            `withIndex` [changed "src/F1.hs", (changed "old/Gone.hs") {change = Deleted}]
                      onDisk' = (`elem` [path "lib/Kept.hs"])
                   in ( plannable onDisk' (porting ["lib/Kept.hs", "old/Gone.hs", "old"]) gone
                      , plannable onDisk' (porting ["lib/Kept.hs", "lib/Lost.hs"]) gone
                      )
                        `shouldBe` ( Right ()
                                   , Left
                                        ( PortsMissing
                                            (porting ["lib/Kept.hs", "lib/Lost.hs"])
                                            (path "lib/Lost.hs" :| [])
                                        )
                                   )

        it
            "law: a path normalises a trailing slash and refuses an empty, . or .. segment"
            . hedgehog
            $ do
                segments <- forAll (Gen.list (Range.linear 1 4) genSegment)
                trailing <- forAll Gen.bool
                bad <- forAll (Gen.element ["", ".", ".."])
                at <- forAll (Gen.int (Range.linear 0 (length segments - 1)))
                let joined = Text.intercalate "/" segments
                    (before, after) = splitAt at segments
                cover 10 "a trailing slash" trailing
                (pathText <$> shardPath (joined <> if trailing then "/" else ""))
                    === Just joined
                shardPath (Text.intercalate "/" (before <> [bad] <> after)) === Nothing

        it "law: a path covers itself and what is under it, at a / boundary only"
            . hedgehog
            $ do
                dir <- forAll (Gen.list (Range.linear 1 3) genSegment)
                under <- forAll (Gen.list (Range.linear 1 3) genSegment)
                let joined = path . Text.intercalate "/"
                    sibling = init dir <> [last dir <> "x"]
                ( covers (joined dir) (joined dir)
                    , covers (joined dir) (joined (dir <> under))
                    , covers (joined dir) (joined (sibling <> under))
                    , covers (joined (dir <> under)) (joined dir)
                    )
                    === (True, True, False, False)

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
                        ( BodyOf Risk
                            :| map BodyOf [RepoRules, CodeContext, LinkedIssue, SimilarPrs, EarlierThreads]
                        )
                    )
        it "gives each file's hunks of the diff it gathered, none before" $ do
            hunks empty `shouldBe` Map.empty
            (hunks <$> gathered Gathered (DiffIndex limiterDiff) empty)
                `shouldBe` Right
                    (Map.fromList [(limiter, [Hunk 30 20]), (api, [Hunk 1 40]), (lockfile, [])])

    describe "the view" $ do
        it
            "shows the facts given and the files each reviewer read"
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
                        , pr = prUrl
                        , fuel = Balanced
                        , ran = bareRun
                        , assessment = Just (text "the limiter is sound")
                        , findings = []
                        , discardedConcerns = []
                        , requirements = Map.empty
                        , checked =
                            Map.fromList
                                [ (LaneId BlockersLane, Set.fromList [limiter, api])
                                , (GroupId 1, Set.singleton limiter)
                                ]
                        , uncovered = Map.empty
                        , toCover = Set.singleton limiter
                        , skipped = [(lockfile, Filtered Generated)]
                        , filesRead = Coverage {read = 1, total = 1}
                        , shortfalls = []
                        }

        it "shows a file read for context, outside the diff, as no file checked" $
            fmap
                (.checked)
                ( view
                    ( either (error . show) id $
                        readAll
                            Sharded
                            [ (LaneId BlockersLane, Planned (shardId "db"), limiter)
                            , (LaneId BlockersLane, Planned (shardId "db"), path "src/Context.hs")
                            ]
                            >>= gathered Gathered (DiffIndex limiterDiff)
                    )
                )
                `shouldBe` Right (Map.singleton (LaneId BlockersLane) (Set.singleton limiter))

        it "shows the round after the latest that posted a finding" $
            fmap
                (.round)
                (view (decide resets (Kept Major Other) (posted resets empty)))
                `shouldBe` Right (round' 3)

        it "shows each finding with the lead's decision" $
            fmap
                (.findings)
                ( view
                    ( decide
                        resets
                        (Dropped (Discarded (Discard OutsideDiff Nothing)))
                        (raise resets empty)
                    )
                )
                `shouldBe` Right [(resets, Dropped (Discarded (Discard OutsideDiff Nothing)))]

        it
            "shows each concern the lead discarded with its reason, none it raised or left open"
            $ do
                let concernOf = Concern ("the limiter resets on restart" :| [])
                    dropped = Discard (Disputed (text "the restart is planned")) Nothing
                    cid reviewer k = ConcernId (round' 1) reviewer (no k)
                    log' =
                        either (error . show) id $
                            concernDropped
                                (cid (GroupId 1) 1)
                                dropped
                                ( concerned
                                    (Slot (GroupId 2) WholeDiff)
                                    concernOf
                                    (concerned (Slot (GroupId 1) WholeDiff) concernOf empty)
                                )
                -- The open concern refuses the view, so drop it too and keep one apart.
                fmap (.discardedConcerns) (view log')
                    `shouldBe` Left (Unsettled (OnConcern (cid (GroupId 2) 1) :| []))
                fmap
                    (.discardedConcerns)
                    ( view
                        ( either (error . show) id $
                            concernDropped (cid (GroupId 2) 1) (Discard OutsideDiff Nothing) log'
                        )
                    )
                    `shouldBe` Right
                        [(concernOf, dropped), (concernOf, Discard OutsideDiff Nothing)]

        it
            "shows a finding demoted at triage with the reviewer's severity beside the triage's"
            $ fmap
                (map (\(finding, decision) -> (finding.severity, decision)) . (.findings))
                (view (decide resets (Kept Minor Other) (raise resets empty)))
                `shouldBe` Right [(Major, Kept Minor Other)]

        it
            "shows each verdict with the latest reviewer's reason, alone when none judged it"
            $ fmap
                (.requirements)
                ( reviewView
                    prUrl
                    Balanced
                    bareRun
                    Nothing
                    (Map.fromList [(rid "R1", Met), (rid "R2", NotMet)])
                    (staffed [])
                    ( either (error . show) id $
                        judged
                            (Slot (GroupId 1) WholeDiff)
                            (rid "R1")
                            NotMet
                            (text "a restart resets it")
                            empty
                            >>= judged
                                (Slot (GroupId 2) WholeDiff)
                                (rid "R1")
                                Met
                                (text "each client has its own count")
                            >>= judged
                                (Slot (GroupId 1) WholeDiff)
                                (rid "R3")
                                Met
                                (text "no verdict asks for it")
                    )
                )
                `shouldBe` Right
                    ( Map.fromList
                        [ (rid "R1", (Met, Just (text "each client has its own count")))
                        , (rid "R2", (NotMet, Nothing))
                        ]
                    )

        it "shows the files each aspect's slots left unread, no aspect that read all" $
            fmap
                (.uncovered)
                ( reviewView
                    prUrl
                    Balanced
                    bareRun
                    Nothing
                    Map.empty
                    ( staffed
                        [ Slot (LaneId TestsLane) (Planned (shardId "api"))
                        , Slot (LaneId TestsLane) (Planned (shardId "ui"))
                        , Slot (LaneId BlockersLane) (Planned (shardId "api"))
                        , Slot (GroupId 1) (Planned (shardId "api"))
                        ]
                    )
                    ( either (error . show) id $
                        reviewed
                            (LaneId BlockersLane)
                            (Planned (shardId "api"))
                            (path "src/Api.hs")
                            twoShards
                            >>= reviewed (LaneId BlockersLane) (Planned (shardId "api")) (path "src/Ui.hs")
                            >>= reviewed (LaneId TestsLane) (Planned (shardId "ui")) (path "docs/Guide.md")
                    )
                )
                `shouldBe` Right
                    ( Map.singleton
                        (LaneId TestsLane)
                        (Set.fromList [path "src/Api.hs", path "src/Ui.hs"])
                    )

        it
            "law: the files left unread of a review's slots are the union of each slot's, however the slots split"
            . hedgehog
            $ do
                let slots =
                        [ Slot reviewer (Planned (shardId shard))
                        | reviewer <- [LaneId TestsLane, LaneId BlockersLane, GroupId 1]
                        , shard <- ["api", "ui"]
                        ]
                reads' <-
                    forAll
                        ( Gen.list
                            (Range.linear 0 8)
                            ((,) <$> Gen.element slots <*> Gen.element (map (.path) twoShardFiles))
                        )
                (left, right) <-
                    forAll (Gen.shuffle slots <&> \s -> splitAt (length s `div` 2) s)
                let log' =
                        either (error . show) id $
                            foldM
                                (\l (slot, file) -> reviewed slot.reviewer slot.shard file l)
                                twoShards
                                reads'
                cover 10 "an aspect left files in both halves" $
                    not (Map.null (Map.intersection (uncovered left log') (uncovered right log')))
                uncovered (left <> right) log'
                    === Map.unionWith Set.union (uncovered left log') (uncovered right log')

        it "is refused, naming them, while findings are untriaged" $
            fmap
                (.findings)
                (view (raise leaks (decide resets (Kept Major Other) (raise resets empty))))
                `shouldBe` Left (Unsettled (OnFinding leaks.id :| []))

        it
            "counts the files to review read, none generated or deleted, and falls short under 90%"
            $ fmap
                (\v -> (v.filesRead, v.shortfalls))
                ( view
                    ( either (error . show) id $
                        gathered
                            Gathered
                            ( DiffIndex
                                Diff
                                    { base = Nothing
                                    , headSha = Nothing
                                    , lastPosted = Nothing
                                    , lines = Nothing
                                    , files =
                                        limiterDiff.files
                                            <> [ DiffFile (path "src/Old.hs") Deleted Nothing []
                                               , DiffFile (path "src/Pool.hs") Added Nothing [Hunk 1 9]
                                               ]
                                    }
                            )
                            empty
                            >>= reviewed (LaneId BlockersLane) WholeDiff limiter
                            >>= reviewed (LaneId BlockersLane) WholeDiff api
                            >>= reviewed (LaneId BlockersLane) WholeDiff (path "src/Old.hs")
                    )
                )
                `shouldBe` Right
                    ( Coverage {read = 1, total = 2}
                    , [LowCoverage (Coverage {read = 1, total = 2})]
                    )

        it "falls short with no diff gathered, though no file is left to read" $
            fmap (\v -> (v.filesRead, v.shortfalls)) (view empty)
                `shouldBe` Right (Coverage {read = 0, total = 0}, [NoDiff])

        it "reads a gathered diff with no file to review whole" $
            fmap
                (.shortfalls)
                ( view
                    ( either (error . show) id $
                        gathered
                            Gathered
                            ( DiffIndex
                                Diff
                                    { base = Nothing
                                    , headSha = Nothing
                                    , lastPosted = Nothing
                                    , files = []
                                    , lines = Nothing
                                    }
                            )
                            empty
                    )
                )
                `shouldBe` Right []

    describe "the shortfalls" $ do
        it "names no plan when an override went past the plan step" $
            shortfalls (staffed []) {tiered = Nothing} (Just (Coverage 3 3))
                `shouldBe` [NoPlan]

        it "names each failed and each unsettled reviewer once, failed first" $
            shortfalls
                (staffed [])
                    { live =
                        [ (Slot (GroupId 1) WholeDiff, LiveUnsettled)
                        , (Slot (LaneId BlockersLane) (Planned (shardId "api")), LiveFailed)
                        , (Slot (LaneId BlockersLane) (Planned (shardId "ui")), LiveFailed)
                        , (Slot (GroupId 2) WholeDiff, LiveSettled)
                        ]
                    }
                (Just (Coverage 3 3))
                `shouldBe` [SlotFailed (LaneId BlockersLane), SlotUnsettled (GroupId 1)]

        it
            "falls short under 90% of the files to review read, never at it, nor with none to read"
            $ map
                (shortfalls (staffed []) . Just)
                [Coverage 8 9, Coverage 9 10, Coverage 0 0, Coverage 0 1]
                `shouldBe` [ [LowCoverage (Coverage 8 9)]
                           , []
                           , []
                           , [LowCoverage (Coverage 0 1)]
                           ]

        it
            "law: a planned review that read every file falls short in no way, and more read never adds one"
            . hedgehog
            $ do
                total <- forAll (Gen.integral (Range.linear 0 200))
                fewer <- forAll (Gen.integral (Range.linear 0 total))
                more <- forAll (Gen.integral (Range.linear fewer total))
                let short read' = shortfalls (staffed []) (Just (Coverage read' total))
                cover 10 "the fewer fall short" (not (null (short fewer)))
                short total === []
                assert (length (short more) <= length (short fewer))
  where
    view =
        reviewView
            prUrl
            Balanced
            bareRun
            (Just (text "the limiter is sound"))
            Map.empty
            (staffed [])
    raise finding = either (error . show) id . raised (ThisRound WholeDiff Nothing) finding
    posted finding = either (error . show) id . raised (PostedIn (round' 2)) finding
    decide finding decision = either (error . show) id . triaged finding.id decision
    resets = findingAt "1.blockers.1" (atLine limiter (line 42)) Major
    leaks = findingAt "1.G1.1" (InFile (path "src/Pool.hs")) Major
    -- Two shards that both assign src/Ui.hs.
    twoShards =
        plannedAll [planShard "api" ["src"] [], planShard "ui" ["src/Ui.hs", "docs"] []]
            `withIndex` twoShardFiles
    twoShardFiles = map changed ["src/Api.hs", "src/Ui.hs", "docs/Guide.md"]

-- | A planned review of these live slots, none failed or unsettled.
staffed :: [Slot] -> Staffing
staffed live =
    Staffing
        { tiered = Just (Tiered (Code NotTrivial) (DiffFacts False False))
        , live = map (,LiveSettled) live
        }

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
            [ (ThisRound shard Nothing, thisRound current f)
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
genNewDecision =
    Gen.choice
        [Kept <$> Gen.enumBounded <*> genCategory, Dropped . Discarded <$> genDiscard]

-- | The findings, the first of each id.
distinct :: [Finding FindingId] -> [Finding FindingId]
distinct = nubBy (\a b -> a.id == b.id)

-- | The locked reviewer of a lane, a standard one for blockers.
lockedOf :: Lane -> LockedReviewer
lockedOf = \case
    BlockersLane -> Blockers Standard
    RegressionsLane -> Regressions
    HouseRulesLane -> HouseRules
    DataModelLane -> DataModel
    ScreamLane -> Scream
    TestsLane -> Locked.Tests

-- | A checkout holding every path a shard ports from.
onDisk :: Path -> Bool
onDisk = const True

-- | A shard planned under this id, assigning these paths, after these shards.
planShard :: Text -> [Text] -> [Text] -> Shard
planShard id' assigned = shardOver id' (path <$> NonEmpty.fromList assigned)

shardOver :: Text -> NonEmpty Path -> [Text] -> Shard
shardOver id' assigned after =
    Shard
        (shardId id')
        (titled "a part of the diff")
        (titled "its files change together")
        assigned
        []
        []
        (map shardId after)
        ReviewLog.Whole

plannedAll :: [Shard] -> ReviewLog
plannedAll = either (error . show) id . foldM (flip planned) empty

-- | The log with the diff index of these files gathered.
withIndex :: ReviewLog -> [DiffFile] -> ReviewLog
withIndex log' files =
    either
        (error . show)
        id
        ( gathered
            Gathered
            ( DiffIndex
                Diff
                    { base = Nothing
                    , headSha = Nothing
                    , lastPosted = Nothing
                    , files
                    , lines = Nothing
                    }
            )
            log'
        )

changed :: Text -> DiffFile
changed file = DiffFile (path file) Modified Nothing []

{- | A directory of the diff and what the plan assigns of it: the directory,
some of its files, or nothing.
-}
data Area = Area {name :: Text, files :: [DiffFile], assignment :: Assignment}
    deriving stock (Show)

data Assignment = WholeDir | SomeFiles [Path] | Left'
    deriving stock (Show)

{- | One to four areas under distinct names, some a prefix of another
(@src@, @src2@), each of one to three files, some filtered: the first area
is always assigned whole, so every plan has a shard.
-}
genAreas :: Gen [Area]
genAreas = do
    names <- Gen.subsequence ["srcx", "src2", "lib", "lib-old"]
    traverse area (zip (True : map (const False) names) ("src" : names))
  where
    area (first', name) = do
        count <- Gen.int (Range.linear 1 3)
        files <-
            traverse
                ( \n ->
                    DiffFile (path (name <> "/f" <> Text.pack (show n) <> ".hs")) Modified
                        <$> genFiltered
                        <*> pure []
                )
                [1 .. count]
        assignment <-
            if first'
                then pure WholeDir
                else
                    Gen.choice
                        [ pure WholeDir
                        , SomeFiles . map (.path) <$> Gen.filter (not . null) (Gen.subsequence files)
                        , pure Left'
                        ]
        pure (Area name files assignment)

-- | The paths the plan assigns of the area.
assignedIn :: Area -> [Path]
assignedIn area = case area.assignment of
    WholeDir -> [path area.name]
    SomeFiles paths -> paths
    Left' -> []

-- | Whether the generator put the file in a shard, by what it drew: no cover rule recomputed.
isAssigned :: Assignment -> Path -> Bool
isAssigned assignment file = case assignment of
    WholeDir -> True
    SomeFiles paths -> file `elem` paths
    Left' -> False

{- | The entries split over one to three shards, the first entry in two when
they overlap; two or more end with seams.
-}
shardsOf :: Bool -> NonEmpty Path -> [Shard]
shardsOf overlap entries = case mapMaybe nonEmpty parts of
    [one] -> [shardOver "s0" one []]
    several ->
        zipWith (\one part -> shardOver one part []) ids several
            <> [shardOver "seams" (NonEmpty.head entries :| []) []]
  where
    ids = ["s" <> Text.pack (show n) | n <- [0 :: Int ..]]
    parts =
        [ [ entry
          | (i, entry) <- zip [0 :: Int ..] (NonEmpty.toList entries)
          , i `mod` 3 == k
          ]
            <> [NonEmpty.head entries | overlap, k == 1]
        | k <- [0 .. 2]
        ]

-- | Whether a left area's name has an assigned directory's name as its prefix.
prefixTrap :: [Area] -> Bool
prefixTrap areas =
    or
        [ dir.name `Text.isPrefixOf` left.name
        | dir@Area {assignment = WholeDir} <- areas
        , left@Area {assignment = Left'} <- areas
        , dir.name /= left.name
        ]

-- | A path's segment: never empty, @.@ or @..@.
genSegment :: Gen Text
genSegment = Gen.text (Range.linear 1 6) Gen.alphaNum

plannedFor :: Split -> ReviewLog
plannedFor split =
    either (error . show) id (foldM (flip planned) empty (splitPlan split))

-- | A diff with no files, after the round given posted, if any.
diffPosted :: Maybe Round -> Source
diffPosted lastPosted =
    DiffIndex
        Diff
            { base = Nothing
            , headSha = Nothing
            , lastPosted
            , files = []
            , lines = Nothing
            }

{- | The limiter's diff: its code, and two generated files, one a reviewer
reads and one none does.
-}
limiterDiff :: Diff
limiterDiff =
    Diff
        { base = Nothing
        , headSha = Nothing
        , lastPosted = Nothing
        , lines = Nothing
        , files =
            [ DiffFile
                { path = limiter
                , change = Modified
                , filtered = Nothing
                , hunks = [Hunk 30 20]
                }
            , DiffFile
                { path = api
                , change = Added
                , filtered = Just Generated
                , hunks = [Hunk 1 40]
                }
            , DiffFile
                { path = lockfile
                , change = Modified
                , filtered = Just Generated
                , hunks = []
                }
            ]
        }

limiter, api, lockfile :: Path
limiter = path "src/Limiter.hs"
api = path "src/Api.hs"
lockfile = path "package-lock.json"

{- | Files under two directories, some filtered, some deleted, by distinct
paths.
-}
genSkipFiles :: Gen [DiffFile]
genSkipFiles = do
    names <-
        Gen.set (Range.linear 1 8) ((,) <$> Gen.element ["src", "lib"] <*> genSegment)
    traverse
        ( \(dir, name) ->
            DiffFile (path (dir <> "/" <> name))
                <$> Gen.element [Added, Modified, Deleted]
                <*> genFiltered
                <*> pure []
        )
        (Set.toList names)

-- | Deferrals of some of these files and of their directories, each path once.
genDeferrals :: [DiffFile] -> Gen [(Path, NonBlank)]
genDeferrals files = do
    paths <- Gen.subsequence (map (.path) files <> [path "src", path "lib"])
    traverse (\p -> (,) p <$> genNonBlank) paths

-- | A file's filter: none as often as one, as a reviewer reads half the diff.
genFiltered :: Gen (Maybe Filter)
genFiltered = Gen.choice [pure Nothing, Just <$> Gen.enumBounded]
