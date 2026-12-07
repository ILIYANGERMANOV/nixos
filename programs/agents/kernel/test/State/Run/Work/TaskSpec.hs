module State.Run.Work.TaskSpec (spec) where

import Data.Either (fromRight, isLeft, isRight)
import Data.Foldable (for_, toList)
import Data.Graph (graphFromEdges, topSort)
import Data.List (inits)
import Data.List.NonEmpty (NonEmpty (..))
import Data.List.NonEmpty qualified as NonEmpty
import Data.Map.Strict qualified as Map
import Data.Maybe (isJust)
import Data.Set qualified as Set
import Data.Text qualified as Text
import Hedgehog (Gen, assert, cover, forAll, (===))
import Hedgehog.Gen qualified as Gen
import Hedgehog.Range qualified as Range
import Numeric.Natural (Natural)
import State.Category.Fuel (Fuel (..))
import State.Protocol.Handback (Handback (..), parseHandback)
import State.Run.Ask (QId (..), Weight (..), handback)
import State.Run.Event
import State.Run.EventGen (
    genDepsEdit,
    genSaid,
    genSha,
    genTaskAt,
    genTaskId,
    genTaskState,
    genTasks,
    genText,
    oneLine,
    runId,
    tasksOf,
 )
import State.Run.Lifecycle (Barred, Effect (..), Standing (..), transition)
import State.Run.RunGen (plainTask)
import State.Run.Work (
    ChildRefusal (..),
    ChildRun (..),
    Refusal (..),
    Stamp (..),
    Work (..),
    asWork,
    askedBy,
    askerOf,
    latest,
    restarted,
    running,
    triaged,
 )
import State.Run.Work qualified as Work
import State.Run.Work.Task hiding (
    Refusal,
    merged,
    moved,
    resumed,
    spawned,
    spawning,
 )
import State.Run.Work.Task qualified as Task
import State.Step.Artifact qualified as Artifact (Task (..))
import Test.Hspec (Spec, describe, it, shouldBe)
import Test.Hspec.Hedgehog (hedgehog)

spec :: Spec
spec = describe "State.Run.Work.Task" $ do
    it "spawnable_respects_deps_and_agents" . hedgehog $ do
        fan <- forAll genWork
        let picks = spawnable [] fan
            busy =
                [ task
                | task <- listedTasks fan
                , Set.member task.id fan.atWork
                    || Tasked task.id `elem` map (childTaskId . (.child)) (running fan)
                ]
        cover 10 "spawns some" (not (null picks))
        for_ picks $ \task -> do
            assert (not (settled fan task.id))
            assert (task.id `notElem` map (.id) busy)
            assert (all (merged fan) task.deps)
            assert (Tasked task.id `notElem` map (childTaskId . fst) (untriaged fan))
            assert (not (awaitsCi fan task.id))

    it "spawning_or_starting_every_spawnable_task_leaves_none_to_spawn" . hedgehog $ do
        fan <- forAll genWork
        let picks = zip [afterGenWork ..] (spawnable [] fan)
            spawnedAll =
                foldl'
                    ( \current (n, task) ->
                        fromRight current (spawned n [] (childFor ("new" <> tshow n) task.id) current)
                    )
                    fan
                    picks
            spawningAll =
                foldl'
                    (\current (n, task) -> fromRight current (spawning n [] task.id current))
                    fan
                    picks
        (spawnable [] spawnedAll, spawnable [] spawningAll) === ([], [])

    it "spawns every independent task at once, heavy or not" $ do
        let five =
                fresh
                    ( tasksOf
                        ( (plainTask "t1" []) {heavy = True}
                            :| [ (plainTask "t2" []) {heavy = True}
                               , plainTask "t3" []
                               , plainTask "t4" []
                               , plainTask "t5" []
                               ]
                        )
                    )
        map (.id) (spawnable [] five)
            `shouldBe` map TaskId ["t1", "t2", "t3", "t4", "t5"]
        length . (.atWork)
            <$> foldl'
                (\fan (n, task) -> fan >>= spawning n [] task.id)
                (Right five)
                (zip [2 ..] (listedTasks five))
            `shouldBe` Right 5

    it "settles a task whose child finished" $
        settledAfter
            [ spawned 2 [] (childFor "c1" t1)
            , handedBack (runId "c1") (Finished (oneLine "PR #1") Routine)
            ]
            `shouldBe` Right True

    it
        "keeps a finished task open while its PR is in CI, awaits that CI, and builds it no more"
        $ do
            let fan =
                    applied
                        [ spawned 2 [] (childFor "c1" t1)
                        , handedBack (runId "c1") (Finished (oneLine "PR #1") Routine)
                        , moved 3 t1 (InCi (Url "pr"))
                        ]
            (\f -> (settled f t1, map (.id) (spawnable [] f), ciAwaited f)) <$> fan
                `shouldBe` Right (False, [], [Url "pr"])

    it "settles a task in CI once it is recorded in review" $
        settledAfter
            [ spawned 2 [] (childFor "c1" t1)
            , handedBack (runId "c1") (Finished (oneLine "PR #1") Routine)
            , moved 3 t1 (InCi (Url "pr"))
            , moved 4 t1 (InReview (Url "pr"))
            ]
            `shouldBe` Right True

    it
        "leaves a task open after its child stops, to spawn again once the stop is triaged, and counts both tries"
        $ do
            let fan =
                    applied
                        [ spawned 2 [] (childFor "c1" t1)
                        , handedBack (runId "c1") (Ended (Stop Blocked "no access"))
                        ]
            map (.id) . spawnable [] <$> fan `shouldBe` Right []
            (fan >>= spawning 3 [] t1)
                `shouldBe` Left (WorkRefused (StopUntriaged (runId "c1")))
            map (.id) . spawnable [] . triaged (runId "c1") <$> fan `shouldBe` Right [t1]
            (`tries` t1)
                <$> ( fan
                        >>= spawning 3 [] t1 . triaged (runId "c1")
                        >>= spawned 4 [] (childFor "c2" t1)
                    )
                `shouldBe` Right 2

    it "retries no task while its stopped child's question is open" $ do
        let fan =
                triaged (runId "c1")
                    <$> applied
                        [ spawned 2 [] (childFor "c1" t1)
                        , handedBack (runId "c1") (Ended (Stop Blocked "no access"))
                        ]
            asking = [runId "c1"]
        map (.id) . spawnable asking <$> fan `shouldBe` Right []
        (fan >>= spawning 3 asking t1)
            `shouldBe` Left (WorkRefused (AwaitsUser (runId "c1")))
        (fan >>= spawned 3 asking (childFor "c2" t1))
            `shouldBe` Left (WorkRefused (AwaitsUser (runId "c1")))

    it "refuses a child's init on a task whose last stop is not triaged" $
        applied
            [ spawned 2 [] (childFor "c1" t1)
            , handedBack (runId "c1") (Ended (Stop Blocked "no access"))
            , spawned 3 [] (childFor "c2" t1)
            ]
            `shouldBe` Left (WorkRefused (StopUntriaged (runId "c1")))

    it "refuses a second spawn of a task an agent works on" $
        applied [spawning 2 [] t1, spawning 3 [] t1]
            `shouldBe` Left (WorkRefused (AtWork t1))

    it "refuses to resume a child twice before it hands back" $
        applied
            [ spawned 2 [] (childFor "c1" t1)
            , handedBack (runId "c1") (Awaits Ci (oneLine "PR #1"))
            , resumed 3 (runId "c1")
            , resumed 4 (runId "c1")
            ]
            `shouldBe` Left (WorkRefused (ChildAtWork t1 (runId "c1")))

    it
        "frees a task whose child's agent is gone, spending no try, until the child is resumed"
        $ do
            let fan =
                    applied
                        [ spawned 2 [] (childFor "c1" t1)
                        , gone (runId "c1") (Released (oneLine "its session closed"))
                        ]
            ((.atWork) <$> fan, (`tries` t1) <$> fan) `shouldBe` (Right Set.empty, Right 1)
            ((.atWork) <$> (fan >>= resumed 4 (runId "c1")))
                `shouldBe` Right (Set.singleton t1)

    it "refuses a gone agent of no child, and of a child that finished" $
        map
            applied
            [ [gone (runId "c9") (HandoverBy User)]
            ,
                [ spawned 2 [] (childFor "c1" t1)
                , handedBack (runId "c1") (Finished (oneLine "PR #1") Routine)
                , gone (runId "c1") (HandoverBy User)
                ]
            ]
            `shouldBe` [ Left (WorkRefused (UnknownChild (runId "c9") []))
                       , Left (WorkRefused (ChildOver (runId "c1")))
                       ]

    it
        "agrees: the lead sees each child live exactly while the child's own log stands active"
        . hedgehog
        $ do
            steps <- forAll (Gen.list (Range.linear 1 24) genPaired)
            let trail =
                    scanl
                        (\(now, _) (n, step) -> taken now (paired n now step))
                        (pairedStart, Nothing)
                        (zip [2 ..] steps)
                reopens = [verdicts | (_, Just verdicts@(LeadReopens _, _, _)) <- trail]
            cover 10 "a child reopened" (any (\(_, lead, child) -> lead && child) reopens)
            cover 5 "a reopen the lead refused" (any (\(_, lead, _) -> not lead) reopens)
            concatMap (disagreeing . fst) trail === []

    describe "a stopped child reopened" $ do
        let stopped =
                [ spawned 2 [] (childFor "c1" t1)
                , handedBack (runId "c1") (Ended (Stop Replan "the lead died"))
                ]
            reopened = stopped <> [Right . triaged (runId "c1"), resumed 3 (runId "c1")]
        it "runs again under its id, waiting on the lead, its stop no longer to triage" $
            ( \fan ->
                (map (.child.run) (waiting fan), map (.child.run) fan.children, untriaged fan)
            )
                <$> applied reopened
                `shouldBe` Right ([runId "c1"], [runId "c1"], [])
        it "counts as a try, spending the task's one retry" $
            (\fan -> (tries fan t1, Work.retryLeft kind Max fan t1)) <$> applied reopened
                `shouldBe` Right (2, False)
        it "is refused while its stop is not triaged" $
            applied (stopped <> [resumed 3 (runId "c1")])
                `shouldBe` Left (WorkRefused (ChildOver (runId "c1")))
        it "is refused a second time: its retry is spent" $
            applied
                ( reopened
                    <> [ handedBack (runId "c1") (Ended (Stop Blocked "no access"))
                       , Right . triaged (runId "c1")
                       , resumed 4 (runId "c1")
                       ]
                )
                `shouldBe` Left (WorkRefused (ChildOver (runId "c1")))

    it "closes only once every task is merged or parked" $
        map
            (\state -> applied [moved 2 t1 state] >>= closed)
            [InReview (Url "pr"), Merged (Url "pr")]
            `shouldBe` [Left (Task.Unmerged (t1 :| [])), Right ()]

    it "keeps a child running while it asks up or awaits CI" $
        length . running
            <$> applied
                [ spawned 2 [] (childFor "c1" t1)
                , handedBack (runId "c1") (Awaits Ci (oneLine "PR #1"))
                ]
            `shouldBe` Right 1

    it "finds the child a question came from while that question is its latest word" $ do
        let asks = QId (runId "c1") 1
            asked = [spawned 2 [] (childFor "c1" t1), handedBack (runId "c1") (AsksUp asks)]
        map
            (fmap (fmap (.child.run) . (`askedBy` asks)) . applied)
            [asked, asked <> [handedBack (runId "c1") (Finished (oneLine "PR #1") Routine)]]
            `shouldBe` [Right (Just (runId "c1")), Right Nothing]

    it
        "finds the live child that asked a question in any hand-back, as its answer goes down to it"
        $ do
            let first = QId (runId "c1") 1
                asked =
                    [ spawned 2 [] (childFor "c1" t1)
                    , handedBack (runId "c1") (AsksUp first)
                    , handedBack (runId "c1") (AsksUp (QId (runId "c1") 3))
                    ]
            map
                (fmap (fmap (.child.run) . (`askerOf` first)) . applied)
                [asked, asked <> [handedBack (runId "c1") (Finished (oneLine "PR #1") Routine)]]
                `shouldBe` [Right (Just (runId "c1")), Right Nothing]

    it "settles a parked task, so the fan-out may leave" $
        (unsettled <$> applied [moved 2 t1 (Parked "out of scope" Nothing)])
            `shouldBe` Right []

    it "runs a parked task again once an agent or a child takes it" $
        map
            ( fmap (\fan -> (settled fan t1, allParked fan))
                . applied
                . (moved 2 t1 (Parked "later" Nothing) :)
                . pure
            )
            [spawning 3 [] t1, spawned 3 [] (childFor "c1" t1)]
            `shouldBe` replicate 2 (Right (False, False))

    it "runs a parked task again once its waiting child is resumed" $
        (\fan -> (settled fan t1, allParked fan, map (.child.run) (running fan)))
            <$> applied
                [ spawned 2 [] (childFor "c1" t1)
                , handedBack (runId "c1") (Awaits Ci (oneLine "PR #1"))
                , moved 3 t1 (Parked "later" Nothing)
                , resumed 4 (runId "c1")
                ]
            `shouldBe` Right (False, False, [runId "c1"])

    it "respawns a parked task whose last child stopped: parking settled the stop" $
        map
            ( fmap (`tries` t1)
                . applied
                . ( [ spawned 2 [] (childFor "c1" t1)
                    , handedBack (runId "c1") (Ended (Stop Blocked "no access"))
                    , moved 3 t1 (Parked "later" Nothing)
                    ]
                        <>
                  )
            )
            [ [spawning 4 [] t1, spawned 5 [] (childFor "c2" t1)]
            , [spawned 4 [] (childFor "c2" t1)]
            ]
            `shouldBe` replicate 2 (Right 2)

    it "does not leave while a child runs on a task already in review" $
        ( unsettled
            <$> applied
                [ spawned 2 [] (childFor "c1" t1)
                , handedBack (runId "c1") (Awaits Ci (oneLine "PR #1"))
                , moved 3 t1 (InReview (Url "pr"))
                ]
        )
            `shouldBe` Right [t1]

    it "does not settle a task whose PR is in CI" $
        (unsettled <$> applied [moved 2 t1 (InCi (Url "pr"))])
            `shouldBe` Right [t1]

    it "refuses a second child for a task whose child runs" $
        applied [spawned 2 [] (childFor "c1" t1), spawned 3 [] (childFor "c2" t1)]
            `shouldBe` Left (WorkRefused (StillRunning t1 (runId "c1")))

    it "refuses a hand-back from a child that finished" $
        applied
            [ spawned 2 [] (childFor "c1" t1)
            , handedBack (runId "c1") (Finished (oneLine "PR") Routine)
            , handedBack (runId "c1") (Finished (oneLine "PR") Routine)
            ]
            `shouldBe` Left (WorkRefused (ChildOver (runId "c1")))

    it "refuses a hand-back from a child never spawned, naming the children running" $
        applied
            [ spawned 2 [] (childFor "c1" t1)
            , handedBack (runId "c9") (Finished (oneLine "PR") Routine)
            ]
            `shouldBe` Left (WorkRefused (UnknownChild (runId "c9") [runId "c1"]))

    it "refuses a task the breakdown lacks" $
        applied [held (TaskId "t9") (Url "u")]
            `shouldBe` Left (WorkRefused (ChildGraph (Unknown (TaskId "t9"))))

    it "spawns a task only once its dependency merged, not while it is in review" $ do
        let reviewed =
                spawned 2 [] (childFor "c1" t1) twoTasks
                    >>= handedBack (runId "c1") (Finished (oneLine "PR") Routine)
                    >>= moved 3 t1 (InReview (Url "pr"))
        map (.id) (spawnable [] twoTasks) `shouldBe` [t1]
        map (.id) . spawnable [] <$> reviewed `shouldBe` Right []
        map (.id) . spawnable [] <$> (reviewed >>= moved 4 t1 (Merged (Url "pr")))
            `shouldBe` Right [t2]

    it "refuses_any_later_move_of_a_merged_task" . hedgehog $ do
        later <- forAll genTaskState
        (applied [moved 2 t1 (Merged (Url "pr"))] >>= moved 3 t1 later)
            === Left (Task.TaskMerged t1 (Url "pr"))

    it "holds a merged task's same merge already, and no other move" $
        map
            (\later -> holds t1 later <$> applied [moved 2 t1 (Merged (Url "pr"))])
            [ Merged (Url "pr")
            , Merged (Url "other")
            , InReview (Url "pr")
            , Parked "wrong task" Nothing
            ]
            `shouldBe` Right True : replicate 3 (Right False)

    it "holds_no_move_of_a_task_not_merged" . hedgehog $ do
        -- A move taken that leaves the task unmerged.
        before <-
            forAll
                ( Gen.filter
                    (either (const False) (not . (`merged` t1)) . applied . pure . moved 2 t1)
                    genTaskState
                )
        later <- forAll genTaskState
        (holds t1 later <$> applied [moved 2 t1 before]) === Right False

    it "awaits the merge of a dependency in review" $
        mergesAwaited <$> moved 2 t1 (InReview (Url "pr")) twoTasks
            `shouldBe` Right [t1]

    it "leaves the fan-out with its tasks idle in review" $
        (unsettled <$> applied [moved 2 t1 (InReview (Url "pr"))]) `shouldBe` Right []

    it "spawns no task whose dependency is parked: it never merges" $
        map (.id) . spawnable [] <$> moved 2 t1 (Parked "out of scope" Nothing) twoTasks
            `shouldBe` Right []

    it "counts the fan-out all parked only once every task is" $
        map
            (fmap allParked)
            [ moved 2 t1 (Parked "out of scope" Nothing) twoTasks
            , moved 2 t1 (Parked "a" Nothing) twoTasks >>= moved 3 t2 (Parked "b" Nothing)
            ]
            `shouldBe` [Right False, Right True]

    describe "an added task" $ do
        it "is spawnable at once, its dependencies merged" $
            map (.id) . spawnable []
                <$> ( moved 2 t1 (Merged (Url "pr")) oneTask
                        >>= added PastBreakdown 1 (plainTask "fix" ["t1"])
                    )
                `shouldBe` Right [TaskId "fix"]

        it "waits for its dependency's merge as any task" $
            map (.id) . spawnable []
                <$> (spawning 2 [] t1 oneTask >>= added PastBreakdown 1 (plainTask "fix" ["t1"]))
                `shouldBe` Right []

        it "keeps the fan-out open until it settles" $
            ( unsettled
                <$> ( moved 2 t1 (Merged (Url "pr")) oneTask
                        >>= added PastBreakdown 1 (plainTask "fix" [])
                    )
            )
                `shouldBe` Right [TaskId "fix"]

        it "is refused under an id the fan-out has" $
            added PastBreakdown 1 (plainTask "t1" []) oneTask
                `shouldBe` Left (WorkRefused (ChildGraph (Exists t1)))

        it "is refused depending on a task the fan-out lacks" $
            added PastBreakdown 1 (plainTask "fix" ["t9"]) oneTask
                `shouldBe` Left (WorkRefused (ChildGraph (Unknown (TaskId "t9"))))

        it "is refused based on a task the fan-out lacks" $
            added
                PastBreakdown
                1
                (plainTask "fix" []) {Artifact.base = OnTask (TaskId "t9")}
                oneTask
                `shouldBe` Left (WorkRefused (ChildGraph (Unknown (TaskId "t9"))))

        it "joins the breakdown's seq, or with none starts one at its own" $
            map
                (fmap (fmap (.seq) . (.breakdown)) . added PastBreakdown 7 (plainTask "fix" []))
                [oneTask, Work.empty]
                `shouldBe` [Right (Just 1), Right (Just 7)]

    describe "a delivered task" $ do
        let delivered = moved 2 t1 (Delivered (Url "pr")) twoTasks
        it "is settled, so the fan-out may leave and its round end" $
            ( delivered >>= moved 3 t2 (Delivered (Url "pr2")) >>= \fan -> (unsettled fan,) <$> closed fan
            )
                `shouldBe` Right ([], ())
        it "is not merged: its dependents are not spawned" $
            map (.id) . spawnable [] <$> delivered `shouldBe` Right []
        it "awaits no merge" $
            mergesAwaited <$> delivered `shouldBe` Right []
        it "names its PR" $
            (`pullRequest` t1) <$> delivered `shouldBe` Right (Just (Url "pr"))

    describe "a task whose child ruled IMPORTANT" $ do
        let finishedAs weight =
                applied
                    [ spawned 2 [] (childFor "c1" t1)
                    , handedBack (runId "c1") (Finished (oneLine "https://pr/1") weight)
                    , moved 3 t1 (InReview (Url "https://pr/1"))
                    ]
        it "is ruled important only when its child's READY carried such a ruling" $
            map (fmap (`ruledImportant` t1) . finishedAs) [Routine, Important]
                `shouldBe` [Right False, Right True]
        it "merges like any other, and its round closes" $
            (finishedAs Important >>= moved 4 t1 (Merged (Url "https://pr/1")) >>= closed)
                `shouldBe` Right ()
        it
            "makes its run's READY important to the run above, naming the task and its PR"
            $ map
                ( fmap
                    ( \fan ->
                        (.important)
                            <$> parseHandback
                                (handback "READY done" (runId "sub") (importantLines fan) [])
                    )
                    . finishedAs
                )
                [Routine, Important]
                `shouldBe` [ Right (Right [])
                           , Right
                                ( Right
                                    ["task t1 https://pr/1: a ruling on its work is IMPORTANT: bold in its PR body"]
                                )
                           ]

    describe "a base change" $ do
        it "replaces the task's base, and only its" $
            map (.base) . listedTasks <$> rebased t2 (OnTask t1) DepsKept twoTasks
                `shouldBe` Right [OnDefault, OnTask t1]
        it "is refused on a task the breakdown lacks" $
            rebased (TaskId "t9") OnDefault DepsKept twoTasks
                `shouldBe` Left (WorkRefused (ChildGraph (Unknown (TaskId "t9"))))
        it "may name a later task of the breakdown" $
            map (.base) . listedTasks <$> rebased t1 (OnTask t2) DepsKept independent
                `shouldBe` Right [OnTask t2, OnDefault]
        it "keeps the task's dependencies when it names none" $
            map (.deps) . listedTasks <$> rebased t2 OnDefault DepsKept twoTasks
                `shouldBe` Right [[], [t1]]
        it "sets the task's dependencies, a later task among them" $
            map (.deps) . listedTasks
                <$> rebased t1 OnDefault (DepsSet (Set.fromList [t2])) independent
                `shouldBe` Right [[t2], []]
        it "drops every dependency on none, so the task is spawnable at once" $
            map (.id) . spawnable []
                <$> rebased t2 OnDefault (DepsSet Set.empty) twoTasks
                `shouldBe` Right [t1, t2]
        it "is refused naming a dependency the breakdown lacks, before any cycle" $
            rebased t1 (OnTask t1) (DepsSet (Set.fromList [TaskId "t9"])) twoTasks
                `shouldBe` Left (WorkRefused (ChildGraph (Unknown (TaskId "t9"))))
        it "is refused basing the task on itself, a cycle" $
            rebased t1 (OnTask t1) DepsKept twoTasks
                `shouldBe` Left (WorkRefused (ChildGraph (Cycle (t1 :| []))))
        it "is refused making the task depend on itself, a cycle" $
            rebased t1 OnDefault (DepsSet (Set.fromList [t1])) twoTasks
                `shouldBe` Left (WorkRefused (ChildGraph (Cycle (t1 :| []))))
        it "is refused closing a cycle through another task, naming both" $
            -- t2 depends on t1: t1 on t2's branch would build on itself.
            cycleOf (rebased t1 (OnTask t2) DepsKept twoTasks)
                `shouldBe` Just (Set.fromList [t1, t2])
        it "stores_no_cycle_whatever_base_and_dependency_edits_come" . hedgehog $ do
            fan <- forAll (fresh <$> genTasks)
            rebases <- forAll (Gen.list (Range.linear 0 8) (genRebaseIn (idsOf fan)))
            let (after, refusals) = foldl' step (fan, []) rebases
                step (now, refused) (task, base, deps) = case rebased task base deps now of
                    Right next -> (next, refused)
                    Left refusal -> (now, refusal : refused)
            cover 5 "a cycle refused" (any isCycle refusals)
            cover 5 "a task building on a later one" (anyLater (listedTasks after))
            assert (isRight (orderedBy (listedTasks after)))
        {- Differential: Data.Graph's topological order, checked by the
        breakdown's own earlier-only rule, is an oracle independent of the
        strongly connected components rebased reads. -}
        it "refuses_an_edit_as_a_cycle_exactly_when_no_order_passes_the_breakdown_check"
            . hedgehog
            $ do
                start <- forAll (fresh <$> genTasks)
                before <- forAll (Gen.list (Range.linear 0 4) (genRebaseIn (idsOf start)))
                let fan =
                        foldl'
                            (\now (task, base, deps) -> fromRight now (rebased task base deps now))
                            start
                            before
                (task, base, deps) <- forAll (genRebaseIn (idsOf fan))
                let naive =
                        [ if found.id == task
                            then found {Artifact.base = base, Artifact.deps = depsOr found.deps deps}
                            else found
                        | found <- listedTasks fan
                        ]
                    verdict = rebased task base deps fan
                cover 10 "refused as a cycle" (either isCycle (const False) verdict)
                cover 10 "taken" (isRight verdict)
                either isCycle (const False) verdict === isLeft (orderedBy naive)

    it "keeps the head a task's branch was last seen at" $
        Map.lookup t1 . (.notes.heads)
            <$> (headed t1 (Sha "a") oneTask >>= headed t1 (Sha "b"))
            `shouldBe` Right (Just (Sha "b"))

    describe "a round on a task's PR" $ do
        let finishedInReview =
                applied
                    [ spawned 2 [] (childFor "c1" t1)
                    , handedBack (runId "c1") (Finished (oneLine "PR") Routine)
                    , moved 3 t1 (InReview (Url "pr"))
                    ]
            round1 = finishedInReview >>= moved 4 t1 (Round (Url "pr"))

        it "un-settles the task in review, so it is spawned again" $ do
            ((`settled` t1) <$> round1, map (.id) . spawnable [] <$> round1)
                `shouldBe` (Right False, Right [t1])

        it "makes the task a round on that PR, so its child's READY keeps it" $ do
            fmap (.shape) . (`lookupTask` t1) <$> round1
                `shouldBe` Right (Just (RoundOn (Url "pr")))
            ( (`settled` t1)
                    <$> ( round1
                            >>= spawned 5 [] (childFor "c2" t1)
                            >>= handedBack (runId "c2") (Finished (oneLine "READY") Routine)
                            >>= moved 6 t1 (Kept (Url "pr"))
                        )
                )
                `shouldBe` Right True

        it "counts the rounds asked of each task" $
            (`rounds` t1) <$> (round1 >>= moved 5 t1 (Round (Url "pr")))
                `shouldBe` Right 2

        it "is refused while a child runs the task" $
            applied [spawned 2 [] (childFor "c1" t1), moved 3 t1 (Round (Url "pr"))]
                `shouldBe` Left (WorkRefused (StillRunning t1 (runId "c1")))

        it "is refused while an agent is at work on the task" $
            applied [spawning 2 [] t1, moved 3 t1 (Round (Url "pr"))]
                `shouldBe` Left (WorkRefused (AtWork t1))

    describe "a restart" $ do
        it "leaves no agent at work, so each running child waits on the 10x" . hedgehog $ do
            fan <- forAll genWork
            let after = restarted fan
            (Set.toList after.atWork, map (.child.run) (waiting after))
                === ([], map (.child.run) (running fan))

        it "frees a task whose spawned agent never started its child" $
            map (.id) . spawnable [] . restarted <$> spawning 2 [] t1 oneTask
                `shouldBe` Right [t1]

    it "keeps_every_merge_head_try_and_held_wake_through_any_in_place_edit"
        . hedgehog
        $ do
            fan <- forAll genWork
            edits <- forAll (Gen.list (Range.linear 0 10) genEdit)
            let after =
                    foldl'
                        (\now (n, edit) -> fromRight now (edited n edit now))
                        fan
                        (zip [afterGenWork ..] edits)
                ids = map (.id) (listedTasks fan)
                mergedOf now = Map.filterWithKey (\task _ -> merged now task) (Work.statuses now)
            cover 10 "an edit taken" (after /= fan)
            cover 10 "a merge head" (not (Map.null fan.notes.heads))
            cover 10 "a held wake" (not (null fan.notes.held))
            (mergedOf after, after.notes.heads, map (tries after) ids, after.notes.held)
                === (mergedOf fan, fan.notes.heads, map (tries fan) ids, fan.notes.held)

    describe "a new breakdown" $ do
        it "starts a fresh fan-out, the old breakdown kept as it ended" $ do
            let old =
                    spawned 2 [] (childFor "c1" t1) independent
                        >>= handedBack (runId "c1") (Finished (oneLine "PR") Routine)
                        >>= moved 3 t1 (Merged (Url "pr"))
                        >>= held t2 (Url "pull/2")
                        >>= headed t1 (Sha "a")
                next = old >>= broken 2 (tasksOf (plainTask "t1" [] :| []))
            ( map (.id) . spawnable [] <$> next
                , map asWork . (.replaced) <$> next
                )
                `shouldBe` (Right [t1], (\ended -> [ended {atWork = Set.empty}]) <$> old)

        it "keeps_each_replaced_breakdown_as_it_ended_oldest_first" . hedgehog $ do
            old <- forAll genWork
            tasks <- forAll genTasks
            let twice = broken 100 tasks old >>= \mid -> (mid,) <$> broken 101 tasks mid
            cover 10 "replaced twice" (isRight twice)
            for_ twice $ \(mid, after) ->
                map asWork after.replaced === [old, mid {replaced = []}]

        it "is refused while an agent is at work" $
            ( spawning 2 [] t1 independent
                >>= spawned 3 [] (childFor "c2" t2)
                >>= broken 1 (tasksOf (plainTask "t3" [] :| []))
            )
                `shouldBe` Left (WorkRefused (Busy (t1 :| [t2])))

    describe "breakdown" $ do
        it "refuses a task named twice" $
            breakdown (plainTask "t1" [] :| [plainTask "t1" []])
                `shouldBe` Left (TaskTwice t1)

        it "refuses a dependency on a later task, so dependencies never cycle" $
            breakdown (plainTask "t1" ["t2"] :| [plainTask "t2" []])
                `shouldBe` Left (DependsLater t1 t2)

        it
            "accepts_a_breakdown_only_if_no_dependency_or_base_names_a_task_not_before_it"
            . hedgehog
            $ do
                tasks <- forAll genLoose
                let ids = map (.id) (toList tasks)
                    placed = zip (inits ids) (toList tasks)
                    earlierOnly =
                        and
                            [ task.id `notElem` before
                                && all (`elem` before) (task.deps <> toList (builtOn task.base))
                            | (before, task) <- placed
                            ]
                    baseLater =
                        or
                            [ any (`notElem` before) (builtOn task.base)
                            | (before, task) <- placed
                            ]
                cover 10 "accepted" earlierOnly
                cover 10 "refused" (not earlierOnly)
                cover 5 "a base on a task not before it" baseLater
                isRight (breakdown tasks) === earlierOnly
  where
    settledAfter changes = (`settled` t1) <$> applied changes
    applied = foldl' (>>=) (Right oneTask)
    oneTask = fresh (tasksOf (plainTask "t1" [] :| []))
    -- @t2@ depends on @t1@.
    twoTasks = fresh (tasksOf (plainTask "t1" [] :| [plainTask "t2" ["t1"]]))
    independent = fresh (tasksOf (plainTask "t1" [] :| [plainTask "t2" []]))

t1, t2 :: TaskId
t1 = TaskId "t1"
t2 = TaskId "t2"

childFor :: Text.Text -> TaskId -> Child
childFor child taskId = Child (runId child) (Tasked (TaskRef taskId 1)) "worktree"

-- | A breakdown's fan-out, logged at seq 1: a first breakdown has no agent at work to refuse it.
fresh :: Tasks -> TaskWork
fresh tasks = either (error . show) id (broken 1 tasks Work.empty)

-- | The task's PR merged.
merged :: TaskWork -> TaskId -> Bool
merged fan task = case Work.statusOf fan task of
    Just (Merged _) -> True
    Just (Parked _ _) -> False
    Just (InReview _) -> False
    Just (InCi _) -> False
    Just (Kept _) -> False
    Just (Round _) -> False
    Just (Delivered _) -> False
    Nothing -> False

-- | The task's PR is in CI after its latest child finished: CI is awaited, nothing built again.
awaitsCi :: TaskWork -> TaskId -> Bool
awaitsCi fan task = case ( Work.statusOf fan task
                         , latest =<< latestChildOf fan task
                         ) of
    (Just (InCi _), Just (Finished _ _)) -> True
    _ -> False

tshow :: Natural -> Text.Text
tshow = Text.pack . show

{- | A breakdown's tasks as 'genTasks' makes them, or up to four tasks of
ids @t1@ to @t5@ in any order, each depending on and based on any of them:
the breakdown decides which may stand.
-}
genLoose :: Gen (NonEmpty Task)
genLoose =
    Gen.choice [tasksInOrder <$> genTasks, Gen.nonEmpty (Range.linear 1 4) genAny]
  where
    genAny = do
        task <- Gen.int (Range.linear 1 5) >>= genTaskAt
        deps <- Gen.choice [pure [], Gen.subsequence ids]
        base <- Gen.choice [pure OnDefault, OnTask <$> Gen.element ids, pure task.base]
        name <- Gen.element ids
        pure task {Artifact.id = name, Artifact.deps = deps, Artifact.base = base}
    ids = map (TaskId . ("t" <>) . Text.pack . show) [1 :: Int .. 5]

{- | An edit of the breakdown in place: a task added, a base changed, a
task parked to drop it.
-}
data Edit = Add Task | Rebase TaskId Base DepsEdit | Drop TaskId
    deriving stock (Show)

genEdit :: Gen Edit
genEdit =
    Gen.choice
        [ Add <$> (Gen.int (Range.linear 1 7) >>= genTaskAt)
        , genRebase
        , Drop <$> genTaskId
        ]

-- | A base change of any task of ids t1 to t5, onto any of them, its dependencies kept or set.
genRebase :: Gen Edit
genRebase =
    Rebase
        <$> genTaskId
        <*> Gen.choice [pure OnDefault, OnTask <$> genTaskId]
        <*> genDepsEdit

-- | A base change naming only these tasks, so none is refused as unknown.
genRebaseIn :: [TaskId] -> Gen (TaskId, Base, DepsEdit)
genRebaseIn ids =
    (,,)
        <$> Gen.element ids
        <*> Gen.choice [pure OnDefault, OnTask <$> Gen.element ids]
        <*> Gen.choice [pure DepsKept, DepsSet . Set.fromList <$> Gen.subsequence ids]

idsOf :: TaskWork -> [TaskId]
idsOf = map (.id) . listedTasks

-- | The edit, logged at this seq.
edited :: Natural -> Edit -> TaskWork -> Either Task.Refusal TaskWork
edited n = \case
    Add task -> added PastBreakdown 1 task
    Rebase task base deps -> rebased task base deps
    Drop task -> moved n task (Parked "dropped" Nothing)

-- | The tasks of the cycle a base change was refused for, in any order.
cycleOf :: Either Task.Refusal TaskWork -> Maybe (Set.Set TaskId)
cycleOf = \case
    Left (WorkRefused (ChildGraph (Cycle ring))) -> Just (Set.fromList (toList ring))
    _ -> Nothing

isCycle :: Task.Refusal -> Bool
isCycle = isJust . cycleOf . Left

{- | The tasks in 'topSort''s order, each after what it builds on, as the
breakdown's own check takes them: refused when no order can pass it.
-}
orderedBy :: [Task] -> Either BreakdownError Tasks
orderedBy tasks = case NonEmpty.nonEmpty (reverse (map taskAt (topSort graph))) of
    Just order -> breakdown order
    Nothing -> error "a fan-out's breakdown has a task"
  where
    (graph, vertex, _) =
        graphFromEdges
            [(task, task.id, task.deps <> toList (builtOn task.base)) | task <- tasks]
    taskAt v = let (task, _, _) = vertex v in task

-- | Some task builds on one listed after it, by its base or a dependency.
anyLater :: [Task] -> Bool
anyLater tasks =
    or
        [ any (`notElem` before) (task.deps <> toList (builtOn task.base))
        | (before, task) <- zip (inits (map (.id) tasks)) tasks
        ]

depsOr :: [TaskId] -> DepsEdit -> [TaskId]
depsOr kept = \case
    DepsKept -> kept
    DepsSet deps -> Set.toList deps

{- | A breakdown, then spawns, hand-backs, moves, merge heads and held wakes,
each kept only where the fan accepts it. Each change is logged at its own
seq, after the breakdown's 1 and before 'afterGenWork'.
-}
genWork :: Gen TaskWork
genWork = do
    tasks <- genTasks
    changes <- Gen.list (Range.linear 0 (fromIntegral (afterGenWork - 2))) genChange
    pure
        ( foldl'
            (\fan (n, change) -> fromRight fan (change n fan))
            (fresh tasks)
            (zip [2 ..] changes)
        )
  where
    genChange =
        Gen.choice
            [ (\taskId n -> spawned n [] (childFor ("c" <> tshow n) taskId)) <$> genTaskId
            , ( \i said _ fan -> case fan.children of
                    [] -> Right fan
                    children -> handedBack (children !! (i `mod` length children)).child.run said fan
              )
                <$> Gen.int (Range.linear 0 10)
                <*> genSaid
            , (\taskId state n -> moved n taskId state) <$> genTaskId <*> genTaskState
            , (\taskId n -> spawning n [] taskId) <$> genTaskId
            , (\i _ fan -> Right (triaged (pickChild i fan) fan))
                <$> Gen.int (Range.linear 0 10)
            , (\i n fan -> resumed n (pickChild i fan) fan) <$> Gen.int (Range.linear 0 10)
            , (\task _ -> added PastBreakdown 1 task)
                <$> (Gen.int (Range.linear 1 7) >>= genTaskAt)
            , pure (\_ fan -> Right (restarted fan))
            , (\taskId sha _ -> headed taskId sha) <$> genTaskId <*> genSha
            , (\taskId url _ -> held taskId (Url url)) <$> genTaskId <*> genText
            ]
    pickChild i fan = case fan.children of
        [] -> runId "none"
        children -> (children !! (i `mod` length children)).child.run

-- | A step that writes both a lead's log and its child's, by the child's index among the lead's.
data Paired = LeadSpawns | ChildStops Int | LeadTriages Int | LeadReopens Int
    deriving stock (Show)

genPaired :: Gen Paired
genPaired =
    Gen.frequency
        [ (1, pure LeadSpawns)
        , (3, ChildStops <$> child)
        , (2, LeadTriages <$> child)
        , (3, LeadReopens <$> child)
        ]
  where
    child = Gen.int (Range.linear 0 3)

-- | The lead's fan-out of one task, and each child's standing in its own log.
type Pair = (TaskWork, [(RunId, Standing)])

pairedStart :: Pair
pairedStart = (fresh (tasksOf (plainTask "t1" [] :| [])), [])

{- | The step's verdicts, the lead's then the child's, and the pair after it:
a step either side refuses is taken by neither, as a command folds both
before it writes either.
-}
paired ::
    Natural ->
    Pair ->
    Paired ->
    (Paired, Either Task.Refusal TaskWork, Either Barred Pair)
paired n (fan, kids) step = case step of
    LeadSpawns ->
        let run = runId ("c" <> tshow n)
         in ( step
            , spawned n [] (childFor ("c" <> tshow n) t1) fan
            , Right (fan, kids <> [(run, RunActive)])
            )
    ChildStops i -> on i (\run -> handedBack run (Ended stop) fan) (transition (Stops stop))
    LeadTriages i -> on i (\run -> Right (triaged run fan)) Right
    LeadReopens i -> on i (\run -> resumed n run fan) (transition Reopens)
  where
    stop = Stop Replan "the lead died"
    on i lead child = case drop (i `mod` max 1 (length kids)) kids of
        (run, standing) : _ ->
            ( step
            , lead run
            , (\after -> (fan, [(r, if r == run then after else s) | (r, s) <- kids]))
                <$> child standing
            )
        [] ->
            (step, Left (WorkRefused (UnknownChild (runId "none") [])), Right (fan, kids))

-- | The pair after a step both sides take, and whether each took it.
taken ::
    Pair ->
    (Paired, Either Task.Refusal TaskWork, Either Barred Pair) ->
    (Pair, Maybe (Paired, Bool, Bool))
taken now (step, lead, child) = case (lead, child) of
    (Right fan, Right (_, kids)) -> ((fan, kids), Just (step, True, True))
    _ -> (now, Just (step, isRight lead, isRight child))

-- | Each child the lead sees live while its log stands stopped, or the other way.
disagreeing :: Pair -> [RunId]
disagreeing (fan, kids) =
    [ run
    | (run, standing) <- kids
    , (run `elem` map (.child.run) (running fan)) /= (standing == RunActive)
    ]

-- | A seq later than every one 'genWork' logs, for the events a test adds after it.
afterGenWork :: Natural
afterGenWork = 27

{- | The 10x's moves and spawns at the seq of the event that logs them, as
'added' and 'broken' take theirs. A test numbers its events in order: a
later write wins only with a later seq.
-}
moved ::
    Natural -> TaskId -> TaskState -> TaskWork -> Either Task.Refusal TaskWork
moved = Task.moved . Stamp

spawning ::
    Natural -> [RunId] -> TaskId -> TaskWork -> Either Task.Refusal TaskWork
spawning = Task.spawning . Stamp

spawned ::
    Natural -> [RunId] -> Child -> TaskWork -> Either Task.Refusal TaskWork
spawned = Task.spawned . Stamp

resumed :: Natural -> RunId -> TaskWork -> Either Task.Refusal TaskWork
resumed = Task.resumed Max . Stamp

-- | The graph's views, of the 10x's kind.
spawnable :: [RunId] -> TaskWork -> [Task]
spawnable = Work.ready kind

settled :: TaskWork -> TaskId -> Bool
settled = Work.settledAt kind

-- | The tasks the fan-out's await still waits on.
unsettled :: TaskWork -> [TaskId]
unsettled = Work.unsettled kind

listedTasks :: TaskWork -> [Task]
listedTasks = Work.nodesOf kind

tries :: TaskWork -> TaskId -> Int
tries = Work.tries kind

untriaged :: TaskWork -> [(Child, Stop)]
untriaged = Work.untriaged kind

waiting :: TaskWork -> [ChildRun]
waiting = Work.waiting kind

latestChildOf :: TaskWork -> TaskId -> Maybe ChildRun
latestChildOf = Work.latestChildOf kind
