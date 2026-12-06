module State.Protocol.AdviceLintSpec (spec) where

import Data.List.NonEmpty (NonEmpty (..))
import Data.Maybe (isJust)
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as Text
import Hedgehog (cover, discard, forAll, forAllWith, (===))
import Hedgehog.Gen qualified as Gen
import State.Category.Graph (OpenGraph)
import State.Protocol.Advice (advise, nothingRead)
import State.Protocol.AdviceLint (Problem (..), Violation (..), lint)
import State.Protocol.Printed (printed)
import State.Run.Event (
    Branch (..),
    DraftPr (..),
    Event (Started),
    Link (..),
    Parent (..),
    Principal (..),
    Shape (..),
    Start (..),
 )
import State.Run.EventGen (logOf, runId, start)
import State.Run.Fold (RunState (..), replay)
import State.Run.RunGen (
    architectGraph,
    g,
    genAcceptedOn,
    loadSteps,
    reviewGraph,
    runAt,
    tenXGraph,
 )
import State.Step.Artifact (PlanCall (..), Url (..))
import Test.Hspec (Spec, describe, it, runIO, shouldBe)
import Test.Hspec.Hedgehog (hedgehog)

spec :: Spec
spec = describe "the advice lint" $ do
    steps <- runIO loadSteps
    it
        "flags nothing state next prints at a generated run of any flow, for a user's lead or a child"
        . hedgehog
        $ do
            (name, flow) <- forAllWith (Text.unpack . fst) (Gen.element flows)
            (who, from) <- forAllWith (Text.unpack . fst) (Gen.element principals)
            events <- forAll (genAcceptedOn [] flow)
            run <-
                either (const discard) pure (replay flow (logOf (Started from :| events)))
            cover 5 "a child" (who == "child")
            cover 2 "drafted" (isJust run.drafted)
            cover 2 "a 10x" (name == "10x")
            lint run (printed run (advise steps flow nothingRead run)) === []

    describe "flags" $ do
        it "a one-letter placeholder" $
            problems "  state rule r1:1 --why <w>" `shouldBe` [Terse "w"]
        it "a placeholder the run knows, its notes" $
            problems "  write `<notes>/plan.md`" `shouldBe` [Unfilled "notes"]
        it "a PR's url once the run's draft is recorded" $
            map
                (.problem)
                (lint (fresh {drafted = Just draft}) "  state record ready.done <pr-url>")
                `shouldBe` [Unfilled "pr-url"]
        it "a worker named by its span" $
            problems "AWAIT worker fixer span 7" `shouldBe` [SpanCode]
        it "an event outside its state record command" $
            problems "    re_review.clean - on to describe"
                `shouldBe` [BareEvent "re_review.clean"]
        it "a scoped event outside its state record command" $
            problems "  then record `gather/research.spawned`."
                `shouldBe` [BareEvent "gather/research.spawned"]
        it "an unindented fix line" $
            problems "fix: state next" `shouldBe` [UnindentedFix]

    describe "passes" $ do
        it "an event its state record command names, with the agent's slots" $
            problems "RUN state record plan.done <path> - on to simplify_plan" `shouldBe` []
        it "a choice and a nested requirement id" $
            problems
                "    state record group.done [R<number>,... ...] --x <met|not-met|unverified>"
                `shouldBe` []
        it "a PR's url before any draft" $
            problems "    state record draft.done <pr-url> <base> <branch> - on to slice"
                `shouldBe` []
  where
    problems = map (.problem) . lint fresh
    fresh = runAt []
    draft =
        DraftPr (Url "https://github.com/o/r/pull/1") (Branch "main") (Branch "feat-x")

flows :: [(Text, OpenGraph)]
flows =
    [ ("engineer", g)
    , ("10x", tenXGraph)
    , ("architect", architectGraph)
    , ("review", reviewGraph)
    ]

-- | A user's lead, which may do anything, and a fan-out child's, which may do nothing of its own.
principals :: [(Text, Start)]
principals =
    [ ("user", start)
    ,
        ( "child"
        , start
            { principal = ByRole (Parent (runId "p1") Direct) OwnPr ChildConfirms
            , interface = Set.empty
            }
        )
    ]
