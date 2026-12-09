module State.Protocol.AttemptSpec (spec) where

import Data.Set (Set)
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as Text
import State.Protocol.Attempt (AttemptCtx (..), Settled (..), settleAttempt)
import State.Review.Finding (
    Finding (..),
    FindingId,
    Location (..),
    Path,
    Severity (..),
 )
import State.Review.Fixtures (findingId, line, path, rid, text)
import State.Review.Handback (BlockError (..), Section (..), renderBlockError)
import State.Review.Log (RaisedIn (..), Remaining (..))
import State.Review.Reviewer (Lane (..), ReviewerId (..))
import State.Review.Slot (ShardRef (..), Slot (..))
import State.Run.Event (
    Event (FileReviewed, FindingRaised, RequirementJudged),
    TokenWord (..),
 )
import State.Run.EventGen (shardId)
import State.Run.Id (ShardId)
import State.Step.Artifact (Judgement (..))
import Test.Hspec (Spec, describe, it, shouldBe)

spec :: Spec
spec = describe "State.Protocol.Attempt" $ do
    it
        "takes a READY block: each file read, each finding under the next free id in F<k> order"
        $ settleAttempt (lane NeverHandsOver) taken (twoFindings "READY")
            `shouldBe` Accepted
                [ FileReviewed blockers (Planned api) (path "src/Api.hs")
                , FileReviewed blockers (Planned api) (path "src/Types.hs")
                , FindingRaised
                    (ThisRound (Planned api))
                    (raised "1.blockers.4" (AtLine (path "src/Api.hs") (line 3)) Major "the first")
                , FindingRaised
                    (ThisRound (Planned api))
                    (raised "1.blockers.5" (InFile (path "src/Types.hs")) Minor "the second")
                ]
                ReadyWord

    it "reads a hand-back with no token as READY, so its block is taken too" $
        settleAttempt (lane NeverHandsOver) taken (twoFindings "Done.")
            `shouldBe` settleAttempt (lane NeverHandsOver) taken (twoFindings "READY")

    it "rejects a READY with no block, saying what to write" $
        settleAttempt (lane NeverHandsOver) taken "READY\nOk.\n"
            `shouldBe` Refused (text (renderBlockError (MissingSection Coverage)))

    it "rejects a hand-back whose trailers do not parse" $
        settleAttempt (lane NeverHandsOver) taken (clean <> "Run: no:run\n")
            `shouldBe` Refused (text "Run: no:run is no run id")

    it "rejects a block whose events the run refuses, with the run's reason" $
        settleAttempt
            (lane NeverHandsOver)
            (const (Just "the shard left the plan"))
            clean
            `shouldBe` Refused (text "the shard left the plan")

    it "hands over while files assigned the slot stay unread" $
        settleAttempt
            (lane (Remaining (Set.fromList [path "src/Api.hs", path "src/Ui.hs"])))
            taken
            clean
            `shouldBe` Accepted [FileReviewed blockers (Planned api) (path "src/Api.hs")] AwaitWord

    it "ends READY once the slot's attempts read every file left" $
        settleAttempt (lane (Remaining (Set.fromList [path "src/Api.hs"]))) taken clean
            `shouldBe` Accepted [FileReviewed blockers (Planned api) (path "src/Api.hs")] ReadyWord

    it "takes a worker's own FAILED, adding nothing" $
        settleAttempt (lane NeverHandsOver) taken "FAILED out of calls\n"
            `shouldBe` Accepted [] FailedWord

    it "takes a group's verdict on each requirement it lists" $
        settleAttempt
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
  where
    taken = const Nothing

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
