module State.Protocol.BindingSpec (spec) where

import Data.Char (isSpace)
import Data.Text qualified as Text
import Hedgehog (Gen, forAll, tripping, (===))
import Hedgehog.Gen qualified as Gen
import Hedgehog.Range qualified as Range
import State.Protocol.Binding
import State.Run.Event (SessionId (..))
import State.Run.EventGen (genRunId, runId)
import State.Run.Id (runIdText)
import Test.Hspec (Spec, describe, it, shouldBe)
import Test.Hspec.Hedgehog (hedgehog)

spec :: Spec
spec = describe "the agent-to-run binding" $ do
    describe "init's run line" $ do
        it "run_line_round_trips" . hedgehog $ do
            line <- forAll genRunLine
            tripping line renderRunLine runLineIn

        it "run_line_read_from_init_output" . hedgehog $ do
            line <- forAll genRunLine
            verb <- forAll (Gen.element ["started", "resumed"])
            runLineIn
                (Text.unlines [verb <> " " <> runIdText line.run, renderRunLine line])
                === Just line

        it "keeps the spaces of a toplevel, which comes last" $
            runLineIn "run 0a1b2c3d /tmp/notes /home/me/my repo"
                `shouldBe` Just (RunLine (runId "0a1b2c3d") "/tmp/notes" "/home/me/my repo")

        it "reads no run line off a line that is no whole run line" $
            map
                runLineIn
                [ "started 0a1b2c3d"
                , "run 0a1b2c3d /tmp/notes"
                , "run 0a1b2c3d  /top"
                , "running 0a1b2c3d /n /t"
                , ""
                ]
                `shouldBe` replicate 5 Nothing

    describe "a binding's file" $ do
        it "binding_is_the_run_of_the_run_line_it_holds" . hedgehog $ do
            line <- forAll genRunLine
            bindingIn (renderRunLine line) === Just (Binding line.run)

        it "reads the run id off an old three-field line, a toplevel with spaces too" $
            bindingIn "run 0a1b2c3d /tmp/notes /home/me/my repo"
                `shouldBe` Just (Binding (runId "0a1b2c3d"))

        it "reads no binding off a line that is no run line" $
            map
                bindingIn
                ["started 0a1b2c3d", "running 0a1b2c3d /n /t", "run h /n /t", ""]
                `shouldBe` replicate 4 Nothing

    describe "where a hook finds the caller's run" $ do
        let binding = Binding (runId "0a1b2c3d")
        it
            "is the bound run, for the session's agent and a subagent alike"
            $ [ resolve key (Just binding) "/work"
              | key <- [Main, AgentKey (AgentId "a1")]
              ]
                `shouldBe` replicate 2 (Just (BoundRun (runId "0a1b2c3d")))

        it "is the run at the session's own directory for its unbound agent" $
            resolve Main Nothing "/work" `shouldBe` Just (RunAt "/work")

        it "is none for an unbound subagent, whose directory is its spawner's" $
            resolve (AgentKey (AgentId "a1")) Nothing "/work" `shouldBe` Nothing

    describe "the store" $ do
        it "lives under XDG_STATE_HOME, else HOME's .local/state, a relative one unset" $
            [ storeRoot (Just "/xdg") (Just "/home/me")
            , storeRoot Nothing (Just "/home/me")
            , storeRoot (Just "rel") (Just "/home/me")
            , storeRoot Nothing Nothing
            ]
                `shouldBe` [ Just "/xdg/state/bindings"
                           , Just "/home/me/.local/state/state/bindings"
                           , Just "/home/me/.local/state/state/bindings"
                           , Nothing
                           ]

        it "keeps the run store beside the bindings, in one file" $
            [ runStore (Just "/xdg") (Just "/home/me")
            , runStore Nothing (Just "/home/me")
            , runStore Nothing Nothing
            ]
                `shouldBe` [ Just "/xdg/state/kernel-v2.db"
                           , Just "/home/me/.local/state/state/kernel-v2.db"
                           , Nothing
                           ]

        it "keeps a session's agents and their stashed hand-backs side by side" $
            [ ( bindingFile <$> slotOf "/b" (SessionId "s1") key
              , stashFile <$> slotOf "/b" (SessionId "s1") key
              )
            | key <- [Main, AgentKey (AgentId "a1")]
            ]
                `shouldBe` [ (Just "/b/s1/main", Just "/b/s1/handback-main.json")
                           , (Just "/b/s1/a1", Just "/b/s1/handback-a1.json")
                           ]

        it
            "writes nowhere outside the store for a session or agent id that is no file name"
            $ [ slotOf "/b" (SessionId session) key
              | (session, key) <-
                    [ ("..", Main)
                    , ("s/../..", Main)
                    , ("", Main)
                    , ("s1", AgentKey (AgentId "../x"))
                    , ("s1", AgentKey (AgentId "."))
                    ]
              ]
                `shouldBe` replicate 5 Nothing

{- | A run line init prints: its run id init's (no whitespace), a notes dir
init's parser takes (no whitespace), and any toplevel on one line.
-}
genRunLine :: Gen RunLine
genRunLine =
    RunLine
        <$> Gen.filter (not . Text.any isSpace . runIdText) genRunId
        <*> Gen.string (Range.linear 1 30) (Gen.filter (not . isSpace) Gen.unicode)
        <*> Gen.string (Range.linear 1 30) (Gen.filter (/= '\n') Gen.unicode)
