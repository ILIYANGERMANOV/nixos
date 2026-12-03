{- | The advice at every state of the engineer, 10x and architect flows, pinned as
main printed it: a change to the kernel's algebra (such as the Route) must
leave what @state next@ tells an agent in these flows as it was. Beside them,
the line 'deliver' prints for each 'Action' arm, for a user's lead and a
child's: the dry-run harness reads its advice kinds from these files.
-}
module State.Protocol.AdviceGoldenSpec (spec) where

import Control.Applicative ((<|>))
import Data.List.NonEmpty (NonEmpty (..))
import Data.Maybe (isNothing)
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as Text
import State.Category.Effect (Waiting (..))
import State.Category.Fuel (Fuel (..))
import State.Category.Graph (Node (..), OpenGraph, placeName, places)
import State.Category.Path (forkPasses, joinPasses)
import State.Category.Step (stateNameText)
import State.Golden (golden)
import State.Protocol.Advice (
    Action (..),
    Assignment (..),
    End (..),
    Facts (..),
    advise,
    deliver,
    nothingRead,
 )
import State.Protocol.Advice qualified as Advice (Action (Stopped))
import State.Protocol.Printed (printed)
import State.Protocol.Record (commandOption)
import State.Review.Reviewer (Depth (..), LockedReviewer (..), Reviewer (..))
import State.Review.Seed (
    DiffFacts (..),
    Tier (..),
    Tiered (..),
    Triviality (..),
 )
import State.Run.Ask (Kind (..), QId (..), Question (..))
import State.Run.Event (
    AgentRole (..),
    Event (..),
    Harness (..),
    LedFlow (..),
    Link (..),
    Parent (..),
    PlanCall (..),
    Principal (..),
    RunFlow (..),
    Shape (..),
    Slice (..),
    SliceEnding (..),
    SliceMove (..),
    SpanEnding (..),
    SpanId (..),
    SpanStart (..),
    Start (..),
    Stop (..),
    StopReason (..),
    unreported,
 )
import State.Run.EventGen (
    absolutePath,
    fuelSet,
    logOf,
    oneLine,
    requirementId,
    runId,
    sliceId,
    sliceOf,
    start,
    titled,
 )
import State.Run.Fold (
    RunState (..),
    Triaging (..),
    Worker (..),
    WorkerNode (..),
    replay,
 )
import State.Run.RunGen (
    architectGraph,
    g,
    loadSteps,
    mergeSha,
    plainTask,
    reviewGraph,
    runAt,
    tenXAt,
    tenXGraph,
    toSlice,
 )
import State.Step.Artifact (
    Branch (..),
    ReviewTarget (..),
    TaskId (..),
    Url (..),
 )
import State.Step.Build (Outcome (SliceDone))
import State.Step.Catalog (outcome)
import State.Step.ReviewRun (Outcome (TierDone))
import State.Table (Steps)
import Test.Hspec (Spec, describe, it, runIO)

spec :: Spec
spec = describe "the advice at every state" $ do
    steps <- runIO loadSteps
    it "of the engineer, at each Fuel, is as main printed it" $
        golden
            "advice/engineer.txt"
            ( Text.unlines
                [everyState steps g (runAt [fuelSet fuel]) | fuel <- [Low, Balanced, Max]]
            )
    it "of the 10x, at its fan-out of two tasks, is as main printed it" $
        golden
            "advice/10x.txt"
            ( everyState
                steps
                tenXGraph
                (tenXAt (plainTask "t1" [] :| [plainTask "t2" ["t1"]]) [])
            )
    it "of the engineer's slices, at slice and their await, is as pinned" $
        golden "advice/slices.txt" (Text.unlines (map (slicesAt steps) sliceScenes))
    it
        "of a review run, its blockers and one group planted, none sent, is as pinned"
        $ golden "advice/review.txt" (everyState steps reviewGraph reviewAt)
    it "of the architect, at each Fuel, is as main printed it" $
        golden
            "advice/architect.txt"
            ( Text.unlines
                [ everyState steps architectGraph (architectAt fuel)
                | fuel <- [Low, Balanced, Max]
                ]
            )
    it "of each action, as a user's lead and a child's deliver it, is as pinned" $
        golden "advice/arms.txt" (Text.unlines (concatMap armLines arms))
  where
    -- A Balanced review of a diff from main, tiered code: blockers and a group of R1 planted.
    reviewAt =
        either
            (error . show)
            id
            ( replay
                reviewGraph
                ( logOf
                    ( Started
                        ( Start
                            (Reviews (ReviewsFrom (Branch "main")))
                            "notes"
                            (ByUser OwnPr)
                            Set.empty
                            (absolutePath "/work")
                            Nothing
                        )
                        :| [ fuelSet Balanced
                           , Took
                                mempty
                                (outcome (TierDone (Tiered (Code NotTrivial) (DiffFacts False False))))
                           , ReviewerPlanted (Locked (Blockers Standard))
                           , ReviewerPlanted (Grouped 1 (requirementId 1 :| []))
                           ]
                    )
                )
            )
    architectAt fuel =
        either
            (error . show)
            id
            ( replay
                architectGraph
                ( logOf
                    ( Started
                        ( Start
                            (Leads Architect)
                            "notes"
                            (ByUser OwnPr)
                            Set.empty
                            (absolutePath "/work")
                            Nothing
                        )
                        :| [fuelSet fuel]
                    )
                )
            )

{- | A titled run of the engineer from @slice@ on: at this Fuel, these
events past the draft PR.
-}
data Scene = Scene Text Fuel [Event]

-- | What @state next@ prints for a scene, under its title.
slicesAt :: Steps -> Scene -> Text
slicesAt steps (Scene title fuel events) =
    "== " <> title <> "\n" <> printed run (advise steps g noFacts run)
  where
    run = runAt (fuelSet fuel : toSlice <> events)

{- | The slice step with none drawn and with four; the slices' await with #548's
mix (merged, ready, running on a changed brief, waiting), with a stale
hand-back, with a slice out of retries, with every slice running, and with
every slice dropped: while an implementer still runs, and with none, which
leaves the await.
-}
sliceScenes :: [Scene]
sliceScenes =
    [ Scene "slice, none drawn" Max []
    , Scene "slice, four drawn" Max fourDrawn
    , Scene
        "implementers, one merged, one ready, one running on a changed brief, one waiting"
        Max
        ( toImplement
            <> sentDone "S1"
            <> [ merged "S1"
               , sent "S3" 1
               , SliceChanged (Slice (sliceId "S3") [] (titled "build S3, then test it"))
               ]
        )
    , Scene
        "implementers, S1 and S3 merged, S2 done, S4 waiting"
        Max
        ( toImplement
            <> sentDone "S1"
            <> [merged "S1"]
            <> sentDone "S3"
            <> [merged "S3"]
            <> sentDone "S2"
        )
    , Scene
        "implementers, a changed slice's worker handed back its old brief"
        Max
        ( toImplement
            <> [ sent "S1" 1
               , SliceChanged (Slice (sliceId "S1") [] (titled "build S1, then test it"))
               , SliceMoved (sliceId "S1") (WorkerEnded 1 BriefDone)
               ]
        )
    , Scene
        "implementers, a slice handed back unfinished"
        Max
        ( toImplement
            <> [sent "S1" 1, SliceMoved (sliceId "S1") (WorkerEnded 1 BriefHandedOver)]
        )
    , Scene
        "implementers at Low, a slice failed once, another out of retries"
        Low
        ( toImplement
            <> [sent "S1" 1, failed "S1", sent "S1" 1, failed "S1"]
            <> [sent "S3" 1, failed "S3"]
        )
    , Scene
        "implementers, S1 and S3 running"
        Max
        (toImplement <> [sent "S1" 1, sent "S3" 1])
    , Scene
        "implementers, S1's worker ended with no hand-back recorded, S3 running"
        Max
        (endedSilently (toImplement <> [sent "S1" 1, sent "S3" 1, spanFor "S1"]))
    , Scene
        "implementers, every slice dropped, an implementer briefed for no slice running"
        Max
        ( toImplement
            <> [implementerSpan "Build it.\n"]
            <> dropAll
        )
    , Scene
        "implementers, every slice dropped and no implementer running: the await is left"
        Max
        (toImplement <> dropAll)
    ]
  where
    fourDrawn =
        [ SliceAdded (sliceOf "S1" [])
        , SliceAdded (sliceOf "S2" ["S1"])
        , SliceAdded (sliceOf "S3" [])
        , SliceAdded (sliceOf "S4" ["S2", "S3"])
        ]
    toImplement = fourDrawn <> [Took mempty (outcome SliceDone)]
    dropAll = map (SliceDropped . sliceId) ["S4", "S2", "S3", "S1"]
    sent slice version = SliceMoved (sliceId slice) (WorkerSent version)
    sentDone slice = [sent slice 1, SliceMoved (sliceId slice) (WorkerEnded 1 BriefDone)]
    failed slice = SliceMoved (sliceId slice) (WorkerEnded 1 BriefFailed)
    merged slice = SliceMoved (sliceId slice) (SliceMerged mergeSha)
    spanFor slice = implementerSpan ("Slice: " <> slice <> "\nBrief: v1\n\nBuild it.\n")
    implementerSpan brief =
        SpanStarted
            ( SpanStart
                (AgentRole "implementer")
                (AgentRole "implementer")
                (Harness "claude-code")
                brief
                Nothing
                Nothing
            )
    -- The span the events end with ends with no hand-back: its seq follows the start, the Fuel and 'toSlice'.
    endedSilently events =
        events
            <> [ SpanEnded
                    (SpanId (fromIntegral (1 + length toSlice + length events)))
                    NoHandback
                    unreported
               ]

{- | Each line 'deliver' prints for an action, under its arm's name and its
lead: the user's, which may do anything, and a fan-out child's, which may
do nothing of its own and hands its questions to its parent.
-}
armLines :: Action -> [Text]
armLines action =
    [ "== " <> armName action <> ", " <> lead <> " lead\n" <> deliver from action
    | (lead, from) <- [("user", userLead), ("child", childLead)]
    ]
  where
    userLead = start {interface = Set.fromList [minBound .. maxBound]}
    childLead =
        start
            { principal = ByRole (Parent (runId "p1") Direct) OwnPr ChildConfirms
            , interface = Set.empty
            }

-- | One action per arm of 'deliver', 'Run' with one option and with several.
arms :: [Action]
arms =
    [ Spawn (AgentRole "implementer") (Just (ForSlice (sliceId "S1")))
    , Ask Design "which store?"
    , Triage question RulesOrForwards
    , Triage question RulesOnly
    , Triage question ForwardsOnly
    , AwaitAnswer question
    , OnHold question (oneLine "the plan waits on it")
    , AwaitOn Ci "https://pr/1"
    , Resume (runId "c1") "with the answer to c1:1: postgres"
    , TriageStop (runId "c1") (Just (TaskId "t1")) (Stop Blocked "no access")
    , TriageHandback (AgentRole "implementer") (oneLine "FAILED tests red")
    , AwaitWorker (Worker (AgentRole "fixer") (AgentRole "fixer") 7 OnNoNode)
    , AwaitChildren (TaskId "t1" :| [TaskId "t2"])
    , AwaitMerge
        ((TaskId "t1", Just (Url "https://pr/1")) :| [(TaskId "t2", Nothing)])
    , Run (commandOption "state record plan.done" "the plan is written" :| [])
    , Run
        ( commandOption "state record gather.enough" "on to plan"
            :| [commandOption "state record gather.research" "spawns a researcher"]
        )
    , Advice.Stopped (Stop OutOfRounds "review")
    , Done (OutputEnd (Just (Url "https://pr/1")))
    ]
  where
    question = Question (QId (runId "r7f2") 1) Design (oneLine "which store?")

-- | An action's arm, so a new 'Action' constructor stops the build here.
armName :: Action -> Text
armName = \case
    Spawn {} -> "spawn"
    Ask {} -> "ask"
    Triage _ RulesOrForwards -> "triage, rules or forwards"
    Triage _ RulesOnly -> "triage, rules only"
    Triage _ ForwardsOnly -> "triage, forwards only"
    AwaitAnswer {} -> "await answer"
    OnHold {} -> "on hold"
    AwaitOn {} -> "await on"
    Resume {} -> "resume"
    TriageStop {} -> "triage stop"
    TriageHandback {} -> "triage hand-back"
    AwaitWorker {} -> "await worker"
    AwaitChildren {} -> "await children"
    AwaitMerge {} -> "await merge"
    Run (_ :| []) -> "run one"
    Run (_ :| _ : _) -> "run several"
    Advice.Stopped {} -> "stopped"
    Done {} -> "done"

noFacts :: Facts
noFacts = nothingRead

-- | The run moved to each state of the graph in turn, and what @state next@ prints there.
everyState :: Steps -> OpenGraph -> RunState -> Text
everyState steps flowGraph run =
    Text.unlines
        [ "== "
            <> stateNameText (placeName place)
            <> "\n"
            <> printed moved (advise steps flowGraph noFacts moved)
        | place <- Set.toList (places flowGraph)
        , -- A parallel's fork state and a pure join pass at once: no run rests there.
        isNothing (forkPasses flowGraph place <|> joinPasses flowGraph place)
        , let moved = run {at = At place}
        ]
