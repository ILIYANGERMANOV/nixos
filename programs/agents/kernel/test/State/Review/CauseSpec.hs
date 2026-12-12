module State.Review.CauseSpec (spec) where

import Data.Map.Strict qualified as Map
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as Text
import Hedgehog (Gen, forAll, (===))
import Hedgehog.Gen qualified as Gen
import Hedgehog.Range qualified as Range
import State.Review.Cause (
    Cause (..),
    LaneSlot (..),
    Listing (..),
    Owner (..),
    Unowned (..),
    causeIdText,
    causeTitles,
    causes,
    laneSlot,
    laneSlotOf,
    listing,
    ownedBy,
    parseCauseId,
    unownedCauses,
 )
import State.Review.Reviewer (Lane (BlockersLane), ReviewerId (GroupId))
import State.Review.Slot (ShardRef (Planned), Slot (..))
import State.Run.EventGen (
    causeId,
    genCauseId,
    genLaneSlot,
    genNonBlank,
    genShardRef,
    genSlot,
    shardId,
    titled,
 )
import State.Step.Artifact (nonBlankText)
import Test.Hspec (Spec, describe, it, shouldBe)
import Test.Hspec.Hedgehog (hedgehog)

spec :: Spec
spec = do
    describe "causeTitles" $ do
        it "reads a plain cause line less its id" $
            titlesOf
                "READY 2 causes found, 1 holds\nC1. an empty body drops the request - verified, src/Api.hs:40"
                `shouldBe` ["an empty body drops the request - verified, src/Api.hs:40"]
        it "reads a bold id, a bold line and a bulleted one" $
            titlesOf
                ( Text.unlines
                    [ "**C1.** the cache never expires - verified"
                    , "**C2. the lock is taken twice** - unchecked"
                    , "- C3 - a retry duplicates the write - verified"
                    , "* **C4**: the migration drops a column - verified"
                    ]
                )
                `shouldBe` [ "the cache never expires - verified"
                           , "the lock is taken twice - unchecked"
                           , "a retry duplicates the write - verified"
                           , "the migration drops a column - verified"
                           ]
        it "reads an id closed with a colon" $
            titlesOf "C1: the queue overflows"
                `shouldBe` ["the queue overflows"]
        it "lists no refuted cause, which the contract gives no id" $
            titlesOf
                "C1. the parser loops - verified\n- the cache is stale - refuted, src/Cache.hs:9"
                `shouldBe` ["the parser loops - verified"]
        it "lists nothing from free text, an indented id or a blank title" $
            titlesOf
                ( Text.unlines
                    [ "1. **The cache never expires** - verified"
                    , "  C1. nested under another line"
                    , "C2."
                    , "CI fails on main"
                    , "C1x is a word"
                    ]
                )
                `shouldBe` []
        it "reads back the title of each cause line it renders, in any style" . hedgehog $ do
            titles <- forAll (Gen.list (Range.linear 0 6) genTitle)
            rendered <- forAll (traverse render (zip [1 :: Int ..] titles))
            map nonBlankText (causeTitles (Text.unlines rendered)) === titles
    describe "listing" $ do
        it
            "numbers the causes of two skeptics C1..Cm in order and counts one that listed none"
            $ let listed =
                    listing
                        [ "C1. the cache never expires\nC2. the lock is taken twice"
                        , "1. **The retry duplicates the write**"
                        , "C1. the migration drops a column"
                        ]
               in ( [(causeIdText cause.id, nonBlankText cause.title) | cause <- causes listed]
                  , listed.silent
                  )
                    `shouldBe` (
                                   [ ("C1", "the cache never expires")
                                   , ("C2", "the lock is taken twice")
                                   , ("C3", "the migration drops a column")
                                   ]
                               , 1
                               )
        it "numbers any skeptics' causes exactly C1..Cm, m their count" . hedgehog $ do
            handbacks <- forAll (Gen.list (Range.linear 0 4) genHandback)
            let numbered = causes (listing handbacks)
            map (causeIdText . (.id)) numbered
                === ["C" <> Text.pack (show k) | k <- [1 .. length numbered]]
            length numbered === sum (map (length . causeTitles) handbacks)
    describe "parseCauseId" $ do
        it "reads back each id it renders" . hedgehog $ do
            cid <- forAll genCauseId
            parseCauseId (causeIdText cid) === Just cid
        it "reads no other spelling" $
            map parseCauseId ["C0", "c1", "R1", "C", "C1.", " C1"]
                `shouldBe` replicate 6 Nothing
    describe "unownedCauses" $ do
        it "names a cause with no owner, and one whose owner no plant made" $
            unownedCauses
                (twoCauses <> [Cause (causeId 3) (titled "the token leaks")])
                ( Map.fromList
                    [ (causeId 1, OwnedBy blockersApi)
                    , (causeId 3, OwnedBy blockersUi)
                    ]
                )
                (Set.singleton (laneSlotOf blockersApi))
                `shouldBe` [NoOwner (causeId 2), NotPlanted (causeId 3) blockersUi]
        it "takes a settled cause as answered for, whatever is planted" $
            unownedCauses
                twoCauses
                ( Map.fromList
                    [ (causeId 1, Settled (titled "no lane reads the deploy script"))
                    , (causeId 2, OwnedBy blockersApi)
                    ]
                )
                (Set.singleton (laneSlotOf blockersApi))
                `shouldBe` []
        it
            "is empty exactly when every cause is settled or owned by a planted slot, and names the others in order"
            . hedgehog
            $ do
                fates <-
                    forAll (Gen.list (Range.linear 0 6) (Gen.element [minBound .. maxBound]))
                others <- forAll (Set.fromList <$> Gen.list (Range.linear 0 4) genSlot)
                outside <-
                    forAll (Gen.filter ((`Set.notMember` others) . laneSlotOf) genLaneSlot)
                inside <- forAll (Gen.filter (/= outside) genLaneSlot)
                settledWhy <- forAll genNonBlank
                let ids = map causeId [1 ..]
                    listed = zipWith (\cid _ -> Cause cid (titled "a cause")) ids fates
                    planted = Set.insert (laneSlotOf inside) others
                    -- Each fate, the owner it gives its cause and what the check names it.
                    given = \case
                        Unowned' -> (Nothing, Just . NoOwner)
                        Settled' -> (Just (Settled settledWhy), const Nothing)
                        Planted' -> (Just (OwnedBy inside), const Nothing)
                        Unplanted' -> (Just (OwnedBy outside), \cid -> Just (NotPlanted cid outside))
                    owners =
                        Map.fromList
                            [(cid, owner) | (cid, fate) <- zip ids fates, Just owner <- [fst (given fate)]]
                    named =
                        [unowned | (cid, fate) <- zip ids fates, Just unowned <- [snd (given fate) cid]]
                unownedCauses listed owners planted === named
    describe "laneSlot" $ do
        it "reads back each lane's slot it gives" . hedgehog $ do
            owner <- forAll genLaneSlot
            laneSlot (laneSlotOf owner) === Just owner
        it "reads no group's slot" . hedgehog $ do
            shard <- forAll genShardRef
            laneSlot (Slot (GroupId 1) shard) === Nothing
    describe "ownedBy"
        $ it
            "lists the causes this slot owns, in order, and none another slot or a settling owns"
        $ map
            ( \slot -> map (causeIdText . (.id)) (ownedBy slot mixedOwners (twoCauses <> [third]))
            )
            [laneSlotOf blockersApi, laneSlotOf blockersUi]
            `shouldBe` [["C1", "C3"], []]
  where
    titlesOf = map nonBlankText . causeTitles
    twoCauses =
        [ Cause (causeId 1) (titled "the cache never expires")
        , Cause (causeId 2) (titled "the lock is taken twice")
        ]
    third = Cause (causeId 3) (titled "the token leaks")
    mixedOwners =
        Map.fromList
            [ (causeId 1, OwnedBy blockersApi)
            , (causeId 2, Settled (titled "no lane fits"))
            , (causeId 3, OwnedBy blockersApi)
            ]
    blockersApi = LaneSlot BlockersLane (Planned (shardId "api"))
    blockersUi = LaneSlot BlockersLane (Planned (shardId "ui"))

-- | What the lead did with a cause: nothing, settled it, or gave it a planted or an unplanted slot.
data Fate = Unowned' | Settled' | Planted' | Unplanted'
    deriving stock (Bounded, Enum, Show)

-- | A cause's title as a skeptic writes it: words, none of them markup.
genTitle :: Gen Text
genTitle =
    Text.unwords
        <$> Gen.list (Range.linear 1 6) (Gen.text (Range.linear 1 8) Gen.alphaNum)

-- | A cause line in one of the styles skeptics write, its id the given number.
render :: (Int, Text) -> Gen Text
render (n, title) = do
    let cid = "C" <> Text.pack (show n)
    bullet <- Gen.element ["", "- ", "* ", "+ "]
    styled <-
        Gen.element
            [ cid <> ". " <> title
            , "**" <> cid <> ".** " <> title
            , "**" <> cid <> ". " <> title <> "**"
            , cid <> ": " <> title
            , cid <> " - " <> title
            ]
    pure (bullet <> styled)

-- | A skeptic's hand-back: free lines and cause lines mixed.
genHandback :: Gen Text
genHandback =
    Text.unlines
        <$> Gen.list
            (Range.linear 0 5)
            ( Gen.choice
                [ genTitle
                , genTitle >>= \title -> render (1, title)
                ]
            )
