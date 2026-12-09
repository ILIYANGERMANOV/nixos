-- | How a report states each finding: its baseline state, severity and where it shows.
module State.Review.ReportSpec (spec) where

import Data.Aeson ((.=))
import Data.Aeson qualified as Aeson
import Data.Aeson.KeyMap qualified as KeyMap
import Data.Map.Strict qualified as Map
import Data.Text (Text)
import Data.Text qualified as Text
import Hedgehog (annotateShow, cover, forAll, (===))
import Hedgehog.Gen qualified as Gen
import Hedgehog.Range qualified as Range
import State.Category.Fuel (Fuel (..))
import State.Review.Finding (
    Coverage (..),
    Decision (..),
    DropReason (..),
    Finding (..),
    Location (..),
    NewReason (..),
    Severity (..),
    Shortfall (..),
    atLine,
    oneLine,
    spanning,
 )
import State.Review.FindingGen (genSeverity, genShortfall)
import State.Review.Fixtures (findingAt, known, line, path, round')
import State.Review.Render (Hunk (..), Placement (..), ReviewView (..))
import State.Review.Report (
    BaselineState (..),
    Format (..),
    Level (..),
    Outcome (..),
    Reported (..),
    ReviewReport (..),
    Shown (..),
    level,
    printed,
    reported,
 )
import State.Review.Reviewer (Lane (..), ReviewerId (..))
import State.Run.Id (parseRunId)
import State.Step.Artifact (Url (..))
import Test.Hspec (Spec, describe, it, shouldBe, shouldSatisfy)
import Test.Hspec.Hedgehog (hedgehog)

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
                `shouldBe` [ Reported New Major (Posted (Inline (path "src/a.ts") (oneLine (line 4))))
                           , Reported New Major (Posted Summary)
                           ]

        it "states a range posted over its lines, or on its last line across hunks" $
            map
                ( \l ->
                    (reported wideHunks (round' 2) (findingAt "2.blockers.1" l Minor, Kept Major)).shown
                )
                [lines' 3 4, lines' 4 8]
                `shouldBe` [ Posted (Inline (path "src/a.ts") (spanning (line 3) (line 4)))
                           , Posted (InlineEnd (path "src/a.ts") (spanning (line 4) (line 8)))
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
                `shouldBe` [ Reported Unchanged Major (Posted Summary)
                           , Reported Updated Blocker (Posted Summary)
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

    describe "printed" $
        it "writes an inline comment's startLine only when it spans more than its line" $ do
            let json =
                    printed
                        Json
                        ReviewReport
                            { run = known (parseRunId "00010203")
                            , pr = Url "https://github.com/o/r/pull/1"
                            , headSha = Nothing
                            , round = round' 2
                            , outcome =
                                Finished
                                    wideHunks
                                    ( finished
                                        [ findingAt "2.blockers.1" (lines' 3 4) Major
                                        , findingAt "2.blockers.2" (lines' 4 8) Major
                                        ]
                                    )
                            }
            json
                `shouldSatisfy` Text.isInfixOf "\"line\":4,\"path\":\"src/a.ts\",\"startLine\":3}"
            json `shouldSatisfy` Text.isInfixOf "\"line\":8,\"path\":\"src/a.ts\"}"

    describe "the verdict" $ do
        it
            "states each shortfall by its kind, a slot's with its reviewer, and the coverage once"
            $ reviewFacts
                ( (finished [])
                    { filesRead = Coverage {read = 1, total = 4}
                    , shortfalls =
                        [ NoPlan
                        , SlotFailed (LaneId BlockersLane)
                        , SlotUnsettled (GroupId 2)
                        , LowCoverage (Coverage {read = 1, total = 4})
                        ]
                    }
                )
                `shouldBe` Just
                    ( Aeson.object
                        [ "verdict" .= ("incomplete" :: Text)
                        , "shortfalls"
                            .= [ Aeson.object ["kind" .= ("no_plan" :: Text)]
                               , Aeson.object
                                    ["kind" .= ("slot_failed" :: Text), "reviewer" .= ("blockers" :: Text)]
                               , Aeson.object
                                    ["kind" .= ("slot_unsettled" :: Text), "reviewer" .= ("G2" :: Text)]
                               , Aeson.object ["kind" .= ("low_coverage" :: Text)]
                               ]
                        , "coverage" .= Aeson.object ["read" .= (1 :: Int), "total" .= (4 :: Int)]
                        ]
                    )

        it "law: the verdict is incomplete exactly when a shortfall is stated"
            . hedgehog
            $ do
                shortfalls' <- forAll (Gen.list (Range.linear 0 3) genShortfall)
                kept <- forAll (Gen.list (Range.linear 0 3) genSeverity)
                cover 10 "short" (not (null shortfalls'))
                cover 10 "judged" (null shortfalls')
                let facts =
                        reviewFacts
                            (finished [findingAt "2.blockers.1" inHunk s | s <- kept])
                                { shortfalls = shortfalls'
                                }
                annotateShow facts
                ( do
                        Aeson.Object o <- facts
                        Aeson.String verdict <- KeyMap.lookup "verdict" o
                        Aeson.Array stated <- KeyMap.lookup "shortfalls" o
                        pure (verdict == "incomplete", length stated)
                    )
                    === Just (not (null shortfalls'), length shortfalls')
  where
    -- The verdict, shortfalls and coverage the report's JSON states of this view.
    reviewFacts view =
        ( \case
            Aeson.Object o ->
                Aeson.Object
                    ( KeyMap.filterWithKey
                        (\key _ -> key `elem` ["verdict", "shortfalls", "coverage"])
                        o
                    )
            other -> other
        )
            <$> Aeson.decodeStrictText
                ( printed
                    Json
                    ReviewReport
                        { run = known (parseRunId "00010203")
                        , pr = Url "https://github.com/o/r/pull/1"
                        , headSha = Nothing
                        , round = round' 2
                        , outcome = Finished hunks view
                        }
                )
    hunks = Map.fromList [(path "src/a.ts", [Hunk {start = 3, count = 2}])]
    wideHunks =
        Map.fromList
            [(path "src/a.ts", [Hunk {start = 3, count = 2}, Hunk {start = 7, count = 2}])]
    inHunk = atLine (path "src/a.ts") (line 4)
    outsideHunk = atLine (path "src/a.ts") (line 9)
    lines' from to = AtLines (path "src/a.ts") (spanning (line from) (line to))
    finished findings =
        ReviewView
            { round = round' 2
            , fuel = Balanced
            , run = "00010203"
            , shards = 1
            , reviewers = 1
            , assessment = Nothing
            , findings = [(f, Kept f.severity) | f <- findings]
            , requirements = Map.empty
            , checked = Map.empty
            , uncovered = Map.empty
            , skipped = []
            , filesRead = Coverage {read = 1, total = 1}
            , shortfalls = []
            }
