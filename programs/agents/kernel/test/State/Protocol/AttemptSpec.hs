module State.Protocol.AttemptSpec (spec) where

import Data.Maybe (fromMaybe)
import Data.Set (Set)
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as Text
import State.Protocol.Attempt (
    AttemptCtx (..),
    Settled (..),
    reportError,
    settleAttempt,
 )
import State.Review.Finding (
    Finding (..),
    FindingId,
    Location (..),
    Path,
    Severity (..),
    atLine,
    spanning,
 )
import State.Review.Fixtures (findingId, line, path, rid, text)
import State.Review.Handback (BlockError (..), Section (..), renderBlockError)
import State.Review.Log (RaisedIn (..), Remaining (..))
import State.Review.Reviewer (Lane (..), ReviewerId (..))
import State.Review.Slot (ShardRef (..), Slot (..))
import State.Run.Ask (flattened)
import State.Run.Event (
    AgentRole (..),
    Event (FileReviewed, FindingRaised, Gapped, RequirementJudged),
    TokenWord (..),
 )
import State.Run.EventGen (shardId)
import State.Run.Gap (
    Gap (..),
    GapArea (..),
    GapKind (..),
    GapSource (..),
    parseGapText,
 )
import State.Run.Gap qualified as Gap
import State.Run.Id (ShardId)
import State.Step.Artifact (Judgement (..))
import Test.Hspec (Spec, describe, it, shouldBe)

spec :: Spec
spec = describe "State.Protocol.Attempt" $ do
    it
        "takes a READY block: each file read, each finding under the next free id in F<k> order"
        $ settle (lane NeverHandsOver) taken (twoFindings "READY")
            `shouldBe` Accepted
                [ FileReviewed blockers (Planned api) (path "src/Api.hs")
                , FileReviewed blockers (Planned api) (path "src/Types.hs")
                , FindingRaised
                    (ThisRound (Planned api))
                    (raised "1.blockers.4" (atLine (path "src/Api.hs") (line 3)) Major "the first")
                , FindingRaised
                    (ThisRound (Planned api))
                    (raised "1.blockers.5" (InFile (path "src/Types.hs")) Minor "the second")
                ]
                ReadyWord
                []

    it "reads a hand-back with no token as READY, so its block is taken too" $
        settle (lane NeverHandsOver) taken (twoFindings "Done.")
            `shouldBe` settle (lane NeverHandsOver) taken (twoFindings "READY")

    it "takes a finding cited as a line range" $
        settle
            (lane NeverHandsOver)
            taken
            (apiFinding "F1 src/Api.hs:72-64 Major the first")
            `shouldBe` Accepted
                [ FileReviewed blockers (Planned api) (path "src/Api.hs")
                , FindingRaised
                    (ThisRound (Planned api))
                    ( raised
                        "1.blockers.4"
                        (AtLines (path "src/Api.hs") (spanning (line 64) (line 72)))
                        Major
                        "the first"
                    )
                ]
                ReadyWord
                []

    it "takes the readable findings and keeps a bullet with no path as written" $
        settle (lane NeverHandsOver) taken (twoFindings "READY" <> noPath)
            `shouldBe` Accepted
                [ FileReviewed blockers (Planned api) (path "src/Api.hs")
                , FileReviewed blockers (Planned api) (path "src/Types.hs")
                , FindingRaised
                    (ThisRound (Planned api))
                    (raised "1.blockers.4" (atLine (path "src/Api.hs") (line 3)) Major "the first")
                , FindingRaised
                    (ThisRound (Planned api))
                    (raised "1.blockers.5" (InFile (path "src/Types.hs")) Minor "the second")
                ]
                ReadyWord
                [Text.stripEnd noPath]

    it "rejects a READY with no block, saying what to write" $
        settle (lane NeverHandsOver) taken "READY\nOk.\n"
            `shouldBe` Refused (text (renderBlockError (MissingSection Coverage)))

    it "rejects a hand-back whose trailers do not parse" $
        settle (lane NeverHandsOver) taken (clean <> "Run: no:run\n")
            `shouldBe` Refused (text "Run: no:run is no run id")

    it "rejects a block whose events the run refuses, with the run's reason" $
        settle
            (lane NeverHandsOver)
            (const (Just "the shard left the plan"))
            clean
            `shouldBe` Refused (text "the shard left the plan")

    it "hands over while files assigned the slot stay unread" $
        settle
            (lane (Remaining (Set.fromList [path "src/Api.hs", path "src/Ui.hs"])))
            taken
            clean
            `shouldBe` Accepted [FileReviewed blockers (Planned api) (path "src/Api.hs")] AwaitWord []

    it "ends READY once the slot's attempts read every file left" $
        settle (lane (Remaining (Set.fromList [path "src/Api.hs"]))) taken clean
            `shouldBe` Accepted [FileReviewed blockers (Planned api) (path "src/Api.hs")] ReadyWord []

    it "takes a worker's own FAILED, adding nothing" $
        settle (lane NeverHandsOver) taken "FAILED out of calls\n"
            `shouldBe` Accepted [] FailedWord []

    it "takes a group's verdict on each requirement it lists" $
        settle
            AttemptCtx
                { slot = group'
                , diffFiles = files
                , listed = Set.fromList [rid "R1"]
                , freshIds = []
                , handover = NeverHandsOver
                }
            taken
            (clean <> "## Requirements\nR1 Not met the store drops the id\n")
            `shouldBe` Accepted
                [ FileReviewed (GroupId 1) (Planned api) (path "src/Api.hs")
                , RequirementJudged group' (rid "R1") NotMet (text "the store drops the id")
                ]
                ReadyWord
                []

    describe "its Gap lines" $ do
        it "log as gaps met here by the reviewer, its hand-back taken" $
            gapsOf taken (clean <> gapLine) `shouldBe` [truncates]

        it "log as gaps however it settles: refused, or the worker's own FAILED" $
            map
                (gapsOf taken)
                ["READY\nOk.\n" <> gapLine, "FAILED out of calls\n" <> gapLine]
                <> [gapsOf (const (Just "the shard left the plan")) (clean <> gapLine)]
                `shouldBe` replicate 3 [truncates]

        it "log none from a hand-back with none, or whose trailers do not parse" $
            map (gapsOf taken) [clean, clean <> gapLine <> "Run: no:run\n"]
                `shouldBe` [[], []]

    describe "reportError, the reviewer's own check" $ do
        it "names why a report does not parse" $
            map
                (reportError (lane NeverHandsOver))
                ["READY\nOk.\n", clean <> "Run: no:run\n"]
                `shouldBe` [ Just (text (renderBlockError (MissingSection Coverage)))
                           , Just (text "Run: no:run is no run id")
                           ]

        it "names the first finding bullet that reads as no finding, so none drops" $
            reportError (lane NeverHandsOver) (twoFindings "READY" <> noPath)
                `shouldBe` Just (text (renderBlockError (MalformedLine Findings "F3 :3 Major no path")))

        it "passes a report that parses, its own FAILED too" $
            map (reportError (lane NeverHandsOver)) [clean, "FAILED out of calls\n"]
                `shouldBe` [Nothing, Nothing]
  where
    taken = const Nothing
    settle ctx refusal = snd . settleAttempt ctx here reviewer refusal
    gapsOf refusal = fst . settleAttempt (lane NeverHandsOver) here reviewer refusal
    gapLine = "Gap: harness tool papercut the diff tool truncates\n"
    truncates =
        Gapped
            Gap
                { source = Harness
                , kind = Tool
                , severity = Gap.Papercut
                , area = here
                , text =
                    fromMaybe
                        (error "the gap's text is one line")
                        (parseGapText "the diff tool truncates")
                , reporter = reviewer
                , evidence = []
                }

here :: GapArea
here = GapArea (flattened "review_agents")

reviewer :: AgentRole
reviewer = AgentRole "blockers-reviewer"

-- | The blockers lane's slot on the api shard, its attempts leaving it so.
lane :: Remaining -> AttemptCtx
lane handover =
    AttemptCtx
        { slot = Slot blockers (Planned api)
        , diffFiles = files
        , listed = Set.empty
        , freshIds = map findingId ["1.blockers.4", "1.blockers.5", "1.blockers.6"]
        , handover
        }

blockers :: ReviewerId
blockers = LaneId BlockersLane

group' :: Slot
group' = Slot (GroupId 1) (Planned api)

api :: ShardId
api = shardId "api"

files :: Set Path
files = Set.fromList (map path ["src/Api.hs", "src/Types.hs", "src/Ui.hs"])

-- | A clean review of src/Api.hs.
clean :: Text
clean = "READY\n## Coverage\nsrc/Api.hs\n## Findings\nnone\n"

-- | Two findings written F2 then F1, the second under git's b/ prefix.
twoFindings :: Text -> Text
twoFindings line1 =
    Text.unlines
        [ line1
        , "## Coverage"
        , "src/Api.hs"
        , "src/Types.hs"
        , "## Findings"
        , "F2 b/src/Types.hs Minor the second"
        , "   it breaks"
        , "   Fix: mend it"
        , "F1 src/Api.hs:3 Major the first"
        , "   it breaks"
        , "   Fix: mend it"
        ]

-- | A review of src/Api.hs with one finding under this header.
apiFinding :: Text -> Text
apiFinding header =
    Text.unlines
        [ "READY"
        , "## Coverage"
        , "src/Api.hs"
        , "## Findings"
        , header
        , "   it breaks"
        , "   Fix: mend it"
        ]

-- | A finding bullet whose place names no file.
noPath :: Text
noPath = "F3 :3 Major no path\n   it breaks\n   Fix: mend it\n"

raised :: Text -> Location -> Severity -> Text -> Finding FindingId
raised fid location severity title =
    Finding
        { id = findingId fid
        , location
        , severity
        , title = text title
        , why = text "it breaks"
        , fix = text "mend it"
        }
