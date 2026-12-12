{- | A review run's reviewers: locked ones the kernel's rule seeds and no
drop removes, group ones a regroup replaces under fresh ids, each slot's
lifecycle off its workers, the slots it waits on, and its caps.
-}
module State.Run.Work.ReviewerSpec (spec) where

import Control.Monad (foldM)
import Data.Either (fromRight, isRight)
import Data.Foldable (for_, toList)
import Data.Function ((&))
import Data.List (sortOn)
import Data.List.NonEmpty (NonEmpty (..))
import Data.Maybe (isJust)
import Data.Ord (Down (..))
import Data.Set qualified as Set
import Hedgehog (Gen, PropertyT, assert, cover, forAll, (===))
import Hedgehog.Gen qualified as Gen
import Hedgehog.Range qualified as Range
import Numeric.Natural (Natural)
import State.Category.Flow (AgentRole (..))
import State.Category.Fuel (Fuel (..))
import State.Requirement.Id (RequirementId)
import State.Review.Log (OrderedShard (..), ShardScope (..), SourceOrigin (..))
import State.Review.Reviewer (
    Depth (..),
    Lane (..),
    LockedReviewer (..),
    Reviewer (..),
    ReviewerId (..),
    laneOf,
    parseReviewerId,
    reviewerId,
    reviewerIdText,
 )
import State.Review.Seed (
    GroupCount (..),
    Reach (..),
    Tier (..),
    lockedReviewers,
    shardsPerReviewer,
 )
import State.Review.Slot (
    Placed (..),
    ShardRef (WholeDiff),
    Slot (..),
    parseSlot,
    placedSlot,
    slotText,
    wholeDiff,
 )
import State.Review.Slot qualified as Slot
import State.Run.Event (
    Event (ReviewerDropped, ReviewerPlanted, Started),
    ReviewerMove (..),
    SpanEnding (..),
    Told (..),
 )
import State.Run.EventGen (
    genFacts,
    genReviewer,
    genShardRef,
    genTier,
    logOf,
    requirementId,
    shardId,
    start,
 )
import State.Run.Fold (Refusal (ReviewerRefused), RunState (..), replay)
import State.Run.RunGen (g)
import State.Run.Work (
    Ending (..),
    Refusal (..),
    Revision (..),
    SpanRefusal (..),
 )
import State.Run.Work qualified as Work
import State.Run.Work.Reviewer (
    Duty (..),
    Lifecycle (Done, Planned, Running),
    PastCap (..),
    Refusal (..),
    ReviewerWork,
 )
import State.Run.Work.Reviewer qualified as Reviewer
import State.Show (tshow)
import Test.Hspec (Spec, describe, it, shouldBe)
import Test.Hspec.Hedgehog (hedgehog)

spec :: Spec
spec = describe "State.Run.Work.Reviewer" $ do
    describe "ids" $ do
        it "names a locked reviewer by its lane and a group's by its number" $
            map
                reviewerId
                [Locked (Blockers Deep), Locked HouseRules, Grouped 2 (r 1 :| [])]
                `shouldBe` [LaneId BlockersLane, LaneId HouseRulesLane, GroupId 2]

        it "reads an id back as it spells it, and no other spelling" $
            map
                parseReviewerId
                [ "blockers"
                , "house-rules"
                , "data-model"
                , "scream"
                , "G3"
                , "G0"
                , "G03"
                , "g3"
                , "deep"
                ]
                `shouldBe` [ Just (LaneId BlockersLane)
                           , Just (LaneId HouseRulesLane)
                           , Just (LaneId DataModelLane)
                           , Just (LaneId ScreamLane)
                           , Just (GroupId 3)
                           , Nothing
                           , Nothing
                           , Nothing
                           , Nothing
                           ]

        it "reads back every id it spells" . hedgehog $ do
            reviewer <- reviewerId <$> forAll genReviewer
            parseReviewerId (reviewerIdText reviewer) === Just reviewer

        it "spells a slot as its reviewer, and @ and its shard on a planned one" $
            map
                slotText
                [whole BlockersLane, Slot (GroupId 2) (Slot.Planned (shardId "api@v2"))]
                `shouldBe` ["blockers", "G2@api@v2"]

        it "reads back every slot it spells, a shard id holding @ too" . hedgehog $ do
            slot <- forAll genSlot
            parseSlot (slotText slot) === Just slot

        it "reads no slot of a bad reviewer or an empty shard" $
            map parseSlot ["G0@api", "blockers@", "@api", "blockers api"]
                `shouldBe` replicate 4 Nothing

        it
            "runs a lane's reviewer as the lane's role and a group's as the requirement reviewer"
            $ map
                Reviewer.roleOf
                [LaneId BlockersLane, LaneId DataModelLane, LaneId TestsLane, GroupId 2]
                `shouldBe` map
                    AgentRole
                    [ "blockers-reviewer"
                    , "data-model-reviewer"
                    , "tests-reviewer"
                    , "requirement-reviewer"
                    ]

    describe "a drop" $ do
        it "refuses a locked reviewer, planted or not" $
            map
                (Reviewer.dropped (whole BlockersLane))
                [Work.empty, planted [Locked (Blockers Standard)]]
                `shouldBe` replicate 2 (Left (KeptLocked (whole BlockersLane)))

        it "takes a group's reviewer out, and its id is never planted again" $
            ( planted [group 1 [1]]
                & Reviewer.dropped g1
                >>= Reviewer.planted 2 (wholeDiff (group 1 [2]))
            )
                `shouldBe` Left (SpanRefused (SpanGraph (Dropped g1)))

        it "refuses while the group reviewer's worker runs unstopped" $
            ( Work.sent Reviewer.kind Low g1 (Revision 1) (planted [group 1 [1]])
                & either (error . show) (Reviewer.dropped g1)
            )
                `shouldBe` Left (SpanRefused (Unstopped g1))

    describe "planting" $ do
        it "refuses a lane planted already, whatever its depth" $
            Reviewer.planted
                2
                (wholeDiff (Locked (Blockers Deep)))
                (planted [Locked (Blockers Standard)])
                `shouldBe` Left (SpanRefused (SpanGraph (Exists (whole BlockersLane))))

        it "plants a lane on each shard, each its own slot" $
            map placedSlot . Work.nodesOf Reviewer.kind
                <$> foldM
                    (\work (n, shard) -> Reviewer.planted n (Placed (Locked Tests) shard []) work)
                    Work.empty
                    (zip [1 ..] [api, ui])
                `shouldBe` Right [Slot tests api, Slot tests ui]

        it
            "plants a single lane on every shard, groups on seams, each after its shard's after shards' slots"
            $ let shards = allWhole ((api, []) :| [(ui, []), (seams, [api, ui])])
                  lanes = [Slot dataModel api, Slot dataModel ui]
               in Reviewer.planting shards [DataModel] [r 1 :| []] Work.empty
                    `shouldBe` [ ReviewerPlanted (Placed (Locked DataModel) api [])
                               , ReviewerPlanted (Placed (Locked DataModel) ui [])
                               , ReviewerPlanted (Placed (Locked DataModel) seams lanes)
                               , ReviewerPlanted (Placed (group 1 [1]) seams lanes)
                               ]

        it "plants groups on seams alone, a shard planned after another too" $
            let shards = allWhole ((seams, []) :| [(api, []), (ui, [api])])
             in [ placed.shard
                | ReviewerPlanted placed@Placed {reviewer = Grouped _ _} <-
                    Reviewer.planting shards [Tests] [r 1 :| [], r 2 :| []] Work.empty
                ]
                    `shouldBe` [seams, seams]

        it
            "plants a paired lane on the first of two shards, seams and an odd last alone, after both shards' after shards but its own"
            $ let shards = allWhole ((api, []) :| [(ui, [api]), (db, []), (seams, [api, ui, db])])
                  before =
                    [ Slot houseRules api
                    , Slot dataModel api
                    , Slot dataModel ui
                    , Slot houseRules db
                    , Slot dataModel db
                    ]
               in Reviewer.planting shards [HouseRules, DataModel] [] Work.empty
                    `shouldBe` [ ReviewerPlanted (Placed (Locked HouseRules) api [])
                               , ReviewerPlanted (Placed (Locked DataModel) api [])
                               , ReviewerPlanted
                                    (Placed (Locked DataModel) ui [Slot houseRules api, Slot dataModel api])
                               , ReviewerPlanted (Placed (Locked HouseRules) db [])
                               , ReviewerPlanted (Placed (Locked DataModel) db [])
                               , ReviewerPlanted (Placed (Locked HouseRules) seams before)
                               , ReviewerPlanted (Placed (Locked DataModel) seams before)
                               ]

        it
            "law: each lane's slots read every shard of a fresh plan once, a paired lane's two consecutive named ones or one, wherever seams sits"
            . hedgehog
            $ do
                count <- forAll (Gen.int (Range.linear 0 9))
                at <- forAll (Gen.int (Range.linear 0 count))
                locked <- forAll genLocked
                let named = [Slot.Planned (shardId ("s" <> tshow n)) | n <- [1 .. count]]
                    -- Seams waits on no shard, so the plan's order may put it anywhere.
                    order = take at named <> [seams] <> drop at named
                    shards = case fmap (\shard -> OrderedShard shard Whole []) order of
                        first : rest -> first :| rest
                        [] -> OrderedShard seams Whole [] :| []
                    placed = [p | ReviewerPlanted p <- Reviewer.planting shards locked [] Work.empty]
                    readsOf lane =
                        [ toList (Slot.slotReads (shardsPerReviewer lane) order p.shard)
                        | p <- placed
                        , reviewerId p.reviewer == LaneId lane
                        ]
                cover 10 "a paired lane" (any ((== Paired) . shardsPerReviewer . laneOf) locked)
                cover 10 "an odd count of named shards" (odd count)
                cover 10 "seams between named shards" (at > 0 && at < count)
                for_ (map laneOf locked) $ \lane -> do
                    concatMap (filter (/= seams)) (readsOf lane) === named
                    concatMap (filter (== seams)) (readsOf lane) === [seams]
                    case shardsPerReviewer lane of
                        Single -> map length (readsOf lane) === map (const 1) order
                        Paired -> do
                            length (readsOf lane) === (count + 1) `div` 2 + 1
                            for_ (readsOf lane) $ \read' ->
                                assert (read' == [seams] || seams `notElem` read')

        it
            "law: a plan with tests-only shards plants what the same plan all whole does, less the single lanes on the tests-only shards; paired lanes and groups alike"
            . hedgehog
            $ do
                count <- forAll (Gen.int (Range.linear 1 6))
                scopes <- forAll (Gen.list (Range.singleton count) Gen.enumBounded)
                locked <- forAll genLocked
                groups <- forAll (Gen.integral (Range.linear 0 2))
                let named = [Slot.Planned (shardId ("s" <> tshow n)) | n <- [1 .. count]]
                    testsOnly = [shard | (shard, TestsOnly) <- zip named scopes]
                    slotsOf scopes' =
                        [ (p.reviewer, p.shard)
                        | ReviewerPlanted p <-
                            Reviewer.planting
                                ( OrderedShard seams Whole []
                                    :| zipWith (\shard scope -> OrderedShard shard scope []) named scopes'
                                )
                                locked
                                [r n :| [] | n <- [1 .. groups]]
                                Work.empty
                        ]
                    singleOnTests (reviewer, shard) = case reviewer of
                        Locked lane -> shardsPerReviewer (laneOf lane) == Single && shard `elem` testsOnly
                        Grouped {} -> False
                cover 10 "a tests-only shard" (not (null testsOnly))
                cover 10 "a single lane" (any ((== Single) . shardsPerReviewer . laneOf) locked)
                slotsOf scopes
                    === filter (not . singleOnTests) (slotsOf (map (const Whole) scopes))

        it "regroups on seams, after the slots planted before" $
            let shards = allWhole ((api, []) :| [(seams, [api])])
                held =
                    planting
                        [Placed (Locked Tests) api [], Placed (group 1 [1]) seams [Slot tests api]]
             in Reviewer.planting shards [] [r 2 :| []] held
                    `shouldBe` [ ReviewerDropped (Slot (GroupId 1) seams)
                               , ReviewerPlanted (Placed (group 2 [2]) seams [Slot tests api])
                               ]

        it "refuses a slot waiting on a slot the plan lacks" $
            Reviewer.planted 1 (Placed (Locked Tests) ui [Slot tests api]) Work.empty
                `shouldBe` Left (SpanRefused (SpanGraph (Unknown (Slot tests api))))

        it
            "plants past the cap, which is the record's to refuse: 8, 24 and 80 live slots"
            $ ( length (Work.nodesOf Reviewer.kind (planted (groupsTo 81)))
              , [ Reviewer.pastCap fuel (plants count) Work.empty
                | (fuel, cap) <- [(Low, 8), (Balanced, 24), (Max, 80)]
                , count <- [cap, cap + 1]
                ]
              )
                `shouldBe` ( 81
                           ,
                               [ Nothing
                               , Just (PastCap 9 8)
                               , Nothing
                               , Just (PastCap 25 24)
                               , Nothing
                               , Just (PastCap 81 80)
                               ]
                           )

        it "counts the plan's live slots and a regroup's drops toward the cap" $
            let held = planted (groupsTo 8)
             in ( Reviewer.pastCap Low (plants 1) held
                , Reviewer.pastCap Low (Reviewer.planting wholeOnly [] [r 1 :| []] held) held
                )
                    `shouldBe` (Just (PastCap 9 8), Nothing)

        it "law: a plan past the cap at a Fuel is past it at every lower Fuel"
            . hedgehog
            $ do
                count <- forAll (Gen.integral (Range.constant 0 95))
                let past =
                        map (\fuel -> isJust (Reviewer.pastCap fuel (plants count) Work.empty)) [Low ..]
                cover 5 "past every cap" (and past)
                cover 5 "past some cap only" (or past && not (and past))
                past === sortOn Down past

    describe "duties" $ do
        it
            "law: at code and sensitive the Regressions steps run once wherever a regressions reviewer or a group is, by the lowest group without one; the one running them asks for the red-first test without a tests reviewer"
            . hedgehog
            $ do
                DutyPlan {tier, count, firstGroup, live} <- forAllDutyPlan
                origin <- forAll Gen.enumBounded
                let carrying duty = [slot | slot <- live, duty `elem` Reviewer.duties tier origin live slot]
                    onLane lane = [slot | slot <- live, slot.reviewer == LaneId lane]
                    running = onLane RegressionsLane <> carrying RegressionsSteps
                    atCode = do
                        length running
                            === (if null (onLane RegressionsLane) && count == 0 then 0 else 1)
                        map (.reviewer) (carrying RegressionsSteps)
                            === [GroupId firstGroup | null (onLane RegressionsLane), count > 0]
                        carrying RedFirstTest === (if null (onLane TestsLane) then running else [])
                case tier of
                    DocsOnly _ _ -> (carrying RegressionsSteps, carrying RedFirstTest) === ([], [])
                    Code _ -> atCode
                    Sensitive -> atCode

        it
            "law: at code and sensitive, a review that inherited its research from an engineer run has its lowest group check for unasked scope, and no other reviewer; any other review none"
            . hedgehog
            $ do
                DutyPlan {tier, count, firstGroup, live} <- forAllDutyPlan
                origin <- forAll Gen.enumBounded
                let checking =
                        [ slot.reviewer
                        | slot <- live
                        , UnaskedScope `elem` Reviewer.duties tier origin live slot
                        ]
                    underEngineer = case origin of
                        Inherited -> [GroupId firstGroup | count > 0]
                        Gathered -> []
                cover 5 "the lowest group checks" (not (null checking))
                case tier of
                    DocsOnly _ _ -> checking === []
                    Code _ -> checking === underEngineer
                    Sensitive -> checking === underEngineer

    describe "the shards that fit the cap" $ do
        it
            "law: a fresh plan of as many shards as fit plants within the cap, and one more shard past it"
            . hedgehog
            $ do
                fuel <- forAll Gen.enumBounded
                locked <- forAll genLocked
                groups <- forAll (Gen.integral (Range.linear 0 4))
                let groups' = [r n :| [] | n <- [1 .. groups]]
                    fit = Reviewer.shardsFit fuel locked groups'
                    -- One shard alone, or named shards and seams after them all.
                    plan count = allWhole $ case [Slot.Planned (shardId ("s" <> tshow n)) | n <- [1 .. count - 1]] of
                        [] -> (Slot.Planned (shardId "seams"), []) :| []
                        first : rest ->
                            fmap (,[]) (first :| rest)
                                <> ((Slot.Planned (shardId "seams"), first : rest) :| [])
                    past count =
                        isJust
                            ( Reviewer.pastCap
                                fuel
                                (Reviewer.planting (plan count) locked groups' Work.empty)
                                Work.empty
                            )
                cover 10 "several shards fit" (fit > 1)
                assert (fit == 0 || not (past fit))
                assert (past (fit + 1))

        it
            "counts 1 shard at Low for four lanes and a group, as 1 shard and seams plant 9"
            $ Reviewer.shardsFit
                Low
                [HouseRules, Blockers Standard, DataModel, Tests]
                [r 1 :| []]
                `shouldBe` 1

        it "counts none when one shard's lanes and groups are past the cap" $
            Reviewer.shardsFit
                Low
                [HouseRules, Blockers Standard, DataModel, Tests]
                [r n :| [] | n <- [1 .. 5]]
                `shouldBe` 0

    describe "the slots the await waits on" $ do
        let alone = planting [Placed (Locked Tests) api []]
        it
            "settles a slot that took its 4 workers as dropped, and waits on one with a worker left"
            $ map (fmap (Reviewer.unsettled Max) . endedTimes Low Failed alone) [4, 3]
                `shouldBe` [Right [], Right [Slot tests api]]
        it "counts a hand-over toward the slot's 4 workers, as a failure" $
            map (fmap (Reviewer.unsettled Low) . endedTimes Low HandedOver alone) [4, 3]
                `shouldBe` [Right [], Right [Slot tests api]]
        it "waits on a slot whose 4th worker still runs" $
            Reviewer.unsettled Low
                <$> ( endedTimes Low Failed alone 3
                        >>= Work.sent Reviewer.kind Low (Slot tests api) (Revision 1)
                    )
                `shouldBe` Right [Slot tests api]
        it "waits on a slot no worker was sent to, and settles one completed" $
            ( Reviewer.unsettled Low alone
            , Reviewer.unsettled Low
                <$> ( Work.sent Reviewer.kind Low (Slot tests api) (Revision 1) alone
                        >>= Work.ended Reviewer.kind (Slot tests api) (Revision 1) Completed
                    )
            )
                `shouldBe` ([Slot tests api], Right [])

    describe "the slots to send a worker to" $ do
        it "waits on its after slots until each finished or dropped" $
            let waiting =
                    planting
                        [ Placed (Locked Tests) api []
                        , Placed (group 1 [1]) api []
                        , Placed (Locked Tests) seams [Slot tests api, Slot (GroupId 1) api]
                        ]
                sendable = map placedSlot . Reviewer.sendable Low
                completed slot work =
                    Work.sent Reviewer.kind Low slot (Revision 1) work
                        >>= Work.ended Reviewer.kind slot (Revision 1) Completed
                freed =
                    Reviewer.dropped
                        (Slot (GroupId 1) api)
                        (fromRight' (completed (Slot tests api) waiting))
             in ( sendable waiting
                , sendable (fromRight' (completed (Slot tests api) waiting))
                , sendable <$> freed
                )
                    `shouldBe` ( [Slot tests api, Slot (GroupId 1) api]
                               , [Slot (GroupId 1) api]
                               , Right [Slot tests seams]
                               )

        it "frees the slots waiting on one that failed, and sends it no worker again" $
            let waiting =
                    planting
                        [Placed (Locked Tests) api [], Placed (Locked Tests) seams [Slot tests api]]
                sendable = map placedSlot . Reviewer.sendable Max
             in map (fmap sendable . endedTimes Max Failed waiting) [4, 3]
                    `shouldBe` [Right [Slot tests seams], Right [Slot tests api]]

        it "sends at most 24 at once, less those running" $
            let thirty = planted (groupsTo 30)
                running =
                    fromRight'
                        ( foldM
                            (\work n -> Work.sent Reviewer.kind Max (gid n) (Revision 1) work)
                            thirty
                            [1 .. 10]
                        )
             in map (length . Reviewer.sendable Max) [thirty, running]
                    `shouldBe` [24, 14]

        it "law: never more workers in flight than 24" . hedgehog $ do
            fuel <- forAll Gen.enumBounded
            count <- forAll (Gen.integral (Range.constant 1 80))
            sentTo <- forAll (Gen.subsequence [1 .. count])
            let work =
                    foldl
                        (\now n -> fromRight now (Work.sent Reviewer.kind fuel (gid n) (Revision 1) now))
                        (planted (groupsTo count))
                        sentTo
                inFlight = length (Reviewer.sendable fuel work) + length (Work.busy Reviewer.kind work)
            cover 10 "past 24 slots" (count > 24)
            assert (inFlight <= max 24 (length sentTo))

        it "law: a slot sent a worker is sendable no more while it runs" . hedgehog $ do
            fuel <- forAll Gen.enumBounded
            count <- forAll (Gen.integral (Range.constant 1 40))
            let work = planted (groupsTo count)
                listed = map placedSlot (Reviewer.sendable fuel work)
                started =
                    foldl
                        (\now slot -> fromRight now (Work.sent Reviewer.kind fuel slot (Revision 1) now))
                        work
                        listed
            assert (not (null listed))
            assert
                (all ((`notElem` listed) . placedSlot) (Reviewer.sendable fuel started))

        it "seeds only the lanes the plan lacks" $
            Reviewer.planting
                wholeOnly
                [Blockers Deep, Regressions, Tests]
                []
                (planted [Locked Regressions])
                `shouldBe` map
                    (ReviewerPlanted . wholeDiff . Locked)
                    [Blockers Deep, Tests]

        it
            "regroups: drops each live group, then numbers the new ones past every group the plan had"
            $ Reviewer.planting
                wholeOnly
                []
                [r 1 :| [], r 2 :| [r 3]]
                ( fromRight'
                    (Reviewer.dropped (gid 2) (planted [Locked Tests, group 1 [1], group 2 [2]]))
                )
                `shouldBe` [ ReviewerDropped g1
                           , ReviewerPlanted (wholeDiff (Grouped 3 (r 1 :| [])))
                           , ReviewerPlanted (wholeDiff (Grouped 4 (r 2 :| [r 3])))
                           ]

    describe "a reviewer's lifecycle" $ do
        it "is planned, running once a worker is sent, done once it completed" $
            let one = planted [Locked Tests]
                sent = fromRight' (Work.sent Reviewer.kind Low testsSlot (Revision 1) one)
                done = fromRight' (Work.ended Reviewer.kind testsSlot (Revision 1) Completed sent)
             in ( map (\work -> Reviewer.lifecycle Low work testsSlot) [one, sent, done]
                , Work.settled Reviewer.kind done
                , map
                    (\work -> Reviewer.reviewerLine Low work (wholeDiff (Locked Tests)))
                    [one, done]
                )
                    `shouldBe` ( [Planned, Running, Done]
                               , True
                               , ["tests (locked): planned", "tests (locked): done"]
                               )
        it "fails once its 4th worker ended with none completing it" $
            let failing =
                    scanl
                        (\work op -> fromRight' (op work))
                        (planted [Locked Tests])
                        ( concat
                            ( replicate
                                4
                                [ Reviewer.sent Low testsSlot
                                , Reviewer.ended testsSlot (NoHandback Nothing)
                                ]
                            )
                        )
             in ( map (\work -> Reviewer.lifecycle Low work testsSlot) (drop 6 failing)
                , Reviewer.reviewerLine Low (last failing) (wholeDiff (Locked Tests))
                , Reviewer.sent Low testsSlot (last failing)
                )
                    `shouldBe` ( [Planned, Running, Reviewer.Failed]
                               , "tests (locked): failed"
                               , Left (SpanRefused (OutOfAttempts testsSlot 4))
                               )

    describe "a slot's attempts" $
        it "counts a respawn while its worker runs as the slot's next attempt" $
            length . (`Work.attemptsOf` testsSlot)
                <$> ( Reviewer.sent Low testsSlot (planted [Locked Tests])
                        >>= Reviewer.sent Low testsSlot
                    )
                `shouldBe` Right 2

    describe "over the run's log" $ do
        it "folds plants and drops into the run's reviewers" $
            map placedSlot . Work.nodesOf Reviewer.kind . (.reviewers)
                <$> replay
                    g
                    ( logOf
                        ( Started start
                            :| [ ReviewerPlanted (wholeDiff (Locked (Blockers Deep)))
                               , ReviewerPlanted (wholeDiff (group 1 [1]))
                               , ReviewerPlanted (wholeDiff (group 2 [2]))
                               , ReviewerDropped g1
                               ]
                        )
                    )
                `shouldBe` Right [whole BlockersLane, gid 2]

        it "replays an older log planted past today's cap" $
            length . Work.nodesOf Reviewer.kind . (.reviewers)
                <$> replay
                    g
                    ( logOf
                        ( Started start
                            :| [ReviewerPlanted (wholeDiff (group n [1])) | n <- [1 .. 100]]
                        )
                    )
                `shouldBe` Right 100

        it "refuses a drop of a locked reviewer" $
            (.reviewers)
                <$> replay
                    g
                    ( logOf
                        ( Started start
                            :| [ ReviewerPlanted (wholeDiff (Locked Regressions))
                               , ReviewerDropped (whole RegressionsLane)
                               ]
                        )
                    )
                `shouldBe` Left (ReviewerRefused (KeptLocked (whole RegressionsLane)))

    describe "a record naming a slot" $ do
        it "is refused for a slot the plan lacks, once the plan holds one" $
            map
                (Reviewer.unplanned (Slot tests api))
                [planted [Locked Tests], Work.empty]
                `shouldBe` [Just (SpanRefused (SpanGraph (Unknown (Slot tests api)))), Nothing]

        it "is taken by the fold, which skips a span of a slot the plan lacks" $
            Reviewer.sent Low (Slot tests api) (planted [Locked Tests])
                `shouldBe` Right (planted [Locked Tests])

    it
        "law: a worker's spawn or hand-back recorded twice, by a hook or the lead, is recorded once"
        . hedgehog
        $ do
            fuel <- forAll Gen.enumBounded
            ops <- forAll (Gen.list (Range.linear 1 40) genOp)
            reviewer <- forAll (Gen.element (take 4 slots))
            told <- forAll (Told <$> Gen.enumBounded)
            let work =
                    foldl
                        (\now (n, op) -> fromRight now (operated fuel n op now))
                        Work.empty
                        (zip [1 ..] ops)
                spawn = Reviewer.moved fuel reviewer ReviewerSent
                handback = Reviewer.moved fuel reviewer (ReviewerHandedBack told Nothing)
                spanStart = Reviewer.sent fuel reviewer
                spanEnd = Reviewer.ended reviewer (WithHandback told "")
            cover 10 "a spawn taken" (isRight (spawn work))
            cover 5 "a hand-back taken" (isRight (spawn work >>= handback))
            sameWhereReached (spawn work) (spawn work >>= spawn)
            {- The lead's record after a span holds. Each span is a worker of its
            own, so a span after the lead's record is not checked: the lead
            records a spawn only when its hook missed it. The fold skips a span
            on a slot the plan lacks, which the lead's record refuses. -}
            sameWhereReached (spawn work >> spanStart work) (spanStart work >>= spawn)
            sameWhereReached
                (spawn work >>= handback)
                (spawn work >>= handback >>= handback)
            sameWhereReached (spawn work >>= handback) (spawn work >>= handback >>= spanEnd)
            sameWhereReached (spawn work >>= handback) (spawn work >>= spanEnd >>= handback)
            -- The agent's stop after the lead piped its hand-back in.
            sameWhereReached
                (spawn work >>= handback)
                (spawn work >>= handback >>= Reviewer.ended reviewer (NoHandback Nothing))

    it
        "law: once a slot frees those waiting on it, no later operation holds them again"
        . hedgehog
        $ do
            fuel <- forAll Gen.enumBounded
            ops <- forAll (Gen.list (Range.linear 1 40) genOp)
            let trail =
                    scanl
                        (\work (n, op) -> fromRight work (operated fuel n op work))
                        Work.empty
                        (zip [1 ..] ops)
                freedIn work = Set.fromList (filter (Work.enabled Reviewer.kind work) slots)
            cover 10 "a slot freed" (not (all (Set.null . freedIn) trail))
            [ (before, after)
              | (before, after) <- zip (map freedIn trail) (drop 1 (map freedIn trail))
              , not (before `Set.isSubsetOf` after)
              ]
                === []

    it "law: no sequence of operations drops a locked reviewer once planted"
        . hedgehog
        $ do
            fuel <- forAll Gen.enumBounded
            ops <- forAll (Gen.list (Range.linear 1 40) genOp)
            let trail =
                    scanl
                        (\work (n, op) -> fromRight work (operated fuel n op work))
                        Work.empty
                        (zip [1 ..] ops)
            cover 10 "a locked drop tried" (any lockedDrop ops)
            cover 10 "a regroup" (any regroup ops)
            lockedKept trail

    it
        "law: a slot takes at most 4 workers, its count never drops, and once failed it stays failed"
        . hedgehog
        $ do
            fuel <- forAll Gen.enumBounded
            ops <- forAll (Gen.list (Range.linear 10 80) genAttemptOp)
            let trail =
                    scanl
                        (\work (n, op) -> fromRight work (operated fuel n op work))
                        (planted [Locked Tests, group 1 [1]])
                        (zip [1 ..] ops)
                pairs = zip trail (drop 1 trail)
                attempts work slot = length (Work.attemptsOf work slot)
                failedIn work slot = Reviewer.lifecycle fuel work slot == Reviewer.Failed
                twoSlots = [testsSlot, g1]
            cover
                10
                "a slot took 4 workers"
                (any (\slot -> attempts (last trail) slot == 4) twoSlots)
            cover 5 "a slot failed" (any (failedIn (last trail)) twoSlots)
            cover 5 "a respawn while a worker runs" (any respawnsRunning (zip trail ops))
            ( [ (slot, attempts work slot)
                | work <- trail
                , slot <- twoSlots
                , attempts work slot > 4
                ]
                , [ slot
                  | (before, after) <- pairs
                  , slot <- twoSlots
                  , attempts after slot < attempts before slot
                  ]
                , [ slot
                  | (before, after) <- pairs
                  , slot <- twoSlots
                  , failedIn before slot
                  , not (failedIn after slot)
                  ]
                )
                === ([], [], [])

-- | Two works alike, where both are reached.
sameWhereReached ::
    Either Reviewer.Refusal ReviewerWork ->
    Either Reviewer.Refusal ReviewerWork ->
    PropertyT IO ()
sameWhereReached once twice = case once of
    Right _ -> twice === once
    Left _ -> pure ()

-- | Each work in the trail keeps the locked reviewers the one before held.
lockedKept :: [ReviewerWork] -> PropertyT IO ()
lockedKept trail =
    [ (before, after)
    | (before, after) <- zip (map lockedIn trail) (drop 1 (map lockedIn trail))
    , not (before `Set.isSubsetOf` after)
    ]
        === []
  where
    lockedIn work =
        Set.fromList
            [ placedSlot node
            | node@Placed {reviewer = Locked _} <- Work.nodesOf Reviewer.kind work
            ]

-- | One operation on the reviewers, as a lead's or a hook's event makes it.
data Op
    = Plant Placed
    | Drop Slot
    | Regroup [NonEmpty RequirementId]
    | Send Slot
    | End Slot Ending
    | Halt Slot
    | -- | A worker's span started on the slot: its hook's record.
      Start Slot
    | -- | A worker's span ended so: its hook's record.
      Stop Slot SpanEnding
    | -- | The lead's session started afresh.
      Restart
    deriving stock (Show)

-- | An op on a few slots, so plants wait on slots planted before, and ops meet them.
genOp :: Gen Op
genOp =
    Gen.frequency
        [
            ( 3
            , Plant
                <$> (Placed <$> genSmallReviewer <*> genSmallShard <*> Gen.subsequence (take 3 slots))
            )
        , (3, Drop <$> genId)
        , (1, Regroup <$> Gen.list (Range.linear 1 3) genGroup)
        , (2, Send <$> genId)
        , (2, End <$> genId <*> Gen.element [Completed, Failed, HandedOver, Halted])
        , (1, Halt <$> genId)
        ]
  where
    genId = Gen.element slots
    genGroup =
        Gen.nonEmpty
            (Range.linear 1 3)
            (requirementId <$> Gen.integral (Range.linear 1 5))

{- | An op on a worker of the tests lane's or group 1's slot on the whole
diff, by its hook or the lead: a start or a respawn, a hand-back, a failure,
a stop or a restart.
-}
genAttemptOp :: Gen Op
genAttemptOp =
    Gen.frequency
        [ (4, Start <$> genId)
        , (1, Send <$> genId)
        , (3, Stop <$> genId <*> genSpanEnding)
        , (1, End <$> genId <*> Gen.element [Completed, Failed, HandedOver, Halted])
        , (1, Halt <$> genId)
        , (1, pure Restart)
        ]
  where
    genId = Gen.element [testsSlot, g1]
    -- A hand-back mostly not READY, so a slot spends its workers.
    genSpanEnding =
        Gen.frequency
            [ (1, (`WithHandback` "") . Told <$> Gen.enumBounded)
            , (2, pure (NoHandback Nothing))
            , (1, pure (NoHandback (Just "done")))
            ]

-- | Whether the op starts a worker on a slot whose worker runs.
respawnsRunning :: (ReviewerWork, Op) -> Bool
respawnsRunning = \case
    (work, Start slot) -> Work.spanning work slot
    (_, Plant _) -> False
    (_, Drop _) -> False
    (_, Regroup _) -> False
    (_, Send _) -> False
    (_, End _ _) -> False
    (_, Halt _) -> False
    (_, Stop _ _) -> False
    (_, Restart) -> False

-- | The op on the reviewers at seq @n@: a regroup's events folded in order, refused whole if one is.
operated ::
    Fuel -> Natural -> Op -> ReviewerWork -> Either Reviewer.Refusal ReviewerWork
operated fuel n op work = case op of
    Plant placed -> Reviewer.planted n placed work
    Drop reviewer -> Reviewer.dropped reviewer work
    Regroup groups -> foldM eventOf work (Reviewer.planting wholeOnly [] groups work)
    Send reviewer ->
        spanned
            (Work.sent Reviewer.kind fuel reviewer (Work.versionOf work reviewer) work)
    End reviewer ending ->
        spanned
            (Work.ended Reviewer.kind reviewer (Work.versionOf work reviewer) ending work)
    Halt reviewer ->
        spanned
            (either (Left . SpanGraph) Right (Work.halt Reviewer.kind reviewer work))
    Start reviewer -> Reviewer.sent fuel reviewer work
    Stop reviewer ending -> Reviewer.ended reviewer ending work
    Restart -> Right (Work.restarted work)
  where
    spanned = either (Left . SpanRefused) Right
    eventOf now = \case
        ReviewerPlanted placed -> Reviewer.planted n placed now
        ReviewerDropped reviewer -> Reviewer.dropped reviewer now
        other -> error ("a regroup logs reviewers' events only: " <> show other)

lockedDrop :: Op -> Bool
lockedDrop = \case
    Drop Slot {reviewer = LaneId _} -> True
    Drop Slot {reviewer = GroupId _} -> False
    Plant _ -> False
    Regroup _ -> False
    Send _ -> False
    End _ _ -> False
    Halt _ -> False
    Start _ -> False
    Stop _ _ -> False
    Restart -> False

regroup :: Op -> Bool
regroup = \case
    Regroup _ -> True
    Plant _ -> False
    Drop _ -> False
    Send _ -> False
    End _ _ -> False
    Halt _ -> False
    Start _ -> False
    Stop _ _ -> False
    Restart -> False

-- | The reviewers planted in order on the whole diff, from an empty plan.
planted :: [Reviewer] -> ReviewerWork
planted = planting . map wholeDiff

-- | The slots planted in order from an empty plan.
planting :: [Placed] -> ReviewerWork
planting =
    fromRight'
        . foldM (\work (n, placed) -> Reviewer.planted n placed work) Work.empty
        . zip [1 ..]

-- | The work after this many workers on the tests lane's slot on @api@, each sent at version 1 and ended so.
endedTimes ::
    Fuel -> Ending -> ReviewerWork -> Int -> Either (SpanRefusal Slot) ReviewerWork
endedTimes fuel ending work times =
    foldM
        ( \before () ->
            Work.sent Reviewer.kind fuel (Slot tests api) (Revision 1) before
                >>= Work.ended Reviewer.kind (Slot tests api) (Revision 1) ending
        )
        work
        (replicate times ())

-- | Groups 1 to @n@, each of one requirement.
groupsTo :: Natural -> [Reviewer]
groupsTo n = [group k [k] | k <- [1 .. n]]

-- | The events planting groups 1 to @n@ on the whole diff.
plants :: Natural -> [Event]
plants = map (ReviewerPlanted . wholeDiff) . groupsTo

-- | The few slots 'genOp' draws: two lanes and two groups, on the whole diff first, then two shards.
slots :: [Slot]
slots =
    [ Slot reviewer shard
    | shard <- [WholeDiff, api, seams]
    , reviewer <- [LaneId TestsLane, LaneId DataModelLane, GroupId 1, GroupId 2]
    ]

{- | A review's tier and the live slots of its plan: the locked reviewers the
seed rule gives at that tier, and @count@ groups numbered from @firstGroup@,
as a regroup leaves them, shuffled.
-}
data DutyPlan = DutyPlan {tier :: Tier, count :: Natural, firstGroup :: Natural, live :: [Slot]}

forAllDutyPlan :: PropertyT IO DutyPlan
forAllDutyPlan = do
    fuel <- forAll Gen.enumBounded
    tier <- forAll genTier
    facts <- forAll genFacts
    count <- forAll (Gen.integral (Range.linear 0 5))
    firstGroup <- forAll (Gen.integral (Range.linear 1 5))
    live <-
        forAll
            ( Gen.shuffle
                ( [ whole (laneOf lane)
                  | lane <- toList (lockedReviewers fuel tier facts (GroupCount count))
                  ]
                    <> [Slot (GroupId n) WholeDiff | n <- take (fromIntegral count) [firstGroup ..]]
                )
            )
    pure DutyPlan {tier, count, firstGroup, live}

-- | A review's locked reviewers: one or more, in the order the lanes run.
genLocked :: Gen [LockedReviewer]
genLocked =
    Gen.filter
        (not . null)
        ( Gen.subsequence
            [HouseRules, Blockers Standard, Regressions, DataModel, Tests]
        )

genSmallReviewer :: Gen Reviewer
genSmallReviewer =
    Gen.element [Locked Tests, Locked DataModel, group 1 [1], group 2 [2]]

genSmallShard :: Gen ShardRef
genSmallShard = Gen.frequency [(4, pure WholeDiff), (1, pure api), (1, pure seams)]

-- | A slot on the whole diff or a planned shard, the shard's id holding @ at times.
genSlot :: Gen Slot
genSlot =
    Slot . reviewerId
        <$> genReviewer
        <*> Gen.choice
            [ genShardRef
            , Slot.Planned . shardId
                <$> Gen.text (Range.linear 1 8) (Gen.element ['a', 'z', '@', '-', '.', '0'])
            ]

{- | The slot of a lane's reviewer on the whole diff.
| A review's shards when it plans none: the whole diff alone.
-}
wholeOnly :: NonEmpty OrderedShard
wholeOnly = allWhole ((WholeDiff, []) :| [])

-- | Shards in plan order, each after its shards, all of 'Whole' scope.
allWhole :: NonEmpty (ShardRef, [ShardRef]) -> NonEmpty OrderedShard
allWhole = fmap (\(shard, after) -> OrderedShard shard Whole after)

whole :: Lane -> Slot
whole lane = Slot (LaneId lane) WholeDiff

-- | Group @n@'s slot on the whole diff.
gid :: Natural -> Slot
gid n = Slot (GroupId n) WholeDiff

g1 :: Slot
g1 = gid 1

api, ui, db, seams :: ShardRef
api = Slot.Planned (shardId "api")
ui = Slot.Planned (shardId "ui")
db = Slot.Planned (shardId "db")
seams = Slot.Planned (shardId "seams")

group :: Natural -> [Natural] -> Reviewer
group n requirements = case map r requirements of
    first' : rest -> Grouped n (first' :| rest)
    [] -> error "a group reviews one requirement at least"

tests, dataModel, houseRules :: ReviewerId
tests = LaneId TestsLane
dataModel = LaneId DataModelLane
houseRules = LaneId HouseRulesLane

-- | The slot of the tests lane's reviewer on the whole diff.
testsSlot :: Slot
testsSlot = Slot tests WholeDiff

r :: Natural -> RequirementId
r = requirementId

fromRight' :: (Show e) => Either e a -> a
fromRight' = either (error . show) id
