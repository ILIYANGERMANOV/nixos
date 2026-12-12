module State.Cli.ShellSpec (spec) where

import Data.List (nub)
import Data.List.NonEmpty (NonEmpty (..))
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as Text
import Effects.Store.Connection (Durability (..))
import Hedgehog (Gen, annotateShow, cover, forAll, forAllWith, (===))
import Hedgehog.Gen qualified as Gen
import Hedgehog.Range qualified as Range
import Numeric.Natural (Natural)
import State.Category.Fuel (Fuel (Balanced))
import State.Cli.Command (Command (OnRun), RunCommand (Record), parseCommand)
import State.Cli.Shell (recordedEvent, storeDurability)
import State.Run.Codec (taskIdText)
import State.Run.Event
import State.Run.Event qualified as Event (Start (..))
import State.Run.EventGen (
    bareGap,
    fuelSet,
    genTasks,
    ijson,
    listedOf,
    logOf,
    runId,
    start,
    stopgapKey,
    titled,
 )
import State.Run.Fold (RunState (..), replay)
import State.Run.RunGen (childOf, loadSteps, plainTask, taskAddArgs, tenXGraph)
import State.Run.Stopgap (StopgapAt (..))
import State.Step.Artifact qualified as Artifact (Task (..))
import State.Step.Fan (Outcome (BreakdownDone), engineers)
import State.Table (Steps)
import Test.Hspec (Spec, describe, it, runIO, shouldBe)
import Test.Hspec.Hedgehog (hedgehog)

spec :: Spec
spec = describe "State.Cli.Shell" $ do
    steps <- runIO loadSteps
    it
        "keeps the store fully synced unless argv opens with --store-durability unsynced"
        $ do
            storeDurability ["next"] `shouldBe` (Full, ["next"])
            storeDurability ["next", "--store-durability", "unsynced"]
                `shouldBe` (Full, ["next", "--store-durability", "unsynced"])
            storeDurability ["--store-durability", "unsynced", "next"]
                `shouldBe` (Unsynced, ["next"])

    it
        "names, on every task event it records, the breakdown the run holds the task in"
        . hedgehog
        $ do
            tasks <- forAll genTasks
            gaps <- forAll (Gen.int (Range.linear 0 4))
            again <- forAll Gen.bool
            let listed = taskList tasks
                -- Its tasks added at the breakdown step, from seq n on, then the plan closed.
                brokenAt n added =
                    [TaskAdded n task | task <- added]
                        <> [stepTook (BreakdownDone engineers TasksAdded)]
                -- Each epic a base names is opened before the breakdown.
                opens =
                    [ EpicMoved epic (Opens (Repo "o" "r") (Branch "epic"))
                    | epic <- nub [epic | OnEpic epic <- map (.base) listed]
                    ]
                -- The first breakdown's seq: the start is seq 0, then the Fuel, the epics, the gaps and the override.
                first = fromIntegral (gaps + length opens + 3)
                {- A second breakdown, with no agent at work, starts a fresh
                fan-out: after the first's adds, its close and the override. -}
                newest = if again then first + fromIntegral (length listed) + 2 else first
                newestTasks = if again then map renamed listed else listed
                state =
                    replayed
                        ( [fuelSet Balanced]
                            <> opens
                            <> replicate gaps (Gapped (bareGap "a gap"))
                            <> [Overridden (StateName "breakdown") "agreed"]
                            <> brokenAt first listed
                            <> concat
                                [ Overridden (StateName "breakdown") "re-plan" : brokenAt newest newestTasks
                                | again
                                ]
                        )
            task <- forAll (Gen.element newestTasks)
            (argv, expected) <- forAllWith (show . fst) (genRecording task)
            cover 10 "a second breakdown" again
            annotateShow newest
            recordedIn steps state argv === Just (expected newest)

    it "copies a resumed child's task from its spawned" $
        recordedIn
            steps
            ( replayed
                [ fuelSet Balanced
                , Overridden (StateName "breakdown") "agreed"
                , stepTook (BreakdownDone engineers (listedOf (plainTask "t1" [] :| [])))
                , Spawned (childOf "c1" "t1")
                ]
            )
            ["record", "resumed", "c1"]
            `shouldBe` Just (Resumed (runId "c1") (Just (TaskRef (TaskId "t1") 1)))

-- | A 10x run of these events after its start, at seq 0.
replayed :: [Event] -> RunState
replayed events =
    either
        (error . show)
        id
        (replay tenXGraph (logOf (Started start {Event.flow = Leads TenX} :| events)))

-- | The event @state <argv>@ records; none when refused.
recordedIn :: Steps -> RunState -> [Text] -> Maybe Event
recordedIn steps state argv = case parseCommand steps argv of
    Right (_, Right (OnRun (Record recording))) ->
        either
            (const Nothing)
            Just
            ( recordedEvent
                tenXGraph
                state
                state.requirements
                Nothing
                Set.empty
                Nothing
                99
                recording
            )
    _ -> Nothing

{- | A recording naming the task, and the event it writes given the seq of
the breakdown that holds the task.
-}
genRecording :: Task -> Gen ([Text], Natural -> Event)
genRecording task =
    Gen.element
        [ (["record", "spawning", name], Spawning . ref)
        , (["record", "held", name, url], \n -> Held (ref n) (Url url))
        , (["record", "acted", name, url], \n -> ActedOn (ref n) (Url url))
        ,
            ( ["record", "task", name, "merged", url]
            , \n -> TaskMoved (ref n) (Merged (Url url))
            )
        ,
            ( ["record", "task", name, "parked", "not", "needed"]
            , \n -> TaskMoved (ref n) (Parked "not needed" Nothing)
            )
        , (taskAddArgs fix, (`TaskAdded` fix))
        , (["record", "task", "head", name, sha], \n -> TaskHead (ref n) (Sha sha))
        ,
            ( ["record", "task", name, "delivered", url]
            , \n -> TaskMoved (ref n) (Delivered (Url url))
            )
        ,
            ( ["task", "change", name, "--base", "on_default"]
            , (`TaskChanged` task {Artifact.base = OnDefault})
            )
        , (["task", "drop", name], TaskDropped . ref)
        ,
            ( ["record", "user_needed", "add", "the", "key", "--blocks", name]
            , \n -> UserNeeded (Need (titled "add the key") (Set.singleton (ref n)) Nothing)
            )
        ,
            (
                [ "record"
                , "stopgap"
                , "deploy.window"
                , "1"
                , "--task"
                , name
                , "--reason"
                , "restack"
                ]
            , \n ->
                StopgapSet
                    (StopgapAt (Just (ref n)) (stopgapKey "deploy.window"))
                    (ijson "1")
                    (titled "restack")
            )
        ]
  where
    sha = Text.replicate 4 "0123456789"
    name = taskIdText task.id
    ref = TaskRef task.id
    url = "https://github.com/o/r/pull/1"
    fix = plainTask "fix" []

-- | The task under an id no breakdown before names, as a next breakdown adds it.
renamed :: Task -> Task
renamed task =
    task
        { Artifact.id = again task.id
        , Artifact.deps = map again task.deps
        , Artifact.base = case task.base of
            OnDefault -> OnDefault
            OnEpic epic -> OnEpic epic
            OnTask on -> OnTask (again on)
        }
  where
    again (TaskId raw) = TaskId (raw <> "r")
