-- | How a report states each finding: its baseline state, severity and where it shows.
module State.Review.ReportSpec (spec) where

import Data.Aeson ((.=))
import Data.Aeson qualified as Aeson
import Data.Aeson.KeyMap qualified as KeyMap
import Data.Foldable (toList)
import Data.List.NonEmpty (NonEmpty (..))
import Data.Map.Strict qualified as Map
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as Text
import Hedgehog (annotateShow, cover, forAll, (===))
import Hedgehog.Gen qualified as Gen
import Hedgehog.Range qualified as Range
import State.Category.Fuel (Fuel (..))
import State.Golden (golden)
import State.Review.Finding (
    Category (..),
    Confidence (..),
    Coverage (..),
    Decision (..),
    Discard (..),
    DiscardReason (..),
    DropReason (..),
    Finding (..),
    Location (..),
    Severity (..),
    Shortfall (..),
    atLine,
    categoryCaseText,
    confidenceText,
    cweIdFrom,
    dropReasonCaseText,
    oneLine,
    spanning,
 )
import State.Review.FindingGen (genSeverity, genShortfall)
import State.Review.Fixtures (
    bareRun,
    findingAt,
    findingId,
    known,
    line,
    path,
    prUrl,
    reviewFacts,
    rid,
    round',
    text,
 )
import State.Review.Render (
    Hunk (..),
    Placement (..),
    ReviewView (..),
    RunFacts (..),
    Tokens (..),
    bodyBytes,
    bodyLimit,
 )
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
    runFacts,
 )
import State.Review.Reviewer (Lane (..), ReviewerId (..))
import State.Run.Event (
    AgentRole (..),
    Checkout (..),
    Event (..),
    Harness (..),
    Model (..),
    Response (..),
    SpanEnding (..),
    SpanStart (..),
    TokenWord (..),
    Told (..),
    Usage (..),
    noTokens,
 )
import State.Run.EventGen (logOf)
import State.Run.Id (SpanId (..), parseRunId)
import State.Show (jsonText, tshow)
import Test.Hspec (Spec, describe, it, shouldBe, shouldSatisfy)
import Test.Hspec.Hedgehog (hedgehog)

spec :: Spec
spec = describe "State.Review.Report" $ do
    describe "reported" $ do
        it
            "states a new kept finding new, at its kept severity, where the review posts it"
            $ map
                (reported hunks (round' 2))
                [ (findingAt "2.blockers.1" inHunk Minor, Kept Major Other)
                , (findingAt "2.blockers.2" outsideHunk Minor, Kept Major Other)
                ]
                `shouldBe` [ Reported New Major (Posted Other (Inline (path "src/a.ts") (oneLine (line 4))))
                           , Reported New Major (Posted Other Summary)
                           ]

        it
            "states a finding whose inline comment would be over the limit in the summary"
            $ ( reported
                    hunks
                    (round' 2)
                    ( (findingAt "2.blockers.1" inHunk Minor)
                        { why = text (Text.replicate 7000 "The counter lives in memory. ")
                        }
                    , Kept Major Other
                    )
              ).shown
                `shouldBe` Posted Other Summary

        it "states a range posted over its lines, or on its last line across hunks" $
            map
                ( \l ->
                    ( reported
                        wideHunks
                        (round' 2)
                        (findingAt "2.blockers.1" l Minor, Kept Major Other)
                    ).shown
                )
                [lines' 3 4, lines' 4 8]
                `shouldBe` [ Posted Other (Inline (path "src/a.ts") (spanning (line 3) (line 4)))
                           , Posted Other (InlineEnd (path "src/a.ts") (spanning (line 4) (line 8)))
                           ]

        it "states a new rejected finding new, at its raised severity, suppressed" $
            reported
                hunks
                (round' 2)
                (findingAt "2.blockers.1" inHunk Minor, Dropped outsideDiff)
                `shouldBe` Reported New Minor (Suppressed outsideDiff)

        it
            "states an earlier kept finding unchanged at its posted severity, else updated"
            $ map
                (reported hunks (round' 2))
                [ (findingAt "1.tests.1" inHunk Major, Kept Major Other)
                , (findingAt "1.tests.2" inHunk Major, Kept Blocker Other)
                ]
                `shouldBe` [ Reported Unchanged Major (Posted Other Summary)
                           , Reported Updated Blocker (Posted Other Summary)
                           ]

        it "states an earlier fixed finding absent and any other dropped one unchanged" $
            map
                ( \decision -> reported hunks (round' 2) (findingAt "1.tests.1" inHunk Major, decision)
                )
                [Dropped Fixed, Dropped Refuted, Dropped outsideDiff]
                `shouldBe` [ Reported Absent Major (Suppressed Fixed)
                           , Reported Unchanged Major (Suppressed Refuted)
                           , Reported Unchanged Major (Suppressed outsideDiff)
                           ]

    describe "a finding's SARIF result" $ do
        it
            "justifies a drop by the lead's note, else its dispute, else its reason's label"
            $ map
                (justificationOf . Dropped)
                [ Discarded
                    ( Discard
                        (Disputed (text "per process by design"))
                        (Just (text "the handler is unchanged"))
                    )
                , Discarded (Discard (Disputed (text "per process by design")) Nothing)
                , Discarded (Discard (FalsePositive (path "src/a.ts") (line 3)) Nothing)
                , Fixed
                ]
                `shouldBe` map
                    (Just . Aeson.String)
                    ["the handler is unchanged", "per process by design", "False positive", "Fixed"]

        it
            "states a kept finding's category and its data as properties, its CWE as a taxon"
            $ map
                (decisionFacts . Kept Major)
                [ Security Confirmed (cweIdFrom 79)
                , Rule (path ".claude/rules/haskell.md")
                , Requirement (rid "R2")
                ]
                `shouldBe` [ Just
                                ( Aeson.object
                                    [ "category" .= ("security" :: Text)
                                    , "confidence" .= ("confirmed" :: Text)
                                    , "taxa"
                                        .= [ Aeson.object
                                                [ "id" .= ("79" :: Text)
                                                , "toolComponent" .= Aeson.object ["name" .= ("CWE" :: Text)]
                                                ]
                                           ]
                                    ]
                                )
                           , Just
                                ( Aeson.object
                                    [ "category" .= ("rule" :: Text)
                                    , "rulePath" .= (".claude/rules/haskell.md" :: Text)
                                    ]
                                )
                           , Just
                                ( Aeson.object
                                    ["category" .= ("requirement" :: Text), "requirement" .= ("R2" :: Text)]
                                )
                           ]

        it "states a drop's reason and its evidence as properties" $
            map
                (decisionFacts . Dropped)
                [ Discarded (Discard (Duplicate (findingId "2.blockers.2")) Nothing)
                , Discarded (Discard (FalsePositive (path "src/a.ts") (line 3)) Nothing)
                , Refuted
                ]
                `shouldBe` [ Just
                                ( Aeson.object
                                    [ "discardReason" .= ("duplicate" :: Text)
                                    , "duplicateOf" .= ("2.blockers.2" :: Text)
                                    ]
                                )
                           , Just
                                ( Aeson.object
                                    [ "discardReason" .= ("false_positive" :: Text)
                                    , "evidence"
                                        .= Aeson.object
                                            [ "artifactLocation" .= Aeson.object ["uri" .= ("src/a.ts" :: Text)]
                                            , "region" .= Aeson.object ["startLine" .= (3 :: Int), "endLine" .= (3 :: Int)]
                                            ]
                                    ]
                                )
                           , Just (Aeson.object ["discardReason" .= ("refuted" :: Text)])
                           ]

    describe "the schema's closed lists" $
        it "are the kernel's wire names of each category, confidence and drop reason" $
            golden
                "report/sarif-enums.json"
                ( jsonText
                    ( Aeson.object
                        [ "category" .= map categoryCaseText [minBound .. maxBound]
                        , "confidence" .= map confidenceText [minBound .. maxBound]
                        , "discardReason" .= map dropReasonCaseText [minBound .. maxBound]
                        ]
                    )
                    <> "\n"
                )

    describe "level"
        $ it
            "is an error for a blocker or major, a warning for a minor and a note for a nit"
        $ map level [Blocker, Major, Minor, Nit] `shouldBe` [Error, Error, Warning, Note]

    describe "runFacts" $ do
        it
            "states each reviewer once with its spans' models, the wall time and the reviewers' tokens"
            $ runFacts
                ( logOf
                    ( spawned reviewer "Reviewer: G1" (Just "claude-opus-4-5")
                        :| [ spawned reviewer "Reviewer: tests@api" (Just "claude-sonnet-4-5")
                           , spawned reviewer "Reviewer: tests@ui" Nothing
                           , spawned (AgentRole "implementer") "Reviewer: G2" Nothing
                           , ended 0 (counts 1200 80) {cacheReadTokens = Just 1000}
                           , ended 1 (counts 300 20) {cacheReadTokens = Just 200}
                           , ended 2 (counts 500 0) {cacheReadTokens = Just 0}
                           , ended 3 noTokens
                           ]
                    )
                )
                `shouldBe` RunFacts
                    { reviewers =
                        Map.fromList
                            [ (GroupId 1, Set.singleton (text "claude-opus-4-5"))
                            , (LaneId TestsLane, Set.singleton (text "claude-sonnet-4-5"))
                            ]
                    , wallTime = 7
                    , reviewerTokens = Just Tokens {input = 2000, cached = Just 1200, output = 100}
                    }

        it
            "states no cached part of the reviewers' input when one reviewer span reported none"
            $ ( runFacts
                    ( logOf
                        ( spawned reviewer "Reviewer: G1" Nothing
                            :| [ spawned reviewer "Reviewer: G2" Nothing
                               , ended 0 (counts 1200 80) {cacheReadTokens = Just 1000}
                               , ended 1 (counts 300 20)
                               ]
                        )
                    )
              ).reviewerTokens
                `shouldBe` Just Tokens {input = 1500, cached = Nothing, output = 100}

        it "states no reviewers' tokens when one reviewer span reported none" $
            ( runFacts
                ( logOf
                    ( spawned reviewer "Reviewer: G1" Nothing
                        :| [ spawned reviewer "Reviewer: G2" Nothing
                           , ended 0 (counts 1200 80)
                           , ended 1 noTokens {inputTokens = Just 300}
                           ]
                    )
                )
            ).reviewerTokens
                `shouldBe` Nothing

        it "states no reviewers' tokens when no reviewer ran" $
            ( runFacts
                ( logOf
                    (spawned (AgentRole "implementer") "build" Nothing :| [ended 0 (counts 1 1)])
                )
            ).reviewerTokens
                `shouldBe` Nothing

    describe "the fallback" $ do
        it "bullets every kept finding, the inline ones too, in the summary alone" $
            fmap
                ( \fallback ->
                    [ fid
                    | fid <- ["2.blockers.1", "2.blockers.2"]
                    , Text.isInfixOf ("review:F" <> fid <> " ") fallback
                    ]
                )
                ( fallbackOf
                    ( finished
                        [ findingAt "2.blockers.1" inHunk Major
                        , findingAt "2.blockers.2" outsideHunk Minor
                        ]
                    )
                )
                `shouldBe` Just ["2.blockers.1", "2.blockers.2"]

        it "holds an inline finding's why and fix, which its comment no longer carries" $
            fmap
                ( \fallback ->
                    map
                        (`Text.isInfixOf` fallback)
                        ["its count lives in memory", "**Fix:** keep the count in the store"]
                )
                (fallbackOf (finished [findingAt "2.blockers.1" inHunk Major]))
                `shouldBe` Just [True, True]

        it "fits an oversized review within the limit" $
            fmap
                ( \fallback -> (bodyBytes fallback <= bodyLimit, Text.isInfixOf "more not shown." fallback)
                )
                ( fallbackOf
                    ( finished
                        [ (findingAt ("2.tests." <> tshow k) inHunk Minor)
                            { title = text (Text.replicate 50 "The limit resets. ")
                            }
                        | k <- [1 .. 200 :: Int]
                        ]
                    )
                )
                `shouldBe` Just (True, True)

    describe "printed" $
        it "writes an inline comment's startLine only when it spans more than its line" $ do
            let json =
                    printed
                        Json
                        ReviewReport
                            { run = known (parseRunId "00010203")
                            , pr = prUrl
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
            $ viewFacts
                ( (finished [])
                    { filesRead = Coverage {read = 1, total = 4}
                    , shortfalls =
                        [ NoPlan
                        , NoDiff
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
                               , Aeson.object ["kind" .= ("no_diff" :: Text)]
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
                        viewFacts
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
    viewFacts = reviewFacts . reportOf
    -- The SARIF result the report states of one finding of this round, so decided.
    resultOf decision = do
        Aeson.Object json <-
            Aeson.decodeStrictText
                ( printed
                    Json
                    ( reportOf
                        (finished []) {findings = [(findingAt "2.blockers.1" inHunk Minor, decision)]}
                    )
                )
        Aeson.Array results <- KeyMap.lookup "findings" json
        [Aeson.Object result] <- pure (toList results)
        pure result
    justificationOf decision = do
        result <- resultOf decision
        Aeson.Array suppressions <- KeyMap.lookup "suppressions" result
        [Aeson.Object suppression] <- pure (toList suppressions)
        KeyMap.lookup "justification" suppression
    -- The properties the decision adds, beside the result's taxa, if any.
    decisionFacts decision = do
        result <- resultOf decision
        Aeson.Object properties <- KeyMap.lookup "properties" result
        pure
            ( Aeson.Object
                ( KeyMap.filterWithKey
                    (\key _ -> key `notElem` ["findingId", "severity", "reviewer", "placement"])
                    properties
                    <> KeyMap.filterWithKey (\key _ -> key == "taxa") result
                )
            )
    reviewer = AgentRole "reviewer"
    spawned role brief model =
        SpanStarted
            ( SpanStart
                role
                role
                (Harness "claude-code")
                brief
                Nothing
                ((`Model` Nothing) <$> model)
                Nothing
                NoRepo
            )
    ended span' usage =
        SpanEnded
            (SpanId span')
            (WithHandback (Told ReadyWord) "READY")
            (Response usage Nothing)
            Nothing
    counts input output = noTokens {inputTokens = Just input, outputTokens = Just output}
    -- The summary the report states it posts when GitHub refuses the review.
    fallbackOf view = do
        Aeson.Object json <- Aeson.decodeStrictText (printed Json (reportOf view))
        Aeson.Object rendered <- KeyMap.lookup "rendered" json
        Aeson.String fallback <- KeyMap.lookup "fallback" rendered
        pure fallback
    -- Round 2's report of this view, on the one hunk.
    reportOf view =
        ReviewReport
            { run = known (parseRunId "00010203")
            , pr = prUrl
            , headSha = Nothing
            , round = round' 2
            , outcome = Finished hunks view
            }
    hunks = Map.fromList [(path "src/a.ts", [Hunk {start = 3, count = 2}])]
    wideHunks =
        Map.fromList
            [(path "src/a.ts", [Hunk {start = 3, count = 2}, Hunk {start = 7, count = 2}])]
    outsideDiff = Discarded (Discard OutsideDiff Nothing)
    inHunk = atLine (path "src/a.ts") (line 4)
    outsideHunk = atLine (path "src/a.ts") (line 9)
    lines' from to = AtLines (path "src/a.ts") (spanning (line from) (line to))
    finished findings =
        ReviewView
            { round = round' 2
            , pr = prUrl
            , fuel = Balanced
            , ran = bareRun
            , assessment = Nothing
            , findings = [(f, Kept f.severity Other) | f <- findings]
            , discardedConcerns = []
            , requirements = Map.empty
            , checked = Map.empty
            , uncovered = Map.empty
            , toCover = Set.empty
            , skipped = []
            , filesRead = Coverage {read = 1, total = 1}
            , shortfalls = []
            }
