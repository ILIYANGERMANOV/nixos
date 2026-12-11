module State.LineCountsSpec (spec) where

import Data.Foldable (foldMap')
import Data.Text (Text)
import Data.Text qualified as Text
import Hedgehog (Gen, forAll, (===))
import Hedgehog.Gen qualified as Gen
import Hedgehog.Range qualified as Range
import Numeric.Natural (Natural)
import State.LineCounts (LineCounts (..), Lines (..), changed, lineCountsOf)
import State.Run.EventGen (genLines)
import Test.Hspec (Spec, describe, it, shouldBe)
import Test.Hspec.Hedgehog (hedgehog)

spec :: Spec
spec = describe "State.LineCounts" $ do
    describe "lineCountsOf" $ do
        it "counts nothing in no output" $
            lineCountsOf "" `shouldBe` mempty
        it "counts each row a file and sums its lines added and removed" $ hedgehog $ do
            rows <- forAll (Gen.list (Range.linear 0 20) genRow)
            lineCountsOf (numstat rows)
                === LineCounts
                    (fromIntegral (length rows))
                    (foldMap' (\(added, removed, _) -> Lines added removed) rows)
        it "counts two outputs joined on a line boundary as the sum of each" $ hedgehog $ do
            first' <- forAll (Gen.list (Range.linear 0 10) genRow)
            second' <- forAll (Gen.list (Range.linear 0 10) genRow)
            lineCountsOf (numstat first' <> "\n" <> numstat second')
                === lineCountsOf (numstat first') <> lineCountsOf (numstat second')
        it "counts a binary file's row as a file of no line" $
            lineCountsOf "-\t-\tlogo.png\n" `shouldBe` LineCounts 1 mempty
        it "counts a lockfile as a file of no line, nested and by any of its names" $
            lineCountsOf
                ( Text.unlines
                    [ "120\t40\tflake.lock"
                    , "3\t1\tweb/package-lock.json"
                    , "7\t0\tweb/pnpm-lock.yaml"
                    , "9\t2\trust/Cargo.lock"
                    ]
                )
                `shouldBe` LineCounts 4 mempty
        it "counts a rename as one file" $
            lineCountsOf "3\t1\tsrc/{Old.hs => New.hs}\n"
                `shouldBe` LineCounts 1 (Lines 3 1)
        it "counts a line of any other shape as nothing" $
            lineCountsOf "warning: something\n3\t1\n" `shouldBe` mempty
    describe "changed" $ do
        it "is none of no lines" $
            changed mempty `shouldBe` 0
        it "adds over lines summed" $ hedgehog $ do
            x <- forAll genLines
            y <- forAll genLines
            changed (x <> y) === changed x + changed y
        it "counts lines added and lines removed alike" $
            map changed [Lines 3 0, Lines 0 3] `shouldBe` [3, 3]

-- | A file's row of numstat: lines added, removed, and a path that is no lockfile.
genRow :: Gen (Natural, Natural, Text)
genRow =
    (,,)
        <$> Gen.integral (Range.linear 0 500)
        <*> Gen.integral (Range.linear 0 500)
        <*> Gen.element
            ["src/Main.hs", "README.md", "docs/a b.md", "src/{Old.hs => New.hs}"]

-- | Rows as @git diff --numstat@ prints them, each line ending in a newline.
numstat :: [(Natural, Natural, Text)] -> Text
numstat rows =
    Text.concat
        [ Text.pack (show added)
            <> "\t"
            <> Text.pack (show removed)
            <> "\t"
            <> path
            <> "\n"
        | (added, removed, path) <- rows
        ]
