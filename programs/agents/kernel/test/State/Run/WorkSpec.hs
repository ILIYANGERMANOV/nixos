module State.Run.WorkSpec (spec) where

import Data.Either (isLeft)
import Data.Foldable (toList)
import Data.List (sort)
import Data.List.NonEmpty (NonEmpty (..))
import Data.Map.Strict qualified as Map
import Data.Maybe (isJust, isNothing)
import Hedgehog (Gen, cover, forAll, (===))
import Hedgehog.Gen qualified as Gen
import Hedgehog.Range qualified as Range
import State.Category.Flow (AgentRole (..))
import State.Category.Fuel (always)
import State.Run.Event (ChildTask (..))
import State.Run.Work
import Test.Hspec (Spec, describe, it, shouldBe)
import Test.Hspec.Hedgehog (hedgehog)

spec :: Spec
spec = describe "State.Run.Work" $ do
    it "replay: the edits a graph took rebuild it, each taken again" . hedgehog $ do
        edits <- forAll genEdits
        let (graph, taken) = folded edits
        cover 10 "an edit refused" (length taken < length edits)
        folded taken === (graph, taken)

    it "replay: records joined in any order give one status" . hedgehog $ do
        records <- forAll genRecords
        shuffled <- forAll (Gen.shuffle records)
        cover 10 "two records of one node and revision" (sharesKey records)
        statuses (recorded records planned) === statuses (recorded shuffled planned)

    it "idempotent: a record joined twice equals it joined once" . hedgehog $ do
        records <- forAll (Gen.filter (not . null) genRecords)
        again <- forAll (Gen.element records)
        let once = recorded records planned
        cover 10 "some record overwritten" (sharesKey records)
        recorded [again] once === once

    it
        "ready: a live node is ready exactly when unstarted and each node it waits on enables"
        . hedgehog
        $ do
            graph <- forAll genGraph
            let unstarted node = isNothing (statusOf graph node.id)
                expected =
                    [ node.id
                    | node <- nodesOf items graph
                    , unstarted node
                    , all (enabled items graph) node.deps
                    ]
            cover
                10
                "a node waits"
                ( any
                    (\node -> unstarted node && node.id `notElem` expected)
                    (nodesOf items graph)
                )
            cover 10 "a node is ready" (not (null expected))
            map (.id) (ready items [] graph) === expected

    it "join: the await ends exactly when every live node is settled" . hedgehog $ do
        graph <- forAll genGraph
        let everySettled = all (\node -> isJust (statusOf graph node.id)) (nodesOf items graph)
        cover 10 "settled" everySettled
        cover 10 "open" (not everySettled)
        (settled items graph, isLeft (leave items graph))
            === (everySettled, not everySettled)

    it "acyclic: no edit sequence stores a cycle" . hedgehog $ do
        graph <- fst . folded <$> forAll genEdits
        acyclic (nodesOf items graph) === True

    it "acyclic: an edit is refused as a cycle exactly when it would close one"
        . hedgehog
        $ do
            graph <-
                forAll (Gen.filter (not . null . nodesOf items) (fst . folded <$> genEdits))
            let live = nodesOf items graph
            (node, deps) <-
                forAll
                    ((,) <$> Gen.element (map (.id) live) <*> Gen.subsequence (map (.id) live))
            let naive = [if other.id == node then other {deps} else other | other <- live]
                verdict = edit items (Depend node deps) graph
            cover 10 "refused as a cycle" (isCycle verdict)
            cover 10 "taken" (either (const False) (const True) verdict)
            isCycle verdict === not (acyclic naive)

    it "antichain: with no edges, every live unstarted node is ready at once"
        . hedgehog
        $ do
            graph <-
                forAll (recordedOn . fst . folded . map edgeless <$> genEdits <*> genRecords)
            cover 10 "some node unstarted" (not (null (ready items [] graph)))
            map (.id) (ready items [] graph)
                === [node.id | node <- nodesOf items graph, isNothing (statusOf graph node.id)]

    describe "a dropped node" $ do
        let dropped1 = applied [Add 1 (Item 1 []), Add 2 (Item 2 []), Drop 1]
        it "leaves the plan, its id a tombstone" $
            map (.id) . nodesOf items <$> dropped1 `shouldBe` Right [2]
        it "is never added again under its id" $
            (dropped1 >>= edit items (Add 3 (Item 1 []))) `shouldBe` Left (Dropped 1)
        it "is changed no more" $
            (dropped1 >>= edit items (Change (Item 1 [2]))) `shouldBe` Left (Dropped 1)
        it "holds a second drop already" $
            (dropped1 >>= edit items (Drop 1)) `shouldBe` dropped1
        it "is refused while a live node builds on it" $
            applied [Add 1 (Item 1 []), Add 2 (Item 2 [1]), Drop 1]
                `shouldBe` Left (Needed 1 (2 :| []))
        it "is refused while a worker is at work on it" $
            ( applied [Add 1 (Item 1 [])]
                >>= spawning items (Stamp 1) [] 1
                >>= edit items (Drop 1)
            )
                `shouldBe` Left (AtWork 1)
        it "is refused when the plan never had it" $
            applied [Add 1 (Item 1 []), Drop 9] `shouldBe` Left (Unknown 9)

    describe "a changed node" $ do
        it "takes the node's new value in its place" $
            map (\node -> (node.id, node.deps)) . nodesOf items
                <$> applied [Add 1 (Item 1 []), Add 2 (Item 2 []), Change (Item 1 [2])]
                `shouldBe` Right [(1, [2]), (2, [])]
        it "is refused naming a node the plan lacks" $
            applied [Add 1 (Item 1 []), Change (Item 1 [9])] `shouldBe` Left (Unknown 9)
        it "is refused on a node the plan never had" $
            applied [Change (Item 9 [])] `shouldBe` Left (Unknown 9)
        it "is refused closing a cycle" $
            either
                ringOf
                (const [])
                (applied [Add 1 (Item 1 []), Add 2 (Item 2 [1]), Depend 1 [2]])
                `shouldBe` [1, 2]
  where
    applied = foldl (\graph change -> graph >>= edit items change) (Right planned)
    isCycle = either (not . null . ringOf) (const False)
    ringOf = \case
        Cycle ring -> sort (toList ring)
        _ -> []

-- | A node of a test kind: an id and the nodes it waits on.
data Item = Item {id :: Int, deps :: [Int]}
    deriving stock (Eq, Show)

-- | Done settles; Merged settles and enables, as a slice's statuses would.
data Status = Done | Merged
    deriving stock (Eq, Show, Enum, Bounded)

type Items = Work Int Item Status ()

items :: Kind Int Item Status
items =
    Kind
        { noun = "item"
        , worker = AgentRole "implementer"
        , runsAs = AsSpan
        , key = (.id)
        , after = (.deps)
        , buildsOn = const []
        , withAfter = \deps item -> item {deps}
        , childNode = const Untasked
        , settles = \case
            Done -> OnceIdle
            Merged -> OnceIdle
        , enables = \case
            Done -> False
            Merged -> True
        , seed = []
        , retries = always 1
        }

ids :: [Int]
ids = [1 .. 6]

genId :: Gen Int
genId = Gen.element ids

planned :: Items
planned = empty

{- | A plan of some of the ids, each waiting on earlier ones, then any edits:
some taken, some refused.
-}
genEdits :: Gen [Edit Int Item]
genEdits = do
    plan <-
        Gen.subsequence ids
            >>= traverse (\node -> Add 1 . Item node <$> Gen.subsequence (filter (< node) ids))
    more <-
        Gen.list
            (Range.linear 0 8)
            ( Gen.frequency
                [ (2, Add 1 <$> (Item <$> genId <*> Gen.subsequence ids))
                , (2, Change <$> (Item <$> genId <*> Gen.subsequence ids))
                , (1, Drop <$> genId)
                , (2, Depend <$> genId <*> Gen.subsequence ids)
                ]
            )
    pure (plan <> more)

-- | The graph the edits make, and the edits it took: a refused one is not logged.
folded :: [Edit Int Item] -> (Items, [Edit Int Item])
folded = foldl step (planned, [])
  where
    step (graph, taken) change = case edit items change graph of
        Right next -> (next, taken <> [change])
        Left _ -> (graph, taken)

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

recorded :: [(Int, (Int, Revision, Status))] -> Items -> Items
recorded records graph =
    foldl
        ( \now (n, (node, revision, status)) -> record (Stamp (fromIntegral n)) node revision status now
        )
        graph
        records

sharesKey :: [(Int, (Int, Revision, Status))] -> Bool
sharesKey records =
    any
        (> 1)
        ( Map.fromListWith
            (+)
            [((node, revision), 1 :: Int) | (_, (node, revision, _)) <- records]
        )

-- | A graph from edits, its nodes' statuses recorded.
genGraph :: Gen Items
genGraph = recordedOn . fst . folded <$> genEdits <*> genRecords

recordedOn :: Items -> [(Int, (Int, Revision, Status))] -> Items
recordedOn graph records = recorded records graph

-- | The edit with every edge taken out, so its graph is an antichain.
edgeless :: Edit Int Item -> Edit Int Item
edgeless = \case
    Add n item -> Add n item {deps = []}
    Change item -> Change item {deps = []}
    Drop node -> Drop node
    Depend node _ -> Depend node []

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
