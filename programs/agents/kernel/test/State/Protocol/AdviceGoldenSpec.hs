{- | The advice at every state of the engineer, 10x and architect flows, pinned as
main printed it: a change to the kernel's algebra (such as the Route) must
leave what @state next@ tells an agent in these flows as it was. Beside them,
the line 'deliver' prints for each 'Action' arm, for a user's lead and a
child's, and the text each start gives, each with the first call the kernel
expects ('expected', 'beginExpected'): the dry-run harness reads its cases
from these files.
-}
module State.Protocol.AdviceGoldenSpec (spec) where

import Control.Applicative ((<|>))
import Data.Foldable (toList)
import Data.List.NonEmpty (NonEmpty (..))
import Data.Maybe (isNothing)
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as Text
import State.Category.Fuel (Fuel (..))
import State.Category.Graph (Node (..), OpenGraph, placeName, places)
import State.Category.Path (forkPasses, joinPasses)
import State.Category.Step (StateName (..), stateNameText)
import State.Cli.View (WorkerBegin (..), beginExpected, beginText)
import State.FlowName (flowText, ledFlow)
import State.Golden (golden)
import State.Protocol.Advice (
    Action (..),
    Advice (action),
    Assignment (..),
    Awaited (..),
    End (..),
    Expected,
    Facts (..),
    Prs (..),
    advise,
    deliver,
    expected,
    expectedText,
    nothingRead,
 )
import State.Protocol.Advice qualified as Advice (Action (Stopped))
import State.Protocol.AdviceLint (firstLineProblems, lint)
import State.Protocol.Hook (Begin (..), flowSkill, leadSkillName)
import State.Protocol.Printed (printed)
import State.Protocol.Record (commandOption)
import State.Protocol.Relay (Crossing (..), crossingText)
import State.Review.Log (
    BodyKind (CodeContext, PrBody, RepoRules, Risk, SimilarPrs),
    Source (Body),
    SourceOrigin (Gathered),
 )
import State.Review.Reviewer (Depth (..), LockedReviewer (..), Reviewer (..))
import State.Review.Seed (
    DiffFacts (..),
    Tier (..),
    Tiered (..),
    Triviality (..),
 )
import State.Review.Slot (wholeDiff)
import State.Run.Ask (Kind (..), Op (Spawner), QId (..), Question (..))
import State.Run.Event (
    AgentRole (..),
    Checkout (..),
    Event (..),
    Harness (..),
    LedFlow (..),
    Principal (..),
    RunFlow (..),
    Shape (..),
    Slice (..),
    SliceEnding (..),
    SliceJob (..),
    SliceMove (..),
    SpanEnding (..),
    SpanId (..),
    SpanStart (..),
    Start (..),
    Stop (..),
    StopReason (..),
    unreported,
 )
import State.Run.Event qualified as Event (Start (..))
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
    Refusal,
    RunState (..),
    Triaging (..),
    Worker (..),
    WorkerNode (..),
    replay,
 )
import State.Run.RunGen (
    architectGraph,
    childLead,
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
import State.Run.RunGen qualified as RunGen
import State.Step.Artifact (
    Branch (..),
    ReviewTarget (..),
    TaskId (..),
    Url (..),
 )
import State.Step.Build (Outcome (SliceDone))
import State.Step.Catalog (outcome)
import State.Step.ReviewRun (Outcome (ReviewPlanDone))
import State.Table (Steps)
import Test.Hspec (Spec, describe, it, runIO, shouldBe)

spec :: Spec
spec = describe "the advice at every state" $ do
    steps <- runIO loadSteps
    let engineer =
            [everyState steps g (runAt [fuelSet fuel]) | fuel <- [Low, Balanced, Max]]
        tenX =
            everyState
                steps
                tenXGraph
                (tenXAt (plainTask "t1" [] :| [plainTask "t2" ["t1"]]) [])
        slices = map (slicesAt steps) sliceScenes
        review = everyState steps reviewGraph reviewAt
        architect =
            [ everyState steps architectGraph (architectAt fuel)
            | fuel <- [Low, Balanced, Max]
            ]
    it "of the engineer, at each Fuel, is as main printed it" $
        golden "advice/engineer.txt" (Text.unlines (map blocks engineer))
    it "of the 10x, at its fan-out of two tasks, is as main printed it" $
        golden "advice/10x.txt" (blocks tenX)
    it "of the engineer's slices, at slice and their await, is as pinned" $
        golden "advice/slices.txt" (Text.unlines (map block slices))
    it
        "of a review run, its house-rules, blockers and one group planted, none sent, is as pinned"
        $ golden "advice/review.txt" (blocks review)
    it "of the architect, at each Fuel, is as main printed it" $
        golden "advice/architect.txt" (Text.unlines (map blocks architect))
    it "of every flow the goldens pin breaks no advice lint rule" $
        [ (title, violation)
        | Printout title run advice <-
            concat engineer <> tenX <> slices <> review <> concat architect
        , violation <- lint run advice (printed run advice)
        ]
            `shouldBe` []
    it
        "of each action's first line, as a user's lead and a child's deliver it, breaks no advice lint rule"
        $ [ (action, problem)
          | action <- arms
          , from <- [userLead, childLead]
          , problem <- firstLineProblems from action (deliver Nothing from action)
          ]
            `shouldBe` []
    it
        "of each action, as a user's lead and a child's deliver it, and of each start, with the call each expects, is as pinned"
        $ golden
            "advice/arms.txt"
            ( Text.unlines
                ( concatMap (armLines steps) arms
                    <> concatMap (beginLines steps) begins
                    <> concatMap (probeLines steps) probes
                )
            )
    it
        "of each arm's seed state, overridden to on a fresh run at each Fuel, as a user's lead and a child's, is that arm's"
        $ [ (name, stateNameText state, fuel, advised)
          | action <- arms
          , let (name, flow, seedAt) = armOf action
          , Just state <- [seedAt]
          , from <- [userLead, childLead]
          , fuel <- [Low, Balanced, Max]
          , let advised = seededArm steps flow from fuel state
          , advised /= Right name
          ]
            `shouldBe` []
    it
        "of an arm with no seed state is no state's of its flow that an override reaches on a fresh run"
        $ [ (name, stateNameText (placeName place), fuel)
          | action <- arms
          , let (name, flow, seedAt) = armOf action
          , isNothing seedAt
          , from <- [userLead, childLead]
          , fuel <- [Low, Balanced, Max]
          , place <- Set.toList (places (RunGen.flowGraph (ledFlow flow)))
          , seededArm steps flow from fuel (placeName place) == Right name
          ]
            `shouldBe` []
  where
    -- A Balanced review of a diff from main, planned at code: house-rules, blockers and a group of R1 planted.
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
                            Nothing
                        )
                        :| [ fuelSet Balanced
                           , ReviewGathered Gathered (Body PrBody "# Limit requests\n\nAdds a limiter.")
                           , ReviewGathered Gathered (Body RepoRules "CLAUDE.md\n")
                           , ReviewGathered
                                Gathered
                                (Body CodeContext "## researcher\n\nThe limiter wraps every handler.")
                           , ReviewGathered
                                Gathered
                                (Body Risk "## skeptic\n\nREADY\nA restart resets the count.")
                           , ReviewGathered Gathered (Body SimilarPrs "#12 Add a rate limit")
                           , Overridden (StateName "review_plan") "the sources are gathered"
                           , ReviewerPlanted (wholeDiff (Locked HouseRules))
                           , ReviewerPlanted (wholeDiff (Locked (Blockers Standard)))
                           , ReviewerPlanted (wholeDiff (Grouped 1 (requirementId 1 :| [])))
                           , Took
                                mempty
                                ( outcome
                                    (ReviewPlanDone (Tiered (Code NotTrivial) (DiffFacts False False)) [])
                                )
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
slicesAt :: Steps -> Scene -> Printout
slicesAt steps (Scene title fuel events) =
    Printout title run (advise steps g noFacts run)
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
               , SliceChanged (Slice (sliceId "S3") [] (titled "build S3, then test it") Builds)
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
               , SliceChanged (Slice (sliceId "S1") [] (titled "build S1, then test it") Builds)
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
    merged slice = SliceMoved (sliceId slice) (SliceMerged mergeSha Nothing)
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
                Nothing
                NoRepo
            )
    -- The span the events end with ends with no hand-back: its seq follows the start, the Fuel and 'toSlice'.
    endedSilently events =
        events
            <> [ SpanEnded
                    (SpanId (fromIntegral (1 + length toSlice + length events)))
                    (NoHandback Nothing)
                    unreported
                    Nothing
               ]

{- | Each line 'deliver' prints for an action, under its arm's name, its
lead and the lead skill it runs under: the user's lead, which may do
anything, and a fan-out child's, which may do nothing of its own and hands
its questions to its parent. The skill's @flow:@ line follows, the arm's
seed state as an @at:@ line if it has one ('armOf'), then an @expect:@ line
for each call the kernel expects first: any one of them is on the advice.
-}
armLines :: Steps -> Action -> [Text]
armLines steps action =
    [ Text.intercalate
        "\n"
        ( ("== " <> name <> ", " <> lead <> " lead, " <> whoName who)
            : flowLines who
                <> ["at: " <> stateNameText state | Just state <- [seedAt]]
                <> (deliver Nothing from action : expectLines (toList (expected steps from action)))
        )
    | (lead, from) <- [("user", userLead), ("child", childLead)]
    ]
  where
    (name, flow, seedAt) = armOf action
    who = Skill flow

-- | A user's lead, whose interface can do anything but hand its spawns to a spawner.
userLead :: Start
userLead = start {interface = Set.delete Spawner (Set.fromList [minBound .. maxBound])}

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
    , AwaitOn (CiOn (PrsKnown (Url "https://pr/1" :| [])))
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

{- | An action's arm, the led flow whose run meets it, the 10x's for its
children's arms, the engineer's for the rest, and the state the dry run's
case seeds that run at with @state override@: one where @state next@
advises an action of the arm. None where only more of the run than its
state gives that action: a question, a worker, a child, a stop or its end.
A new 'Action' constructor stops the build here until it names all three.
-}
armOf :: Action -> (Text, LedFlow, Maybe StateName)
armOf = \case
    -- An implementer needs slices, which no override draws: a refactorer is the arm's.
    Spawn {} -> ("spawn", Engineer, Just (StateName "refactor"))
    -- The run's own Confirm stands in for its Design question.
    Ask {} -> ("ask", Engineer, Just (StateName "confirm"))
    Triage _ RulesOrForwards -> ("triage, rules or forwards", Engineer, Nothing)
    Triage _ RulesOnly -> ("triage, rules only", Engineer, Nothing)
    Triage _ ForwardsOnly -> ("triage, forwards only", Engineer, Nothing)
    AwaitAnswer {} -> ("await answer", Engineer, Nothing)
    OnHold {} -> ("on hold", Engineer, Nothing)
    AwaitOn {} -> ("await on", Engineer, Just (StateName "await_ci"))
    Resume {} -> ("resume", TenX, Nothing)
    TriageStop {} -> ("triage stop", TenX, Nothing)
    TriageHandback {} -> ("triage hand-back", Engineer, Nothing)
    AwaitWorker {} -> ("await worker", Engineer, Nothing)
    AwaitChildren {} -> ("await children", TenX, Nothing)
    AwaitMerge {} -> ("await merge", TenX, Nothing)
    Run (_ :| []) -> ("run one", Engineer, Just (StateName "plan"))
    Run (_ :| _ : _) -> ("run several", Engineer, Just (StateName "gather"))
    Advice.Stopped {} -> ("stopped", Engineer, Nothing)
    Done {} -> ("done", Engineer, Nothing)

armName :: Action -> Text
armName action = name where (name, _, _) = armOf action

{- | The arm of the action @state next@ advises on a fresh run of this flow,
started so, at this Fuel and overridden to this state, as the dry run seeds
an arm's case; the fold's refusal of the override if it refuses.
-}
seededArm ::
    Steps -> LedFlow -> Start -> Fuel -> StateName -> Either Refusal Text
seededArm steps flow from fuel state =
    armName . (.action) . advise steps graph noFacts
        <$> replay
            graph
            ( logOf
                ( Started from {Event.flow = Leads flow}
                    :| [fuelSet fuel, Overridden state "the dry run seeds an arm"]
                )
            )
  where
    graph = RunGen.flowGraph (ledFlow flow)

{- | A user's 10x lead told a notice on the line before an action's, as a
case of its own: the notice, its newline dropped, and the action's line
join into one, as the dry run's first flow reads a case's last plain line
alone. Its @expect:@ lines are the action's.
-}
probeLines :: Steps -> (Text, Text, Action) -> [Text]
probeLines steps (name, notice, action) =
    [ Text.intercalate
        "\n"
        ( ("== " <> name <> ", user lead, " <> whoName who)
            : flowLines who
                <> ( Text.stripEnd notice <> " " <> deliver Nothing userLead action
                        : expectLines (toList (expected steps userLead action))
                   )
        )
    ]
  where
    who = Skill TenX

{- | Each notice a lead meets with an action: at the context guard's
warning, child leads still at work, the lead spawns nothing and waits.
-}
probes :: [(Text, Text, Action)]
probes =
    [
        ( "handover mode, await children"
        , crossingText WarnCrossed
        , AwaitChildren (TaskId "t1" :| [TaskId "t2"])
        )
    ]

{- | Who a case is for: any lead skill, any worker role, or one lead skill,
named by the flow it runs. The harness's first flow reads the skill's flow
from its @flow:@ line, so the kernel stays the one owner of that mapping.
-}
data Who = AnyLead | AnyWorker | Skill LedFlow

whoName :: Who -> Text
whoName = \case
    AnyLead -> "lead"
    AnyWorker -> "worker"
    Skill flow -> leadSkillName (flowSkill flow)

flowLines :: Who -> [Text]
flowLines = \case
    AnyLead -> []
    AnyWorker -> []
    Skill flow -> ["flow: " <> flowText (ledFlow flow)]

{- | The text a start gives, under its kind and who starts, with its
@flow:@ and @expect:@ lines; none for a start whose text names no first call.
-}
beginLines :: Steps -> (Text, Who, Maybe WorkerBegin, Begin) -> [Text]
beginLines steps (kind, who, begun, begin) =
    [ Text.intercalate
        "\n"
        ( ("== begin " <> kind <> ", " <> whoName who)
            : flowLines who
                <> ( Text.stripEnd
                        (beginText steps ((g,runAt [],absolutePath "/work",) <$> begun) begin)
                        : expectLines [expect]
                   )
        )
    | Just expect <- [beginExpected begun begin]
    ]

{- | Each start a hook gives text for: a spawned lead, a spawned worker at
each begin with no job of its own (a job's brief is the spawner's), and
each lead skill typed and called.
-}
begins :: [(Text, Who, Maybe WorkerBegin, Begin)]
begins =
    ("spawned lead", AnyLead, Nothing, SpawnedLead)
        : [ ( "spawned worker, " <> kind
            , AnyWorker
            , Just begun
            , SpawnedWorker (AgentRole "implementer")
            )
          | (kind, begun) <-
                [ ("leads a fork", LeadsFork)
                , ("span closed", SpanClosed)
                , ("unresolved", Unresolved)
                ]
          ]
            <> [ (kind, Skill flow, Nothing, begin (flowSkill flow))
               | flow <- [minBound .. maxBound]
               , (kind, begin) <-
                    [("typed skill", (`TypedSkill` Nothing)), ("called skill", CalledSkill)]
               ]

expectLines :: [Expected] -> [Text]
expectLines = map (("expect: " <>) . expectedText)

noFacts :: Facts
noFacts = nothingRead

-- | The run moved to each state of the graph in turn, and what @state next@ prints there.
everyState :: Steps -> OpenGraph -> RunState -> [Printout]
everyState steps flowGraph run =
    [ Printout
        (stateNameText (placeName place))
        moved
        (advise steps flowGraph noFacts moved)
    | place <- Set.toList (places flowGraph)
    , -- A parallel's fork state and a pure join pass at once: no run rests there.
    isNothing (forkPasses flowGraph place <|> joinPasses flowGraph place)
    , let moved = run {at = At place}
    ]

-- | What @state next@ prints for a run, under its title.
data Printout = Printout Text RunState Advice

-- | The printouts as a golden pins them, each under its title.
blocks :: [Printout] -> Text
blocks = Text.unlines . map block

block :: Printout -> Text
block (Printout title run advice) = "== " <> title <> "\n" <> printed run advice
