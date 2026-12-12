{- | The run's requirements: ids the kernel allocates and never takes again,
a text change as the next version, a drop as a tombstone, and the file
@state requirements@ prints.
-}
module State.RequirementSpec (spec) where

import Control.Monad (foldM)
import Data.Either (fromRight, isRight)
import Data.Foldable (for_, toList)
import Data.List (genericLength, nub, sort)
import Data.List.NonEmpty (NonEmpty (..))
import Data.Map.Strict qualified as Map
import Data.Set qualified as Set
import Data.Text (Text)
import Hedgehog (Gen, PropertyT, cover, forAll, (===))
import Hedgehog qualified
import Hedgehog.Gen qualified as Gen
import Hedgehog.Range qualified as Range
import Numeric.Natural (Natural)
import State.Category.Fuel (PerFuel (..), atFuel, monotone)
import State.Requirement (
    Refusal (..),
    Requirement (..),
    RequirementId,
    Requirements,
    Source (Plan),
    Version (..),
    Versioned (..),
 )
import State.Requirement qualified as Requirement
import State.Run.Event (
    Event (..),
    Judgement (..),
    Label (..),
    Picks (..),
    VerdictKey (..),
 )
import State.Run.EventGen (
    genFixProblem,
    genNonBlank,
    genRequirement,
    logOf,
    requirementId,
    start,
    titled,
 )
import State.Run.Fold (Refusal (RequirementRefused), RunState (..), replay)
import State.Run.RunGen (g)
import State.Step.Artifact (NonBlank)
import Test.Hspec (Spec, describe, it, shouldBe)
import Test.Hspec.Hedgehog (hedgehog)

spec :: Spec
spec = describe "requirements" $ do
    describe "ids" $ do
        it "allocates R1 first, then one past the highest taken" $
            map
                Requirement.nextId
                [Requirement.empty, edited [add "a"], edited [add "a", add "b", drop' 2]]
                `shouldBe` [r 1, r 2, r 3]

        it "reads an id back as it spells it, and no other spelling" $
            map Requirement.parseRequirementId ["R1", "R12", "R0", "R01", "r1", "R", "R1x"]
                `shouldBe` [Just (r 1), Just (r 12), Nothing, Nothing, Nothing, Nothing, Nothing]

        it "refuses an add under an id taken already, a dropped one's included" $
            map
                (Requirement.added (r 1) (plan "c"))
                [edited [add "a"], edited [add "a", drop' 1]]
                `shouldBe` [Left (Taken (r 1)), Left (Taken (r 1))]

    describe "change" $ do
        it "makes the text the next version, keeping the source" $
            Requirement.live <$> Requirement.changed (r 1) (titled "b") (edited [add "a"])
                `shouldBe` Right [(r 1, Versioned (Version 2) (plan "b"))]

        it "leaves the requirements as they are for the text it has already" $
            Requirement.changed (r 1) (titled "a") (edited [add "a"])
                `shouldBe` Right (edited [add "a"])

        it "refuses an id the run never took" $
            Requirement.changed (r 2) (titled "b") (edited [add "a"])
                `shouldBe` Left (Unknown (r 2))

        it "refuses a dropped requirement" $
            Requirement.changed (r 1) (titled "b") (edited [add "a", drop' 1])
                `shouldBe` Left (Dropped (r 1))

    describe "drop" $ do
        it "leaves the live requirements without it" $
            map fst . Requirement.live
                <$> Requirement.dropped (r 1) (edited [add "a", add "b"])
                `shouldBe` Right [r 2]

        it "leaves the requirements as they are for one dropped already" $
            Requirement.dropped (r 1) (edited [add "a", drop' 1])
                `shouldBe` Right (edited [add "a", drop' 1])

        it "refuses an id the run never took" $
            Requirement.dropped (r 1) Requirement.empty `shouldBe` Left (Unknown (r 1))

    describe "the file the review-lead reads" $ do
        it "is a line per live requirement, by id, with its version" $
            Requirement.markdown
                (edited [add "a", add "b", add "c", change 1 "a2", drop' 2])
                `shouldBe` "- R1 (v2): a2\n- R3 (v1): c\n"

        it "says no requirements when none is live" $
            map
                Requirement.markdown
                [Requirement.empty, edited [add "a", drop' 1]]
                `shouldBe` ["no requirements\n", "no requirements\n"]

    describe "a review's judgement read against the requirements" $ do
        it "keeps its rows and the verdict on each live requirement at its version now" $
            Requirement.judgedAgainst
                (edited [add "a", add "b", change 2 "b2", add "c", drop' 3])
                ( Picks
                    (Set.singleton (Label "B1"))
                    ( Map.fromList
                        [ (Keyed (r 1) (Version 1), Met)
                        , (Keyed (r 2) (Version 1), Met)
                        , (Keyed (r 2) (Version 2), NotMet)
                        , (Keyed (r 3) (Version 1), Met)
                        ]
                    )
                )
                `shouldBe` Right
                    ( Requirement.Judged
                        (Set.singleton (Label "B1"))
                        (Map.fromList [(r 1, Met), (r 2, NotMet)])
                    )

        it
            "refuses one lacking a verdict on a live requirement, or judging it at an older version"
            $ Requirement.judgedAgainst
                (edited [add "a", add "b", add "c", change 3 "c2"])
                ( Picks
                    Set.empty
                    ( Map.fromList
                        [(Keyed (r 1) (Version 1), Met), (Keyed (r 3) (Version 1), Met)]
                    )
                )
                `shouldBe` Left (r 2 :| [r 3])

    describe "over the run's log" $ do
        it "folds adds, changes and drops into the run's requirements" $
            Requirement.markdown . (.requirements)
                <$> replay
                    g
                    ( logOf
                        ( Started start
                            :| [ RequirementAdded (r 1) (plan "a")
                               , RequirementAdded (r 2) (plan "b")
                               , RequirementChanged (r 2) (titled "b2")
                               , RequirementDropped (r 1)
                               ]
                        )
                    )
                `shouldBe` Right "- R2 (v2): b2\n"

        it "refuses a change of a dropped requirement" $
            Requirement.markdown . (.requirements)
                <$> replay
                    g
                    ( logOf
                        ( Started start
                            :| [ RequirementAdded (r 1) (plan "a")
                               , RequirementDropped (r 1)
                               , RequirementChanged (r 1) (titled "b")
                               ]
                        )
                    )
                `shouldBe` Left (RequirementRefused (Dropped (r 1)))

    describe "laws" $ do
        it "ids: no add takes an id taken before, whatever was dropped" . hedgehog $ do
            edits <- forAll (Gen.list (Range.linear 1 30) genEdit)
            let ids = addedIds edits
            cover 20 "an add after a drop" (addsAfterDrop edits)
            nub ids === ids

        it "version: a change bumps the version exactly when the text differs"
            . hedgehog
            $ do
                edits <- forAll (Gen.list (Range.linear 1 20) genEdit)
                let before = lenient edits
                case Requirement.live before of
                    [] -> pure ()
                    live -> do
                        (rid, Versioned (Version n) requirement) <- forAll (Gen.element live)
                        text <- forAll (Gen.choice [pure requirement.text, genNonBlank])
                        let same = text == requirement.text
                        cover 10 "the same text" same
                        cover 10 "a new text" (not same)
                        (lookup rid . Requirement.live <$> Requirement.changed rid text before)
                            === if same
                                then Right (Just (Versioned (Version n) requirement))
                                else
                                    Right (Just (Versioned (Version (n + 1)) (Requirement requirement.source text)))

        it
            "totality: a pick lacks exactly the live requirements it judges at no version now; stale and legacy verdicts never count"
            . hedgehog
            $ do
                requirements <- lenient <$> forAll (Gen.list (Range.linear 0 20) genEdit)
                let live = Requirement.live requirements
                judged <- forAll (Gen.subsequence (map fst live))
                legacy <-
                    forAll
                        (Gen.list (Range.linear 0 2) (Legacy <$> Gen.element ["R1", "tests pass"]))
                let current = [Keyed rid versioned.version | (rid, versioned) <- live, rid `elem` judged]
                    stale =
                        [ Keyed rid (Version older)
                        | (rid, Versioned (Version n) _) <- live
                        , older <- [1 .. n - 1]
                        ]
                cover 10 "total" (length judged == length live)
                cover 10 "a live requirement unjudged" (length judged < length live)
                cover 10 "a stale verdict" (not (null stale))
                Requirement.totality requirements (Set.fromList (current <> stale <> legacy))
                    === [rid | (rid, _) <- live, rid `notElem` judged]

        it
            "judgement: read against the requirements, it judges exactly the live ones, or names those it lacks"
            . hedgehog
            $ do
                requirements <- lenient <$> forAll (Gen.list (Range.linear 0 20) genEdit)
                let live = Requirement.live requirements
                judged <- forAll (Gen.subsequence live)
                verdicts <-
                    forAll
                        ( traverse
                            (\(rid, versioned) -> (Keyed rid versioned.version,) <$> Gen.enumBounded)
                            judged
                        )
                let total = length judged == length live
                cover 10 "total" total
                cover 10 "a live requirement unjudged" (not total)
                case Requirement.judgedAgainst requirements (Picks Set.empty (Map.fromList verdicts)) of
                    Right result -> do
                        Hedgehog.assert total
                        Map.keys result.verdicts === map fst live
                    Left unjudged ->
                        toList unjudged === [rid | (rid, _) <- live, rid `notElem` map fst judged]

        describe
            "partition: groups are accepted iff each element sits in exactly one, no other member in any, and by cappedPartition iff within the cap too"
            $ do
                it "of the live requirements, by their ids" . hedgehog $
                    partitionLaw
                        ( map fst . Requirement.live . lenient
                            <$> Gen.list (Range.linear 0 12) genEdit
                        )
                        (r <$> Gen.integral (Range.linear 1 14))
                it "of a pick's problems, by fix slice" . hedgehog $
                    partitionLaw (Gen.list (Range.linear 0 8) genFixProblem) genFixProblem

        it "the requirement-groups cap allows each Fuel level at least the one below"
            . hedgehog
            $ do
                n <- forAll genCount
                Hedgehog.assert (monotone (<=) (Requirement.requirementGroups n))

        it "the requirement-groups cap never shrinks as requirements are added"
            . hedgehog
            $ do
                n <- forAll genCount
                fuel <- forAll Gen.enumBounded
                Hedgehog.assert
                    ( atFuel fuel (Requirement.requirementGroups n)
                        <= atFuel fuel (Requirement.requirementGroups (n + 1))
                    )

        it "the requirement-groups cap allows at least one group" . hedgehog $ do
            n <- forAll genCount
            fuel <- forAll Gen.enumBounded
            Hedgehog.assert (atFuel fuel (Requirement.requirementGroups n) >= 1)

    describe "the requirement-groups cap"
        $ for_
            [ (0, PerFuel {low = 1, balanced = 1, max = 1})
            , (1, PerFuel {low = 1, balanced = 1, max = 1})
            , (5, PerFuel {low = 1, balanced = 1, max = 1})
            , (6, PerFuel {low = 1, balanced = 2, max = 2})
            , (21, PerFuel {low = 1, balanced = 4, max = 5})
            ]
        $ \(n, caps) ->
            it ("for " <> show n <> " live requirements") $
                Requirement.requirementGroups n `shouldBe` caps
  where
    r = requirementId
    -- Counts past a few groups at Max, so Balanced's ceiling binds.
    genCount = Gen.integral (Range.linear 0 40) :: Gen Natural

{- | The partition law, written once for any key: the set is drawn by the
first generator, a stray group's members by the second.
-}
partitionLaw :: (Ord k, Show k) => Gen [k] -> Gen k -> PropertyT IO ()
partitionLaw genWhole genMember = do
    whole <- Set.fromList <$> forAll genWhole
    groups <-
        forAll
            ( Gen.choice
                [ Gen.shuffle (Set.toList whole) >>= chunks
                , Gen.list (Range.linear 0 4) (Gen.nonEmpty (Range.linear 1 3) genMember)
                ]
            )
    cap <- forAll (Gen.integral (Range.linear 0 5))
    let exact = sort (concatMap toList groups) == Set.toAscList whole
        fits = genericLength groups <= cap
    cover 10 "a partition within the cap" (exact && fits)
    cover 5 "a partition past the cap" (exact && not fits)
    cover 10 "no partition" (not exact)
    isRight (Requirement.cappedPartition cap whole groups) === (exact && fits)
    isRight (Requirement.partition whole groups) === exact
  where
    -- The members split, in order, into non-empty groups of any size.
    chunks = \case
        [] -> pure []
        k : rest -> do
            n <- Gen.int (Range.linear 0 (length rest))
            let (more, after) = splitAt n rest
            ((k :| more) :) <$> chunks after

-- | An edit as @state requirement@ takes it: an add takes the next id.
data Edit = Add Requirement | Change RequirementId NonBlank | Drop RequirementId
    deriving stock (Show)

add :: Text -> Edit
add = Add . plan

change :: Natural -> Text -> Edit
change n = Change (requirementId n) . titled

drop' :: Natural -> Edit
drop' = Drop . requirementId

-- | A requirement from the plan, of this text.
plan :: Text -> Requirement
plan = Requirement Plan . titled

-- | The requirements these edits leave, each one taken.
edited :: [Edit] -> Requirements
edited = fromRight (error "a test's edits are taken") . foldM apply Requirement.empty

-- | The requirements these edits leave, a refused one skipped.
lenient :: [Edit] -> Requirements
lenient =
    foldl
        (\requirements edit -> fromRight requirements (apply requirements edit))
        Requirement.empty

apply :: Requirements -> Edit -> Either Requirement.Refusal Requirements
apply requirements = \case
    Add requirement -> Requirement.added (Requirement.nextId requirements) requirement requirements
    Change rid text -> Requirement.changed rid text requirements
    Drop rid -> Requirement.dropped rid requirements

-- | The id each add took, in order, its refused edits skipped.
addedIds :: [Edit] -> [RequirementId]
addedIds = reverse . snd . foldl step (Requirement.empty, [])
  where
    step (requirements, ids) edit = case (edit, apply requirements edit) of
        (Add _, Right after) -> (after, Requirement.nextId requirements : ids)
        (_, Right after) -> (after, ids)
        (_, Left _) -> (requirements, ids)

-- | Whether an add follows a drop that was taken.
addsAfterDrop :: [Edit] -> Bool
addsAfterDrop = go False Requirement.empty
  where
    go _ _ [] = False
    go dropped requirements (edit : rest) = case (edit, apply requirements edit) of
        (Add _, Right after) -> dropped || go dropped after rest
        (Drop _, Right after) -> go True after rest
        (_, Right after) -> go dropped after rest
        (_, Left _) -> go dropped requirements rest

-- | Adds, changes and drops over ids R1 to R6, some never taken, some dropped.
genEdit :: Gen Edit
genEdit =
    Gen.frequency
        [ (3, Add <$> genRequirement)
        , (2, Change <$> genId <*> genNonBlank)
        , (2, Drop <$> genId)
        ]
  where
    genId = requirementId <$> Gen.integral (Range.linear 1 6)
