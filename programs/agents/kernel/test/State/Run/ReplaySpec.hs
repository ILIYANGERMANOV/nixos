{- | An in-flight 10x log, as rows a kernel stored, replays to the same run:
what @state show@, @state next@ and @state resume@ print of it is pinned. The
rows are fixed text written once (@state dump@'s JSON Lines), so the test
reads old bytes through the store's decode path, never a re-encode by this
kernel.
-}
module State.Run.ReplaySpec (spec) where

import Data.Aeson (Value, eitherDecodeStrictText, encode, withObject, (.:))
import Data.Aeson.Types (Parser, parseEither)
import Data.ByteString.Lazy qualified as LBS
import Data.Entity.Event (EventRow (..))
import Data.Foldable (toList)
import Data.List.NonEmpty (NonEmpty (..))
import Data.Map.Strict qualified as Map
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Text.Encoding (decodeUtf8)
import Data.Text.IO qualified as Text
import Effects.Log (Logged (..), loggedUntil, shipped)
import State.Cli.Resume qualified as Resume
import State.Cli.View (showRun)
import State.Golden (golden)
import State.Protocol.Advice (Facts (..), advise)
import State.Protocol.Printed (printed)
import State.Run.Event (Envelope)
import State.Run.Fold (RunState, replay, unvoided)
import State.Run.RunGen (loadSteps, tenXGraph)
import State.Table (Steps)
import Test.Hspec (Spec, describe, it, runIO)

spec :: Spec
spec = describe "an in-flight 10x log, as stored" $ do
    steps <- runIO loadSteps
    stored <- runIO (Text.readFile fixture)
    it
        "replays to the run it was: its tasks, held wakes, children and the advice at its await"
        (golden "replay/10x-inflight.txt" (views steps (replayed stored)))

{- | Written by the kernel of the fan-out ("State.Run.Fan"), never since: a
breakdown of six tasks, a stacked one rebased once its base merged, one
merged, one in CI with a held wake acted on and one still held, one in
review, one in a round and respawned, one parked, one added, then a restart
and a resume.
-}
fixture :: FilePath
fixture = "test/golden/replay/10x-inflight.jsonl"

-- | The run's log, read from the rows as the store reads them, and the run it replays to.
replayed :: Text -> (NonEmpty Envelope, RunState)
replayed stored = case loggedUntil shipped Nothing (map rowOf (Text.lines stored)) of
    Left unread -> error ("a stored row does not read: " <> show unread)
    Right Logged {events = []} -> error "the fixture holds no event"
    Right Logged {events = first : rest} ->
        (first :| rest, either (error . show) id (replay tenXGraph (first :| rest)))

-- | What @state show@, @state next@ and @state resume@ print of the run.
views :: Steps -> (NonEmpty Envelope, RunState) -> Text
views steps (logged, state) =
    Text.unlines
        [ "== state show"
        , showRun steps tenXGraph state (fst (unvoided (toList logged)))
        , "== state next"
        , printed state (advise steps tenXGraph (Facts Nothing Nothing []) state)
        , "== state resume"
        , Resume.packet (Resume.Input state logged Map.empty)
        ]

{- | A row from its @state dump@ line. Its @data@ object is printed again by
aeson, which keeps every key and value: the event decoder reads the JSON, not
its spacing or key order.
-}
rowOf :: Text -> EventRow
rowOf line = either (error . ("not a dump line: " <>)) id $ do
    value <- eitherDecodeStrictText line
    parseEither parser value
  where
    parser :: Value -> Parser EventRow
    parser = withObject "dump line" $ \o -> do
        payload <- o .: "data"
        EventRow
            <$> o .: "run_id"
            <*> o .: "seq"
            <*> o .: "schema_version"
            <*> o .: "type"
            <*> o .: "time"
            <*> o .: "session_id"
            <*> o .: "head_sha"
            <*> o .: "hook_digest"
            <*> pure (decodeUtf8 (LBS.toStrict (encode (payload :: Value))))
