-- | How a report states each finding: its baseline state, severity and where it shows.
module State.Review.ReportSpec (spec) where

import Data.Map.Strict qualified as Map
import State.Review.Finding (
    Decision (..),
    DropReason (..),
    Location (..),
    NewReason (..),
    Severity (..),
 )
import State.Review.Fixtures (findingAt, line, path, round')
import State.Review.Render (Hunk (..), Placement (..))
import State.Review.Report (
    BaselineState (..),
    Level (..),
    Reported (..),
    Shown (..),
    level,
    reported,
 )
import Test.Hspec (Spec, describe, it, shouldBe)

spec :: Spec
spec = describe "State.Review.Report" $ do
    describe "reported" $ do
        it
            "states a new kept finding new, at its kept severity, where the review posts it"
            $ map
                (reported hunks (round' 2))
                [ (findingAt "2.blockers.1" inHunk Minor, Kept Major)
                , (findingAt "2.blockers.2" outsideHunk Minor, Kept Major)
                ]
                `shouldBe` [ Reported New Major (Posted (Inline (path "src/a.ts") (line 4)))
                           , Reported New Major (Posted InSummary)
                           ]

        it "states a new rejected finding new, at its raised severity, suppressed" $
            reported
                hunks
                (round' 2)
                (findingAt "2.blockers.1" inHunk Minor, Dropped (Rejected Duplicate))
                `shouldBe` Reported New Minor (Suppressed (Rejected Duplicate))

        it
            "states an earlier kept finding unchanged at its posted severity, else updated"
            $ map
                (reported hunks (round' 2))
                [ (findingAt "1.tests.1" inHunk Major, Kept Major)
                , (findingAt "1.tests.2" inHunk Major, Kept Blocker)
                ]
                `shouldBe` [ Reported Unchanged Major (Posted InSummary)
                           , Reported Updated Blocker (Posted InSummary)
                           ]

        it "states an earlier fixed finding absent and any other dropped one unchanged" $
            map
                ( \decision -> reported hunks (round' 2) (findingAt "1.tests.1" inHunk Major, decision)
                )
                [Dropped Fixed, Dropped Refuted, Dropped (Rejected OutOfScope)]
                `shouldBe` [ Reported Absent Major (Suppressed Fixed)
                           , Reported Unchanged Major (Suppressed Refuted)
                           , Reported Unchanged Major (Suppressed (Rejected OutOfScope))
                           ]

    describe "level"
        $ it
            "is an error for a blocker or major, a warning for a minor and a note for a nit"
        $ map level [Blocker, Major, Minor, Nit] `shouldBe` [Error, Error, Warning, Note]
  where
    hunks = Map.fromList [(path "src/a.ts", [Hunk {start = 3, count = 2}])]
    inHunk = AtLine (path "src/a.ts") (line 4)
    outsideHunk = AtLine (path "src/a.ts") (line 9)
