module State.Protocol.AdviceLintSpec (spec) where

import Data.List.NonEmpty (NonEmpty (..))
import Data.Maybe (isJust)
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as Text
import Hedgehog (cover, discard, forAll, forAllWith, (===))
import Hedgehog.Gen qualified as Gen
import State.Category.Graph (OpenGraph)
import State.Protocol.Advice (
    Action (..),
    Advice (..),
    End (..),
    advise,
    drained,
    heldBy,
    nothingRead,
 )
import State.Protocol.AdviceLint (
    Problem (..),
    Violation (..),
    firstLineProblems,
    lint,
 )
import State.Protocol.Hook qualified as Hook
import State.Protocol.Printed (printed)
import State.Protocol.Record (commandOption)
import State.Protocol.Relay qualified as Relay
import State.Run.Event (
    AgentRole (..),
    Branch (..),
    DraftPr (..),
    Event (Started),
    Link (..),
    Parent (..),
    Principal (..),
    Shape (..),
    Start (..),
    Waiting (Ci),
 )
import State.Run.EventGen (logOf, runId, start)
import State.Run.Fold (
    RunState (..),
    Worker (..),
    WorkerNode (..),
    leadsChildRuns,
    replay,
 )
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
            handing <-
                forAll (Gen.element [Nothing, Just Relay.Drains, Just Relay.HandedOn])
            ending <- forAll (Gen.element endings)
            let workers = Hook.atWork steps run
                advised = advise steps flow nothingRead run
                -- As the shell delivers it: held by a worker still at work, then drained in handover mode.
                held =
                    heldBy
                        run.start
                        (filter (not . leadsChildRuns flow . (.family)) workers)
                        advised
                advice =
                    maybe
                        held
                        (\h -> drained ending h Relay.OwesNone workers run.fans held)
                        handing
            cover 5 "a child" (who == "child")
            cover 2 "drafted" (isJust run.drafted)
            cover 2 "a 10x" (name == "10x")
            cover 5 "drained in handover mode" (advice /= held)
            lint run advice (printed run advice) === []

    -- The generated runs never hold a hand-back behind a worker: the shell's 'heldBy' alone.
    it
        "flags nothing state next prints for a child's lead held by its worker at work"
        $ let held = heldBy child [fixer] (stub (Done (OutputEnd Nothing)))
              run = fresh {start = child}
           in lint run held (printed run held) `shouldBe` []

    describe "flags" $ do
        it "a first line with no all-capitals token" $
            firstLineProblems start run1 "run state next" `shouldBe` [NoToken]
        it "a wait on a worker with no words on what to do" $
            firstLineProblems start awaitWorker "AWAIT worker fixer (spawned at event 7)"
                `shouldBe` [NoTail]
        it "a second missed-hook fallback in one block" $
            problems
                "  if a hook missed: run state record a.spawned once\n  if a hook missed: pipe it in"
                `shouldBe` [FallbackAgain]
        it "an indented line holding more than one fact" $
            problems ("  " <> Text.replicate 161 "x")
                `shouldBe` [LongFact 161]
        it "a one-letter placeholder" $
            problems "  state rule r1:1 --why <w>" `shouldBe` [Terse "w"]
        it "a placeholder the run knows, its notes" $
            problems "  write `<notes>/plan.md`" `shouldBe` [Unfilled "notes"]
        it "a PR's url once the run's draft is recorded" $
            map
                (.problem)
                ( lint
                    (fresh {drafted = Just draft})
                    (stub run1)
                    "RUN state next\n  state record ready.done <pr-url>"
                )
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
        it "a wait on a worker that says what to do" $
            firstLineProblems
                start
                awaitWorker
                "AWAIT worker fixer (spawned at event 7) - end your turn; its hand-back wakes you"
                `shouldBe` []
        it "a hand-back line, copied as written, with no tail" $
            firstLineProblems
                child
                (AwaitOn Ci "https://pr/1")
                "HANDBACK AWAIT ci https://pr/1"
                `shouldBe` []
        it "a long missed-hook fallback" $
            problems ("  if a hook missed: " <> Text.replicate 200 "x")
                `shouldBe` []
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
    -- The lines under a first line that breaks no rule.
    problems = map (.problem) . lint fresh (stub run1) . ("RUN state next\n" <>)
    fresh = runAt []
    run1 = Run (commandOption "state next" "read the advice" :| [])
    fixer = Worker (AgentRole "fixer") (AgentRole "fixer") 7 OnNoNode
    awaitWorker = AwaitWorker fixer
    child = snd (last principals)
    draft =
        DraftPr (Url "https://github.com/o/r/pull/1") (Branch "main") (Branch "feat-x")

-- | An advice whose first line takes this action, nothing else: for a lint of hand-written lines.
stub :: Action -> Advice
stub action = Advice action [] ("at plan: a step you run" :| []) [] [] "" False

-- | How a session in handover mode ends, one of each kind.
endings :: [Relay.Ending]
endings =
    [ Relay.Launches "relay r1 1 'resume r1'"
    , Relay.UserResumes "/engineer resume r1"
    , Relay.EndsByHand
    ]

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
