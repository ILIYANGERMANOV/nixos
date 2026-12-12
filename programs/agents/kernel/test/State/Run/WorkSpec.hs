module State.Run.WorkSpec (spec) where

import Control.Monad (foldM)
import Data.Bifunctor (first)
import Data.Char (isAlphaNum, isSpace)
import Data.Either (fromRight, isLeft)
import Data.Foldable (toList)
import Data.Function ((&))
import Data.List (sort)
import Data.List.NonEmpty (NonEmpty (..))
import Data.Map.Strict qualified as Map
import Data.Set qualified as Set
import Data.Text qualified as Text
import Hedgehog (Gen, cover, evalEither, forAll, (===))
import Hedgehog.Gen qualified as Gen
import Hedgehog.Range qualified as Range
import Numeric.Natural (Natural)
import State.Artifact (absPath, absPathText)
import State.Category.Effect (Waiting (..))
import State.Category.Flow (AgentRole (..))
import State.Category.Fuel (Fuel (..), PerFuel (..), always, atFuel)
import State.Run.Ask (QId (..), Weight (..))
import State.Run.Event (
    Child (..),
    ChildTask (..),
    RunId,
    Said (..),
    Stop (..),
    StopReason (Blocked),
 )
import State.Run.EventGen (genAbsPath, oneLine, runId)
import State.Run.Id (TaskId (..), TaskRef (..))
import State.Run.Work hiding (Standing (..))
import Test.Hspec (Spec, describe, it, shouldBe)
import Test.Hspec.Hedgehog (hedgehog)

spec :: Spec
spec = describe "State.Run.Work" $ do
    it
        "replay: edits fold to the nodes and refusals a model of nodes, edges and tombstones gives"
        . hedgehog
        $ do
            edits <- forAll genEdits
            let folded =
                    map
                        (first (first refused))
                        (trail (flip operated) (nodesOf items) planned edits)
            cover 10 "an edit refused" (any (isLeft . fst) folded)
            cover
                5
                "a node dropped"
                (or [True | (Drop _, (Right (), _)) <- zip edits folded])
            folded === trail modelEdit (.live) (Model [] []) edits

    it "replay: records joined in any order give one status" . hedgehog $ do
        records <- forAll genRecords
        shuffled <- forAll (Gen.shuffle records)
        cover 10 "two records of one node and revision" (sharesKey records)
        statuses (recorded planned records) === statuses (recorded planned shuffled)

    it "idempotent: a record joined twice equals it joined once" . hedgehog $ do
        records <- forAll (Gen.filter (not . null) genRecords)
        again <- forAll (Gen.element records)
        let once = recorded planned records
        cover 10 "some record overwritten" (sharesKey records)
        recorded once [again] === once

    it
        "ready: a live node is ready exactly when it may start and each node it waits on enables"
        . hedgehog
        $ do
            (graph, scenes) <- forAll (genScenes =<< genEdits)
            staged <- evalEither (stage scenes graph)
            let sceneOf = (Map.fromList scenes Map.!)
                expected =
                    [ node.id
                    | node <- nodesOf items graph
                    , startable (sceneOf node.id)
                    , all (\other -> (sceneOf other).status == Just Merged) node.deps
                    ]
            cover
                5
                "a node waits"
                ( any
                    (\node -> startable (sceneOf node.id) && node.id `notElem` expected)
                    (nodesOf items graph)
                )
            cover 10 "a node is ready" (not (null expected))
            map (.id) (ready items [] staged) === expected

    it "join: the await ends exactly when every live node is settled" . hedgehog $ do
        (graph, scenes) <- forAll (genScenes =<< genEdits)
        staged <- evalEither (stage scenes graph)
        let everySettled = all (settledIn . snd) scenes
        cover 10 "settled" everySettled
        cover 10 "open" (not everySettled)
        cover 5 "a node done while its worker runs" (any (doneRunning . snd) scenes)
        (settled items staged, isLeft (leave items staged))
            === (everySettled, not everySettled)

    it "acyclic: no edit sequence stores a cycle" . hedgehog $ do
        graph <- built <$> forAll genEdits
        acyclic (nodesOf items graph) === True

    it "acyclic: an edit is refused as a cycle exactly when it would close one"
        . hedgehog
        $ do
            graph <-
                forAll (Gen.filter (not . null . nodesOf items) (built <$> genEdits))
            let live = nodesOf items graph
            (node, deps) <-
                forAll
                    ((,) <$> Gen.element (map (.id) live) <*> Gen.subsequence (map (.id) live))
            let naive = [if other.id == node then other {deps} else other | other <- live]
                verdict = first ChildGraph (edit items (Depend node deps) graph)
            cover 10 "refused as a cycle" (isCycle verdict)
            cover 10 "taken" (either (const False) (const True) verdict)
            isCycle verdict === not (acyclic naive)

    it
        "bounded: a version's span workers never pass 1 + its retries + its successors, nor live nodes the plan's cap"
        . hedgehog
        $ do
            fuel <- forAll Gen.enumBounded
            steps <-
                forAll ((map Grow spanIds <>) <$> Gen.list (Range.linear 10 80) genSpanStep)
            let graph = foldl (\now step -> fromRight now (stepped fuel step now)) planned steps
                perVersion =
                    Map.fromListWith
                        (+)
                        [ ((node, attempt.briefed), 1 :: Natural)
                        | node <- ids
                        , attempt <- attemptsOf graph node
                        ]
                workers = 1 + atFuel fuel spanRetries + atFuel fuel spanSuccessors
                planCap = atFuel fuel spanItems.runsAs.perPlan
                live = fromIntegral (length (nodesOf spanItems graph))
            cover 5 "a version sent its cap of workers" (workers `elem` perVersion)
            cover
                5
                "a node past its first version"
                (any ((> Revision 1) . snd) (Map.keys perVersion))
            cover 10 "the plan at its cap" (live == planCap)
            (filter (> workers) (Map.elems perVersion), live <= planCap) === ([], True)

    it "antichain: with no edges, every live node that may start is ready at once"
        . hedgehog
        $ do
            (graph, scenes) <- forAll (genScenes . map edgeless =<< genEdits)
            staged <- evalEither (stage scenes graph)
            let expected = [node | (node, scene) <- scenes, startable scene]
            cover 10 "some node may start" (not (null expected))
            map (.id) (ready items [] staged) === expected

    describe "a dropped node" $ do
        let dropped1 = applied [added 1 [], added 2 [], Drop 1]
        it "leaves the plan, its id a tombstone" $
            map (.id) . nodesOf items <$> dropped1 `shouldBe` Right [2]
        it "is never added again under its id" $
            (dropped1 >>= operated (Edit (Add 3 (Item 1 []))))
                `shouldBe` Left (ChildGraph (Dropped 1))
        it "is changed no more" $
            (dropped1 >>= operated (Edit (Change (Item 1 [2]))))
                `shouldBe` Left (ChildGraph (Dropped 1))
        it "holds a second drop already" $
            (dropped1 >>= dropChild items 1) `shouldBe` dropped1
        it "is refused while a live node builds on it" $
            applied [added 1 [], added 2 [1], Drop 1]
                `shouldBe` Left (ChildGraph (Needed 1 (2 :| [])))
        it "is refused while a worker is at work on it" $
            ( applied [added 1 []]
                >>= spawning items (Stamp 1) [] 1
                >>= dropChild items 1
            )
                `shouldBe` Left (AtWork 1)
        it "is refused when the plan never had it" $
            applied [added 1 [], Drop 9] `shouldBe` Left (ChildGraph (Unknown 9))

    describe "a changed node" $ do
        it "takes the node's new value in its place" $
            map (\node -> (node.id, node.deps)) . nodesOf items
                <$> applied [added 1 [], added 2 [], Edit (Change (Item 1 [2]))]
                `shouldBe` Right [(1, [2]), (2, [])]
        it "is refused naming a node the plan lacks" $
            applied [added 1 [], Edit (Change (Item 1 [9]))]
                `shouldBe` Left (ChildGraph (Unknown 9))
        it "is refused on a node the plan never had" $
            applied [Edit (Change (Item 9 []))] `shouldBe` Left (ChildGraph (Unknown 9))
        it "is refused closing a cycle" $
            either
                ringOf
                (const [])
                (applied [added 1 [], added 2 [1], Edit (Depend 1 [2])])
                `shouldBe` [1, 2]

    describe "a stopped child" $ do
        -- Two tries for the item, so only which child it is refuses a reopen.
        let twice = items {runsAs = AsChildRun {retries = always 2}}
            second = (childOf 1) {run = runId "c1b"}
            stops run now = triaged run <$> handedBack twice run (Ended (Stop Blocked "no access")) now
            both =
                applied [added 1 []]
                    >>= spawned twice (Stamp 2) [] (childOf 1)
                    >>= stops (runOf 1)
                    >>= spawned twice (Stamp 3) [] second
                    >>= stops second.run
            reopen run = map (.child.run) . running <$> (both >>= resumed twice Low (Stamp 4) run)
        it "is reopened only as its item's latest child" $
            map reopen [runOf 1, second.run]
                `shouldBe` [Left (ChildOver (runOf 1)), Right [second.run]]

    describe "a span worker" $ do
        it "is one attempt however often its spawn is recorded" $
            (`attemptsOf` 1) <$> spanned [grown 1, send 1 1, send 1 1]
                `shouldBe` Right [Attempt (Revision 1) Runs]
        it "is refused for a version the node does not have" $
            spanned [grown 1, send 1 2] `shouldBe` Left (NotLive 1 (Revision 2))
        it "is refused for a version done" $
            spanned [grown 1, send 1 1, back 1 1 Completed, send 1 1]
                `shouldBe` Left (VersionDone 1 (Revision 1))
        it "is refused past the Fuel's retries, a stop counting as one" $
            map
                (\ending -> spanned [grown 1, send 1 1, back 1 1 ending, send 1 1])
                [Failed, Halted]
                `shouldBe` replicate 2 (Left (OutOfRetries 1 (Revision 1)))
        it "is refused past the Fuel's successors" $
            spanned
                [ grown 1
                , send 1 1
                , back 1 1 HandedOver
                , send 1 1
                , back 1 1 HandedOver
                , send 1 1
                ]
                `shouldBe` Left (OutOfSuccessors 1 (Revision 1))
        it "takes a version's next worker after a stop or a hand-over, within the caps" $
            (`attemptsOf` 1)
                <$> spanned [grown 1, send 1 1, back 1 1 HandedOver, send 1 1]
                `shouldBe` Right
                    [Attempt (Revision 1) (Over (Revision 1) HandedOver), Attempt (Revision 1) Runs]
        it "counts an older version's endings toward neither cap" $
            (`attemptsOf` 1)
                <$> spanned
                    [ grown 1
                    , grown 2
                    , send 1 1
                    , back 1 1 Failed
                    , rebrief 1 [2]
                    , send 1 2
                    ]
                `shouldBe` Right
                    [Attempt (Revision 1) (Over (Revision 1) Failed), Attempt (Revision 2) Runs]
        it "holds its hand-back recorded twice" $
            spanned [grown 1, send 1 1, back 1 1 Completed, back 1 1 Completed]
                `shouldBe` spanned [grown 1, send 1 1, back 1 1 Completed]
        it "is refused a hand-back when none was sent" $
            spanned [grown 1, back 1 1 Completed] `shouldBe` Left (NeverSent 1 (Revision 1))
        it "ends a hand-back for the newer brief it was steered to" $
            (\graph -> (attemptsOf graph 1, settledAt spanItems graph 1))
                <$> spanned [grown 1, grown 2, send 1 1, rebrief 1 [2], back 1 2 Completed]
                `shouldBe` Right ([Attempt (Revision 1) (Over (Revision 2) Completed)], True)
        it "keeps the plan's cap of live nodes at the run's Fuel" $
            spanned [grown 1, grown 2, grown 3] `shouldBe` Left (Full 2)

    describe "a span node's brief" $ do
        it "is at version 1 until a change once a worker was sent" $
            map
                (fmap (`versionOf` 1) . spanned)
                [ [grown 1, grown 2, rebrief 1 [2]]
                , [grown 1, grown 2, send 1 1, rebrief 1 [2]]
                , [grown 1, send 1 1, rebrief 1 []]
                ]
                `shouldBe` [Right (Revision 1), Right (Revision 2), Right (Revision 1)]
        it "drops the older version's status from its node" $
            (`statusOf` 1)
                <$> spanned
                    [ grown 1
                    , grown 2
                    , send 1 1
                    , Right . record (Stamp 1) 1 (Revision 1) Done
                    , rebrief 1 [2]
                    ]
                `shouldBe` Right Nothing
        it "makes the live version ready once an older version's worker hands back" $
            ( \steps ->
                map (.id) . ready spanItems []
                    <$> spanned ([grown 1, after 2 [1], send 2 1, rebrief 2 []] <> steps)
            )
                <$> [[], [back 2 1 Completed]]
                `shouldBe` [Right [1], Right [1, 2]]
        it "is not dropped while its worker runs, until its stop is recorded" $
            map
                ( \steps -> map (.id) . nodesOf spanItems <$> spanned ([grown 1, send 1 1] <> steps)
                )
                [ [dropSpan spanItems 1]
                , [first SpanGraph . halt spanItems 1, dropSpan spanItems 1]
                ]
                `shouldBe` [Left (Unstopped 1), Right []]

    describe "a worker's directory" $ do
        let sliceTree = absPath "/work/p3-slice"
            -- The paths 'worktreeLine' round-trips: one word, not ending in punctuation.
            roundTrips p = not (any isSpace p) && all isAlphaNum (take 1 (reverse p))
        it "is its slice's worktree over the one its prompt names, else the run's" $
            [ workDir sliceTree "Worktree: /work/p3-prompt" "/run"
            , workDir Nothing "Worktree: /work/p3-prompt" "/run"
            , workDir Nothing "Build the parser." "/run"
            ]
                `shouldBe` ["/work/p3-slice", "/work/p3-prompt", "/run"]
        it
            "reads a prompt's worktree at a line start or inline, its quotes and punctuation dropped"
            $ map
                (fmap absPathText . briefWorktree)
                [ "Slice: s1\nWorktree: /work/a\nBranch: b"
                , "Fuel: Max. Worktree: `/work/b`, use it."
                , "Worktree: /work/c. Then Worktree: /work/d"
                ]
                `shouldBe` map Just ["/work/a", "/work/b", "/work/c"]
        it
            "reads back the worktree its line names, alone or among a brief's lines, for a path with no space and no trailing punctuation"
            . hedgehog
            $ do
                path <- forAll (Gen.filter (roundTrips . absPathText) genAbsPath)
                -- Prose lines: no colon, so none names a worktree.
                let prose =
                        Gen.list
                            (Range.linear 0 3)
                            (Gen.text (Range.linear 0 30) (Gen.frequency [(5, Gen.alphaNum), (1, pure ' ')]))
                above <- forAll prose
                below <- forAll prose
                briefWorktree (worktreeLine path) === Just path
                briefWorktree (Text.unlines (above <> [worktreeLine path] <> below))
                    === Just path
        it "reads no worktree from a prompt naming none or a relative one" $
            map briefWorktree ["Build it.", "Worktree: work/a", "Worktree:"]
                `shouldBe` [Nothing, Nothing, Nothing]

    describe "a kind released on done or drop" $ do
        let freed = spanItems {releases = OnDoneOrDrop}
            readyIn kind steps = map (.id) . ready kind [] <$> foldM (&) planned steps
            onOne kind = [grow kind Low 1 (Item 1 []), grow kind Low 1 (Item 2 [1])]
        it "takes a drop of a node another waits on, and frees it" $
            map
                (\kind -> readyIn kind (onOne kind <> [dropSpan kind 1]))
                [spanItems, freed]
                `shouldBe` [Left (SpanGraph (Needed 1 (2 :| []))), Right [2]]
        it "frees a node waiting on one whose worker completed, with no status recorded" $
            map
                ( \kind ->
                    readyIn
                        kind
                        ( onOne kind
                            <> [sent kind Low 1 (Revision 1), ended kind 1 (Revision 1) Completed]
                        )
                )
                [spanItems, freed]
                `shouldBe` [Right [], Right [2]]
        it "keeps a node waiting on one whose worker failed" $
            readyIn
                freed
                ( onOne freed
                    <> [sent freed Low 1 (Revision 1), ended freed 1 (Revision 1) Failed]
                )
                `shouldBe` Right [1]
  where
    applied = foldl (\graph change -> graph >>= operated change) (Right planned)
    added node deps = Edit (Add 1 (Item node deps))
    spanned = foldM (&) planned
    grown node = after node []
    send node version = sent spanItems Low node (Revision version)
    back node version = ended spanItems node (Revision version)
    after node deps = grow spanItems Low 1 (Item node deps)
    rebrief node deps = first SpanGraph . edit spanItems (Change (Item node deps))
    isCycle = either (not . null . ringOf) (const False)
    ringOf = \case
        ChildGraph (Cycle ring) -> sort (toList ring)
        _ -> []

-- | A node of a test kind: an id and the nodes it waits on.
data Item = Item {id :: Int, deps :: [Int]}
    deriving stock (Eq, Show)

-- | A status of each 'Settling' case; only Merged enables, as a slice's merge does.
data Status = Done | Merged | Shelved | Reworking | Pending
    deriving stock (Eq, Show, Enum, Bounded)

type Items = Work Int Item Status ()

-- | The test kind, its workers child runs.
items :: Kind AsChildRun Int Item Status
items = itemsAs AsChildRun {retries = always 1}

{- | The test kind, its workers spans: caps that differ by Fuel, small so a
short run of spawns spends them.
-}
spanItems :: Kind AsSpan Int Item Status
spanItems =
    itemsAs
        AsSpan
            { respawns = PerVersion {retries = spanRetries, successors = spanSuccessors}
            , perPlan = PerFuel 2 3 4
            , inFlight = Unbounded
            }

spanRetries :: PerFuel Natural
spanRetries = PerFuel 0 1 2

spanSuccessors :: PerFuel Natural
spanSuccessors = PerFuel 1 2 3

itemsAs :: w -> Kind w Int Item Status
itemsAs runsAs =
    Kind
        { noun = "item"
        , workers = Set.singleton (AgentRole "implementer")
        , runsAs
        , key = (.id)
        , after = (.deps)
        , buildsOn = const []
        , withAfter = \deps item -> item {deps}
        , childNode = fmap (\ref -> itemOf ref.task) . (.task)
        , settles = \case
            Done -> OnceIdle
            Merged -> OnceIdle
            Shelved -> Aside
            Reworking -> Open
            Pending -> Awaited
        , finishedAs = OnceIdle
        , enables = \case
            Done -> False
            Merged -> True
            Shelved -> False
            Reworking -> False
            Pending -> False
        , releases = OnDone
        , seed = []
        }

-- | The child run sent to the item: its task names the item by its id.
childOf :: Int -> Child
childOf node =
    Child
        { run = runOf node
        , task = Tasked (TaskRef (TaskId (Text.pack (show node))) 1)
        , worktree = "w"
        }

runOf :: Int -> RunId
runOf node = runId ("c" <> Text.pack (show node))

itemOf :: TaskId -> Int
itemOf (TaskId raw) = read (Text.unpack raw)

ids :: [Int]
ids = [1 .. 6]

genId :: Gen Int
genId = Gen.element ids

planned :: Items
planned = empty

{- | A plan of some of the ids, each waiting on earlier ones, then any edits:
some taken, some refused.
-}
genEdits :: Gen [Op]
genEdits = do
    plan <-
        Gen.subsequence ids
            >>= traverse
                (\node -> Edit . Add 1 . Item node <$> Gen.subsequence (filter (< node) ids))
    more <-
        Gen.list
            (Range.linear 0 8)
            ( Gen.frequency
                [ (2, Edit . Add 1 <$> (Item <$> genId <*> Gen.subsequence ids))
                , (2, Edit . Change <$> (Item <$> genId <*> Gen.subsequence ids))
                , (2, Drop <$> genId)
                , (2, Edit <$> (Depend <$> genId <*> Gen.subsequence ids))
                ]
            )
    pure (plan <> more)

-- | An edit of the plan, or a drop of a node: the drop is the runner's.
data Op = Edit (Edit Int Item) | Drop Int
    deriving stock (Eq, Show)

-- | The op on the child-run kind's plan.
operated :: Op -> Items -> Either (ChildRefusal Int) Items
operated = \case
    Edit change -> first ChildGraph . edit items change
    Drop node -> dropChild items node

-- | The graph the edits make: a refused one changes nothing.
built :: [Op] -> Items
built =
    foldl
        (\graph change -> fromRight graph (operated change graph))
        planned

{- | Each edit's verdict and the live nodes after it, the edits folded by
this step from this start.
-}
trail ::
    (s -> Op -> Either e s) ->
    (s -> [Item]) ->
    s ->
    [Op] ->
    [(Either e (), [Item])]
trail step view = go
  where
    go _ [] = []
    go now (change : rest) = case step now change of
        Right next -> (Right (), view next) : go next rest
        Left refusal -> (Left refusal, view now) : go now rest

-- | A refusal as the model can tell it: a cycle's ring is Tarjan's pick, so only that it is one.
data Refused = Refused (ChildRefusal Int) | Cyclic
    deriving stock (Eq, Show)

refused :: ChildRefusal Int -> Refused
refused = \case
    ChildGraph (Cycle _) -> Cyclic
    other -> Refused other

-- | The plan as plain lists, apart from 'Work': its live nodes in order and its tombstones.
data Model = Model {live :: [Item], tombs :: [Int]}

{- | The edit's rules on the model, with no worker ever at work: a node is
added under a fresh id after the nodes it names, changed only while live and
into no cycle, and dropped once no live node names it.
-}
modelEdit :: Model -> Op -> Either Refused Model
modelEdit model = \case
    Edit (Add _ item)
        | item.id `elem` liveIds -> Left (graph (Exists item.id))
        | item.id `elem` model.tombs -> Left (graph (Dropped item.id))
        | otherwise -> model {live = model.live <> [item]} <$ named item.deps
    Edit (Change item) -> changed item
    Edit (Depend node deps) -> changed (Item node deps)
    Drop node
        | node `elem` model.tombs -> Right model
        | node `notElem` liveIds -> Left (graph (Unknown node))
        | otherwise -> case [other.id | other <- model.live, node `elem` other.deps] of
            needing : more -> Left (graph (Needed node (needing :| more)))
            [] ->
                Right
                    Model
                        { live = filter ((/= node) . (.id)) model.live
                        , tombs = node : model.tombs
                        }
  where
    graph = Refused . ChildGraph
    liveIds = map (.id) model.live
    named deps = case filter (`notElem` liveIds) deps of
        unknown : _ -> Left (graph (Unknown unknown))
        [] -> Right ()
    changed item
        | item.id `elem` model.tombs = Left (graph (Dropped item.id))
        | item.id `notElem` liveIds = Left (graph (Unknown item.id))
        | otherwise = do
            named item.deps
            let next = [if other.id == item.id then item else other | other <- model.live]
            case acyclic next of
                True -> Right model {live = next}
                False -> Left Cyclic

-- | Records of any node and revision, each stamped by a distinct seq, as each event is.
genRecords :: Gen [(Int, (Int, Revision, Status))]
genRecords =
    zip [1 ..]
        <$> Gen.list
            (Range.linear 0 6)
            ( (,,)
                <$> genId
                <*> (Revision <$> Gen.integral (Range.linear 0 2))
                <*> Gen.enumBounded
            )

recorded :: Items -> [(Int, (Int, Revision, Status))] -> Items
recorded =
    foldl
        ( \now (n, (node, revision, status)) ->
            record (Stamp (fromIntegral n)) node revision status now
        )

sharesKey :: [(Int, (Int, Revision, Status))] -> Bool
sharesKey records =
    any
        (> 1)
        ( Map.fromListWith
            (+)
            [((node, revision), 1 :: Int) | (_, (node, revision, _)) <- records]
        )

-- | What one live node went through: at most one worker, then a status or none.
data Scene = Scene {worker :: Worker, status :: Maybe Status}
    deriving stock (Eq, Show)

-- | The node's one worker: never sent, sent and silent, or handed back.
data Worker = Unsent | Running | Back Said
    deriving stock (Eq, Show)

-- | The graph the edits make, and a scene for each of its live nodes.
genScenes :: [Op] -> Gen (Items, [(Int, Scene)])
genScenes edits =
    (graph,) <$> traverse (\node -> (node.id,) <$> genScene) (nodesOf items graph)
  where
    graph = built edits

genScene :: Gen Scene
genScene =
    Scene
        <$> Gen.frequency
            [ (4, pure Unsent)
            , (1, pure Running)
            ,
                ( 3
                , Back
                    <$> Gen.element
                        [ Finished (oneLine "done") Routine
                        , Ended (Stop Blocked "no access")
                        , AsksUp (QId (runId "c0") 1)
                        , Awaits Ci (oneLine "PR #1")
                        ]
                )
            ]
        <*> Gen.frequency [(2, pure Nothing), (3, Just <$> Gen.enumBounded)]

-- | The graph with each scene played on it: the worker sent and heard, then the status recorded.
stage :: [(Int, Scene)] -> Items -> Either (ChildRefusal Int) Items
stage scenes graph = foldM play graph (zip [1 ..] scenes)
  where
    play now (n, (node, scene)) =
        maybe id (record (Stamp n) node (Revision 0)) scene.status <$> case scene.worker of
            Unsent -> Right now
            Running -> spawned items (Stamp n) [] (childOf node) now
            Back said ->
                spawned items (Stamp n) [] (childOf node) now
                    >>= handedBack items (runOf node) said

{- | The join's rule, read off the scene: when the node no longer holds the
await, by the 'Settling' table of ADR 0024.
-}
settledIn :: Scene -> Bool
settledIn scene = case scene.status of
    Just Shelved -> True
    Just Done -> not (runs scene.worker)
    Just Merged -> not (runs scene.worker)
    Just Reworking -> False
    Just Pending -> False
    Nothing -> case scene.worker of
        Back (Finished _ _) -> True
        Back (Ended _) -> False
        Back (AsksUp _) -> False
        Back (Awaits _ _) -> False
        Running -> False
        Unsent -> False

-- | The node may take a worker now: not settled, no worker on it, no stop to triage, not awaiting past its finished worker.
startable :: Scene -> Bool
startable scene =
    not (settledIn scene) && case scene.worker of
        Unsent -> True
        Running -> False
        Back (Finished _ _) -> scene.status /= Just Pending
        Back (Ended _) -> False
        Back (AsksUp _) -> False
        Back (Awaits _ _) -> False

-- | The worker still runs: sent and silent, or asking up or awaiting.
runs :: Worker -> Bool
runs = \case
    Unsent -> False
    Running -> True
    Back (Finished _ _) -> False
    Back (Ended _) -> False
    Back (AsksUp _) -> True
    Back (Awaits _ _) -> True

doneRunning :: Scene -> Bool
doneRunning scene = scene.status `elem` [Just Done, Just Merged] && runs scene.worker

-- | The edit with every edge taken out, so its graph is an antichain.
edgeless :: Op -> Op
edgeless = \case
    Edit (Add n item) -> Edit (Add n item {deps = []})
    Edit (Change item) -> Edit (Change item {deps = []})
    Edit (Depend node _) -> Edit (Depend node [])
    Drop node -> Drop node

{- | No node builds on itself: Kahn's order, taking a node once every node it
waits on is taken, takes them all. An oracle apart from the graph's own
strongly connected components.
-}
acyclic :: [Item] -> Bool
acyclic = go []
  where
    go taken left = case [ node
                         | node <- left
                         , all (`elem` taken) (filter (`elem` map (.id) left <> taken) node.deps)
                         ] of
        [] -> null left
        free ->
            go
                (taken <> map (.id) free)
                [node | node <- left, node.id `notElem` map (.id) free]

-- | One step a lead or a hook takes on a span kind's plan, taken or refused.
data SpanStep
    = Grow Int
    | Rebrief Int [Int]
    | -- | A spawn at the node's live version, as its brief names it.
      Send Int
    | -- | A spawn at a version that may not be live: a stale brief.
      SendAt Int Natural
    | -- | A hand-back at the node's live version.
      End Int Ending
    | -- | A hand-back at a version that may not be live.
      EndAt Int Natural Ending
    | Halt Int
    deriving stock (Show)

-- | Steps on a few nodes, mostly spawns and hand-backs at the live version, so caps are met.
genSpanStep :: Gen SpanStep
genSpanStep =
    Gen.frequency
        [ (2, Grow <$> spanId)
        , (2, Rebrief <$> spanId <*> Gen.subsequence spanIds)
        , (6, Send <$> spanId)
        , (1, SendAt <$> spanId <*> version)
        , (6, End <$> spanId <*> ending)
        , (1, EndAt <$> spanId <*> version <*> ending)
        , (1, Halt <$> spanId)
        ]
  where
    spanId = Gen.element spanIds
    version = Gen.element [1, 2, 3]
    ending =
        Gen.frequency
            [(1, pure Completed), (8, Gen.element [Failed, HandedOver, Halted])]

spanIds :: [Int]
spanIds = [1 .. 3]

stepped :: Fuel -> SpanStep -> Items -> Either (SpanRefusal Int) Items
stepped fuel step graph = case step of
    Grow node -> grow spanItems fuel 1 (Item node []) graph
    Rebrief node deps -> first SpanGraph (edit spanItems (Change (Item node deps)) graph)
    Send node -> sent spanItems fuel node (versionOf graph node) graph
    SendAt node version -> sent spanItems fuel node (Revision version) graph
    End node ending -> ended spanItems node (versionOf graph node) ending graph
    EndAt node version ending -> ended spanItems node (Revision version) ending graph
    Halt node -> first SpanGraph (halt spanItems node graph)
