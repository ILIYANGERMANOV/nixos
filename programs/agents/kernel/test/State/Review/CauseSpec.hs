module State.Review.CauseSpec (spec) where

import Data.Text (Text)
import Data.Text qualified as Text
import Hedgehog (Gen, forAll, (===))
import Hedgehog.Gen qualified as Gen
import Hedgehog.Range qualified as Range
import State.Review.Cause (
    Cause (..),
    Listing (..),
    causeIdText,
    causeTitles,
    causes,
    listing,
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
        it "reads an id closed with a colon or a parenthesis" $
            titlesOf "C1: the queue overflows\nC2) the token leaks"
                `shouldBe` ["the queue overflows", "the token leaks"]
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
  where
    titlesOf = map nonBlankText . causeTitles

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
