{- | A review run's reviewers: locked ones the kernel's rule seeds and no
drop removes, group ones a regroup replaces under fresh ids, and each
reviewer's lifecycle off its workers.
-}
module State.Run.Work.ReviewerSpec (spec) where

import Control.Monad (foldM)
import Data.Either (fromRight, isRight)
import Data.Function ((&))
import Data.List.NonEmpty (NonEmpty (..))
import Data.Set qualified as Set
import Hedgehog (Gen, PropertyT, cover, forAll, (===))
import Hedgehog.Gen qualified as Gen
import Hedgehog.Range qualified as Range
import Numeric.Natural (Natural)
import State.Category.Flow (AgentRole (..))
import State.Category.Fuel (Fuel (..))
import State.Requirement.Id (RequirementId)
import State.Review.Reviewer (
    Depth (..),
    Lane (..),
    LockedReviewer (..),
    Reviewer (..),
    ReviewerId (..),
    parseReviewerId,
    reviewerId,
    reviewerIdText,
 )
import State.Run.Event (
    Event (ReviewerDropped, ReviewerPlanted, Started),
    ReviewerMove (..),
    SpanEnding (..),
 )
import State.Run.EventGen (genReviewer, logOf, requirementId, start)
import State.Run.Fold (Refusal (ReviewerRefused), RunState (..), replay)
import State.Run.RunGen (g)
import State.Run.Work (
    Ending (..),
    Refusal (..),
    Revision (..),
    SpanRefusal (..),
 )
import State.Run.Work qualified as Work
import State.Run.Work.Reviewer (Lifecycle (..), Refusal (..), ReviewerWork)
import State.Run.Work.Reviewer qualified as Reviewer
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

        it
            "runs a lane's reviewer as the lane's role and a group's as the requirement reviewer"
            $ map
                Reviewer.roleOf
                [LaneId BlockersLane, LaneId DataModelLane, LaneId ScreamLane, GroupId 2]
                `shouldBe` map
                    AgentRole
                    [ "blockers-reviewer"
                    , "data-model-reviewer"
                    , "scream-reviewer"
                    , "requirement-reviewer"
                    ]

    describe "a drop" $ do
        it "refuses a locked reviewer, planted or not" $
            map
                (Reviewer.dropped (LaneId BlockersLane))
                [Work.empty, planted [Locked (Blockers Standard)]]
                `shouldBe` replicate 2 (Left (KeptLocked (LaneId BlockersLane)))

        it "takes a group's reviewer out, and its id is never planted again" $
            ( planted [group 1 [1]]
                & Reviewer.dropped (GroupId 1)
                >>= Reviewer.planted Low 2 (group 1 [2])
            )
                `shouldBe` Left (SpanRefused (SpanGraph (Dropped (GroupId 1))))

        it "refuses while the group reviewer's worker runs unstopped" $
            ( Work.sent Reviewer.kind Low (GroupId 1) (Revision 1) (planted [group 1 [1]])
                & either (error . show) (Reviewer.dropped (GroupId 1))
            )
                `shouldBe` Left (SpanRefused (Unstopped (GroupId 1)))

    describe "planting" $ do
        it "refuses a lane planted already, whatever its depth" $
            Reviewer.planted
                Low
                2
                (Locked (Blockers Deep))
                (planted [Locked (Blockers Standard)])
                `shouldBe` Left (SpanRefused (SpanGraph (Exists (LaneId BlockersLane))))

        it "refuses past the plan's cap of live reviewers at the run's Fuel" $
            foldM
                (\work n -> Reviewer.planted Low n (group n [n]) work)
                Work.empty
                [1 .. 8]
                `shouldBe` Left (SpanRefused (Full 7))

        it "seeds only the lanes the plan lacks" $
            Reviewer.seeding
                [Blockers Deep, Regressions, Tests]
                (planted [Locked Regressions])
                `shouldBe` [ReviewerPlanted (Locked (Blockers Deep)), ReviewerPlanted (Locked Tests)]

        it
            "regroups: drops each live group, then numbers the new ones past every group the plan had"
            $ Reviewer.regrouped
                [r 1 :| [], r 2 :| [r 3]]
                ( fromRight'
                    (Reviewer.dropped (GroupId 2) (planted [Locked Tests, group 1 [1], group 2 [2]]))
                )
                `shouldBe` [ ReviewerDropped (GroupId 1)
                           , ReviewerPlanted (Grouped 3 (r 1 :| []))
                           , ReviewerPlanted (Grouped 4 (r 2 :| [r 3]))
                           ]

    describe "a reviewer's lifecycle" $
        it "is planned, running once a worker is sent, done once it completed" $
            let one = planted [Locked Tests]
                sent = fromRight' (Work.sent Reviewer.kind Low tests (Revision 1) one)
                done = fromRight' (Work.ended Reviewer.kind tests (Revision 1) Completed sent)
             in ( map (`Reviewer.lifecycle` tests) [one, sent, done]
                , Work.settled Reviewer.kind done
                , map (`Reviewer.reviewerLine` Locked Tests) [one, done]
                )
                    `shouldBe` ( [Planned, Running, Done]
                               , True
                               , ["tests (locked): planned", "tests (locked): done"]
                               )

    describe "over the run's log" $ do
        it "folds plants and drops into the run's reviewers" $
            map reviewerId . Work.nodesOf Reviewer.kind . (.reviewers)
                <$> replay
                    g
                    ( logOf
                        ( Started start
                            :| [ ReviewerPlanted (Locked (Blockers Deep))
                               , ReviewerPlanted (group 1 [1])
                               , ReviewerPlanted (group 2 [2])
                               , ReviewerDropped (GroupId 1)
                               ]
                        )
                    )
                `shouldBe` Right [LaneId BlockersLane, GroupId 2]

        it "refuses a drop of a locked reviewer" $
            (.reviewers)
                <$> replay
                    g
                    ( logOf
                        ( Started start
                            :| [ReviewerPlanted (Locked Regressions), ReviewerDropped (LaneId RegressionsLane)]
                        )
                    )
                `shouldBe` Left (ReviewerRefused (KeptLocked (LaneId RegressionsLane)))

    it
        "law: a worker's spawn or hand-back recorded twice, by a hook or the lead, is recorded once"
        . hedgehog
        $ do
            fuel <- forAll Gen.enumBounded
            ops <- forAll (Gen.list (Range.linear 1 40) genOp)
            reviewer <- forAll (reviewerId <$> genReviewer)
            word <- forAll Gen.enumBounded
            let work =
                    foldl
                        (\now (n, op) -> fromRight now (operated fuel n op now))
                        Work.empty
                        (zip [1 ..] ops)
                spawn = Reviewer.moved fuel reviewer ReviewerSent
                handback = Reviewer.moved fuel reviewer (ReviewerHandedBack word Nothing)
                spanStart = Reviewer.sent fuel reviewer
                spanEnd = Reviewer.ended reviewer (WithHandback word "")
            cover 10 "a spawn taken" (isRight (spawn work))
            cover 5 "a hand-back taken" (isRight (spawn work >>= handback))
            sameWhereReached (spawn work) (spawn work >>= spawn)
            sameWhereReached (spawn work) (spawn work >>= spanStart)
            sameWhereReached (spawn work) (spanStart work >>= spawn)
            sameWhereReached
                (spawn work >>= handback)
                (spawn work >>= handback >>= handback)
            sameWhereReached (spawn work >>= handback) (spawn work >>= handback >>= spanEnd)
            sameWhereReached (spawn work >>= handback) (spawn work >>= spanEnd >>= handback)
            -- The agent's stop after the lead piped its hand-back in.
            sameWhereReached
                (spawn work >>= handback)
                (spawn work >>= handback >>= Reviewer.ended reviewer NoHandback)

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
            [reviewerId node | node@(Locked _) <- Work.nodesOf Reviewer.kind work]

-- | One operation on the reviewers, as a lead's or a hook's event makes it.
data Op
    = Plant Reviewer
    | Drop ReviewerId
    | Regroup [NonEmpty RequirementId]
    | Send ReviewerId
    | End ReviewerId Ending
    | Halt ReviewerId
    deriving stock (Show)

genOp :: Gen Op
genOp =
    Gen.frequency
        [ (3, Plant <$> genReviewer)
        , (3, Drop <$> genId)
        , (1, Regroup <$> Gen.list (Range.linear 1 3) genGroup)
        , (2, Send <$> genId)
        , (2, End <$> genId <*> Gen.element [Completed, Failed, HandedOver, Halted])
        , (1, Halt <$> genId)
        ]
  where
    genId = reviewerId <$> genReviewer
    genGroup =
        Gen.nonEmpty
            (Range.linear 1 3)
            (requirementId <$> Gen.integral (Range.linear 1 5))

-- | The op on the reviewers at seq @n@: a regroup's events folded in order, refused whole if one is.
operated ::
    Fuel -> Natural -> Op -> ReviewerWork -> Either Reviewer.Refusal ReviewerWork
operated fuel n op work = case op of
    Plant reviewer -> Reviewer.planted fuel n reviewer work
    Drop reviewer -> Reviewer.dropped reviewer work
    Regroup groups -> foldM eventOf work (Reviewer.regrouped groups work)
    Send reviewer ->
        spanned
            (Work.sent Reviewer.kind fuel reviewer (Work.versionOf work reviewer) work)
    End reviewer ending ->
        spanned
            (Work.ended Reviewer.kind reviewer (Work.versionOf work reviewer) ending work)
    Halt reviewer ->
        spanned
            (either (Left . SpanGraph) Right (Work.halt Reviewer.kind reviewer work))
  where
    spanned = either (Left . SpanRefused) Right
    eventOf now = \case
        ReviewerPlanted reviewer -> Reviewer.planted fuel n reviewer now
        ReviewerDropped reviewer -> Reviewer.dropped reviewer now
        other -> error ("a regroup logs reviewers' events only: " <> show other)

lockedDrop :: Op -> Bool
lockedDrop = \case
    Drop (LaneId _) -> True
    Drop (GroupId _) -> False
    Plant _ -> False
    Regroup _ -> False
    Send _ -> False
    End _ _ -> False
    Halt _ -> False

regroup :: Op -> Bool
regroup = \case
    Regroup _ -> True
    Plant _ -> False
    Drop _ -> False
    Send _ -> False
    End _ _ -> False
    Halt _ -> False

-- | The reviewers planted in order from an empty plan, at Max so no cap refuses.
planted :: [Reviewer] -> ReviewerWork
planted =
    fromRight'
        . foldM (\work (n, reviewer) -> Reviewer.planted Max n reviewer work) Work.empty
        . zip [1 ..]

group :: Natural -> [Natural] -> Reviewer
group n requirements = case map r requirements of
    first' : rest -> Grouped n (first' :| rest)
    [] -> error "a group reviews one requirement at least"

tests :: ReviewerId
tests = LaneId TestsLane

r :: Natural -> RequirementId
r = requirementId

fromRight' :: (Show e) => Either e a -> a
fromRight' = either (error . show) id
