{- | The main session's context relay over the doubles (#473): the warning
the @warn@ hook records, the spawns @route@ then refuses, what @state relay@
prints at a turn's end, and the drive step @state init@ prints on the factory.
-}
module State.Cli.Shell.RelaySpec (spec) where

import Control.Monad (replicateM_)
import Data.Aeson (Value (..), object, (.=))
import Data.IORef (IORef, modifyIORef')
import Data.Map.Strict qualified as Map
import Data.Set qualified as Set
import Data.Text qualified as Text
import Data.Text.Encoding (decodeUtf8Lenient)
import State.Cli.Shell.World
import State.Golden (golden)
import Test.Hspec (Spec, before, describe, it, shouldBe, shouldSatisfy)

spec :: Spec
spec = describe "the context relay over the doubles" $ before newWorld $ do
    describe "state relay" $ do
        it "prints idle before the warning, then one nudge, then the clear" $ \world -> do
            _ <- startedRun world
            before' <- state world ["relay"]
            _ <- hook world "warn" pastWarning
            nudged <- state world ["relay"]
            cleared <- state world ["relay"]

            pure
                ( golden
                    "relay/lines.txt"
                    (foldMap (decodeUtf8Lenient . (.stdout)) [before', nudged, cleared])
                )

        it "prints idle in a session bound to no run" $ \world ->
            relayLine world `shouldReturnSatisfy` (== "idle")

        it "records the nudge it prints, once" $ \world -> do
            _ <- startedRun world
            _ <- hook world "warn" pastWarning
            replicateM_ 3 (state world ["relay"])

            types <- loggedEvents world
            (count "context_warned" types, count "nudged" types) `shouldBe` (1, 1)

        it "clears with no nudge once the agent handed over past the warning" $ \world -> do
            _ <- startedRun world
            _ <- hook world "warn" pastWarning
            _ <- succeeded =<< state world handover

            relayLine world `shouldReturnSatisfy` ("clear Resume run " `Text.isPrefixOf`)

        it "clears with the prompt state prompt prints for the run" $ \world -> do
            run <- startedRun world
            _ <- hook world "warn" pastWarning
            _ <- succeeded =<< state world handover
            cleared <- relayLine world

            prompt <- succeeded =<< state world ["prompt", run]
            cleared `shouldBe` ("clear " <> Text.strip (Text.concat prompt))

        it "stays idle while a spawned agent is at work" $ \world -> do
            _ <- startedRun world
            _ <- hook world "spawn" (spawned "researcher")
            _ <- hook world "warn" pastWarning

            relayLine world `shouldReturnSatisfy` (== "idle")

        it "stays idle while a question waits for its answer, but not once it is parked" $ \world -> do
            _ <- startedRun world
            qid <- askedQId world ["--kind", "Design", "which", "store?"]
            _ <- hook world "warn" pastWarning
            asking <- relayLine world
            _ <-
                succeeded =<< state world ["answer", qid, "--park", "the", "user", "is", "away"]
            parked <- relayLine world

            (asking, Text.takeWhile (/= ' ') parked) `shouldBe` ("idle", "nudge")

        it "is idle again in the generation a session start begins" $ \world -> do
            _ <- startedRun world
            _ <- hook world "warn" pastWarning
            _ <- hook world "resume" sessionStart

            relayLine world `shouldReturnSatisfy` (== "idle")

        it "reads the run the named session's main agent is bound to" $ \world -> do
            run <- startedRun world
            putFile
                world
                (bindings <> "/main")
                ("run " <> run <> " " <> Text.pack notes <> " /work\n")
            _ <- hook world "warn" pastWarning

            said <- succeeded =<< state world ["relay", "--session", "s1"]

            take 1 (map (Text.takeWhile (/= ' ')) said) `shouldBe` ["nudge"]

    describe "the warn hook" $ do
        it "records the main session's warning once a generation" $ \world -> do
            _ <- startedRun world
            said <- traverse (hook world "warn") [pastWarning, pastWarning]
            _ <- hook world "resume" sessionStart
            _ <- hook world "warn" pastWarning

            types <- loggedEvents world
            (map (.out) said, count "context_warned" types) `shouldBe` ([[], []], 2)

        it "records nothing for a subagent" $ \world -> do
            _ <- startedRun world
            _ <-
                hook
                    world
                    "warn"
                    ( toolRan
                        (object ["id" .= String "a1", "role" .= String "engineer"])
                        warnLimit
                    )

            types <- loggedEvents world
            count "context_warned" types `shouldBe` 0

        it "records nothing below the warning" $ \world -> do
            _ <- startedRun world
            said <- hook world "warn" (toolRan Null (warnLimit - 1))

            types <- loggedEvents world
            (said.out, count "context_warned" types) `shouldBe` ([], 0)

        it "tells, recording nothing, when it is installed with no warning" $ \world -> do
            _ <- startedRun world
            modifyIORef' world (\w -> w {env = Map.delete "STATE_CONTEXT_WARN" w.env})
            said <- hook world "warn" pastWarning

            types <- loggedEvents world
            ( any ("STATE_CONTEXT_WARN is not set" `Text.isInfixOf`) said.out
                , count "context_warned" types
                )
                `shouldBe` (True, 0)

    describe "route" $ do
        it "denies the main session's spawn in a warned generation, naming the handover" $ \world -> do
            run <- startedRun world
            putFile
                world
                (bindings <> "/main")
                ("run " <> run <> " " <> Text.pack notes <> " /work\n")
            allowed <- hook world "route" (spawned "researcher")
            _ <- hook world "warn" pastWarning
            denied <- hook world "route" (spawned "researcher")

            (allowed.out, denied.out)
                `shouldSatisfy` \(a, d) ->
                    null a
                        && any ("\"decision\":\"deny\"" `Text.isInfixOf`) d
                        && any ("state handover --reason context" `Text.isInfixOf`) d

        it "lets a subagent spawn in a warned generation" $ \world -> do
            run <- startedRun world
            let binding = "run " <> run <> " " <> Text.pack notes <> " /work\n"
            putFile world (bindings <> "/main") binding
            putFile world (bindings <> "/a1") binding
            _ <- hook world "warn" pastWarning

            said <- hook world "route" (spawnedBy "engineer" "a1" "researcher")

            said.out `shouldBe` []

    describe "state init's drive step" $ do
        it "names factory-ctl drive for the user's 10x run on the factory" $ \world -> do
            onFactory world
            said <-
                succeeded =<< state world ["init", "--notes", Text.pack notes, "--flow", "10x"]

            filter ("drive: factory-ctl drive " `Text.isPrefixOf`) said
                `shouldSatisfy` ((== 1) . length)

        it "names none for an engineer run on the factory" $ \world -> do
            onFactory world
            said <- succeeded =<< state world ["init", "--notes", Text.pack notes]

            filter ("drive:" `Text.isPrefixOf`) said `shouldBe` []

        it "names none in a session a driver hosts" $ \world -> do
            onFactory world
            modifyIORef' world (\w -> w {env = Map.insert "KATEGORY_DRIVEN" "1" w.env})
            said <-
                succeeded =<< state world ["init", "--notes", Text.pack notes, "--flow", "10x"]

            filter ("drive:" `Text.isPrefixOf`) said `shouldBe` []

        it "names none off the factory" $ \world -> do
            said <-
                succeeded =<< state world ["init", "--notes", Text.pack notes, "--flow", "10x"]

            filter ("drive:" `Text.isPrefixOf`) said `shouldBe` []
  where
    pastWarning = toolRan Null warnLimit
    count name = length . filter (== name)
    handover =
        [ "handover"
        , "--reason"
        , "context"
        , "--summary"
        , "half done"
        , "--next"
        , "state next"
        ]
    relayLine world = Text.strip . Text.concat <$> (succeeded =<< state world ["relay"])
    shouldReturnSatisfy action p = action >>= (`shouldSatisfy` p)

-- | @factory-ctl@ on @PATH@, as on the software factory.
onFactory :: IORef World -> IO ()
onFactory world =
    modifyIORef'
        world
        ( \w ->
            w
                { env = Map.insert "PATH" "/run/bin" w.env
                , executables = Set.insert "/run/bin/factory-ctl" w.executables
                }
        )

bindings :: FilePath
bindings = "/home/.local/state/state/bindings/s1"
