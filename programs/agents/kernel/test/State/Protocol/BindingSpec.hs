module State.Protocol.BindingSpec (spec) where

import Data.Char (isSpace)
import Data.Text qualified as Text
import Hedgehog (Gen, forAll, tripping, (===))
import Hedgehog.Gen qualified as Gen
import State.Protocol.Binding
import State.Run.Event (SessionId (..))
import State.Run.EventGen (genModel, genRunId, runId)
import State.Run.Id (RunId, runIdText)
import Test.Hspec (Spec, describe, it, shouldBe)
import Test.Hspec.Hedgehog (hedgehog)

spec :: Spec
spec = describe "the agent-to-run binding" $ do
    describe "the run id line, a binding's file and init's output" $ do
        it "binding_round_trips" . hedgehog $ do
            binding <- forAll genBinding
            tripping binding renderBinding bindingIn

        it "binding_read_from_init_output" . hedgehog $ do
            binding <- forAll genBinding
            verb <- forAll (Gen.element ["started", "resumed"])
            bindingIn
                ( Text.unlines
                    [ verb <> " " <> runIdText binding
                    , renderBinding binding
                    , "next: state next"
                    ]
                )
                === Just binding

        it "reads no binding off a line that is no whole run id line" $
            map
                bindingIn
                [ "started 0a1b2c3d"
                , "run 0a1b2c3d /tmp/notes /home/me/my repo"
                , "run 0a1b2c3d "
                , "running 0a1b2c3d"
                , "run h"
                , ""
                ]
                `shouldBe` replicate 6 Nothing

    describe "the model a session started with, in its model file" $ do
        it "model_round_trips" . hedgehog $ do
            model <- forAll genModel
            tripping model renderModel modelIn

        it "reads no model off a file that names none" $
            map modelIn ["", "{}", "deepseek", "{\"provider_name\":\"deepseek\"}"]
                `shouldBe` replicate 4 Nothing

    describe "where a hook finds the caller's run" $ do
        let binding = runId "0a1b2c3d"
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

-- | A binding to a run init started: its id init's hex, so no whitespace.
genBinding :: Gen RunId
genBinding = Gen.filter (not . Text.any isSpace . runIdText) genRunId
