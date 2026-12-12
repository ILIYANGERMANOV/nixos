module State.Run.Work.SliceSpec (spec) where

import Control.Monad (foldM, void)
import Data.Either (fromRight)
import Data.Function ((&))
import Data.List.NonEmpty (NonEmpty (..))
import Data.List.NonEmpty qualified as NonEmpty
import Data.Map.Strict qualified as Map
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as Text
import Hedgehog (Gen, PropertyT, cover, forAll, (===))
import Hedgehog qualified
import Hedgehog.Gen qualified as Gen
import Hedgehog.Range qualified as Range
import Numeric.Natural (Natural)
import State.Category.Fuel (Fuel (..), atFuel)
import State.Run.Event (
    AgentRole (..),
    Checkout (..),
    Envelope (..),
    Event (SliceAdded, SliceMoved, SpanEnded, SpanStarted, Started),
    Harness (..),
    Problem (..),
    Sha (..),
    Slice (..),
    SliceEnding (..),
    SliceId,
    SliceJob (..),
    SliceMove (..),
    Source (..),
    SpanEnding (..),
    SpanId (..),
    SpanStart (..),
    unreported,
 )
import State.Run.EventGen (
    absolutePath,
    fuelSet,
    genSha,
    genSlice,
    genSliceId,
    line,
    logOf,
    sliceId,
    sliceOf,
    start,
    titled,
 )
import State.Run.Fold (RunState (..), replay)
import State.Run.Id (Digest (..))
import State.Run.RunGen (g)
import State.Run.Work (
    AsSpan (..),
    Attempt (..),
    Ending (..),
    Kind (..),
    Life (..),
    Refusal (..),
    Revision (..),
    SpanRefusal (..),
    Stamp (..),
 )
import State.Run.Work qualified as Work
import State.Run.Work.Slice (SliceWork)
import State.Run.Work.Slice qualified as Slice
import State.Step.Artifact (Label (..))
import State.Step.Fan qualified as Fan
import Test.Hspec (Spec, describe, it, shouldBe)
import Test.Hspec.Hedgehog (hedgehog)

spec :: Spec
spec = describe "State.Run.Work.Slice" $ do
    describe "an implementer's brief head" $ do
        it "reads back the slice and version it prints, anywhere in a prompt" $ hedgehog $ do
            slice <- forAll genSliceId
            version <- forAll (Gen.integral (Range.linear 1 50))
            above <- forAll (Gen.element ["", "Spawned for the plan.\n"])
            let prompt = above <> Text.unlines (Slice.briefHead slice version) <> "\nBuild it.\n"
            Slice.briefSlice implementer prompt === Just slice
            Slice.briefVersion prompt === Just version
        it "names no slice for another role, or a prompt with no Slice: line" $
            ( Slice.briefSlice (AgentRole "refactorer") "Slice: s1\nBrief: v1\n"
            , Slice.briefSlice implementer "Build it.\nBrief: v1\n"
            , Slice.briefVersion "Slice: s1\nBrief: two\n"
            )
                `shouldBe` (Nothing, Nothing, Nothing)

    describe "a slice's job" $ do
        it "takes a worker of its kind's families" $ hedgehog $ do
            slice <- forAll genSlice
            Hedgehog.assert (Set.member (Slice.roleOf slice.job) Slice.kind.workers)
        it "is worked by its own role alone: an implementer builds, a fixer fixes" $ do
            let work = planned [add "s1" [], Slice.added Low 1 fixS2]
                briefed slice = "Slice: " <> slice <> "\nBrief: v1\n"
                worked role slice = (\plan -> Slice.sliceWorked plan role (briefed slice)) <$> work
            map
                (uncurry worked)
                [(implementer, "s1"), (fixer, "s2"), (fixer, "s1"), (implementer, "s2")]
                `shouldBe` map Right [Just (s "s1"), Just (s "s2"), Nothing, Nothing]
        it "still names a slice the plan lacks, for its record to be refused by name" $
            Slice.sliceWorked Work.empty fixer "Slice: s9\nBrief: v1\n"
                `shouldBe` Just (s "s9")
    describe "the plan" $ do
        it "takes slices in the order added, each waiting on the ones it names" $
            map (\slice -> (slice.id, slice.deps)) . Work.nodesOf Slice.kind
                <$> planned [add "s1" [], add "s2" ["s1"]]
                `shouldBe` Right [(s "s1", []), (s "s2", [s "s1"])]
        it "refuses an id it has, one dropped, and a slice waiting on one it lacks" $
            map
                planned
                [ [add "s1" [], add "s1" []]
                , [add "s1" [], Slice.dropped (s "s1"), add "s1" []]
                , [add "s2" ["s1"]]
                ]
                `shouldBe` [ Left (SpanGraph (Exists (s "s1")))
                           , Left (SpanGraph (Dropped (s "s1")))
                           , Left (SpanGraph (Unknown (s "s1")))
                           ]
        it "refuses a change that would make slices wait on each other" $
            ringOf (planned [add "s1" [], add "s2" ["s1"], change "s1" ["s2"]])
                `shouldBe` Left [s "s1", s "s2"]
        it "refuses to drop a slice a live slice waits on" $
            planned [add "s1" [], add "s2" ["s1"], Slice.dropped (s "s1")]
                `shouldBe` Left (SpanGraph (Needed (s "s1") (s "s2" :| [])))
        it "refuses a slice past its cap of live slices at each Fuel" $
            map
                ( \(fuel, cap) ->
                    planned
                        [ Slice.added fuel 1 (sliceOf (Text.pack (show n)) [])
                        | n <- [1 .. cap + 1 :: Int]
                        ]
                )
                [(Low, 36), (Balanced, 48), (Max, 150)]
                `shouldBe` map (Left . Full) [36, 48, 150]

    describe "a slice's brief" $ do
        it "changes in place before a worker was sent, and makes its next version after" $
            map
                (fmap (`Slice.liveVersion` s "s1") . planned)
                [ [add "s1" [], rebrief "s1" "two"]
                , [add "s1" [], send "s1", rebrief "s1" "two"]
                ]
                `shouldBe` [Right 1, Right 2]
        it "reopens a merged slice once changed past its worker" $
            (\work -> Work.settledAt Slice.kind work (s "s1"))
                <$> planned [add "s1" [], send "s1", merge "s1", rebrief "s1" "more"]
                `shouldBe` Right False

    describe "a slice's worker" $ do
        it
            "holds a spawn or a merge recorded again, and a stop while no worker runs, a never-sent slice's too"
            $ map
                ( fmap
                    ( \work ->
                        [ Slice.holds Low (s "s1") move work
                        | move <- [WorkerSent 1, WorkerStopped, SliceMerged sha Nothing]
                        ]
                    )
                    . planned
                )
                [[add "s1" []], [add "s1" [], send "s1", merge "s1"]]
                `shouldBe` [Right [False, True, False], Right [True, False, True]]
        it "is refused past the Fuel's retries, a stop counting as one" $
            map
                ( \fuel ->
                    void $ planned [add "s1" [], sendAt fuel, stop, sendAt fuel, stop, sendAt fuel]
                )
                [Low, Balanced]
                `shouldBe` [Left (OutOfRetries (s "s1") (Revision 1)), Right ()]

    describe "a slice's checkouts" $ do
        let cut slice path = Slice.moved Low (Stamp 1) (s slice) (WorktreeCut (absolutePath path))
            revision c = Sha (Text.replicate 40 c)
            spawned slice version base =
                SpanStarted
                    ( SpanStart
                        implementer
                        implementer
                        (Harness "claude-code")
                        (Text.unlines (Slice.briefHead (s slice) version))
                        Nothing
                        Nothing
                        Nothing
                        (InRepo (absolutePath "/work/slice") base)
                    )
            endedAt seq' = SpanEnded (SpanId seq') (NoHandback Nothing) unreported
        it "is the worktree the lead cut last for the slice" $
            (\work -> map (Slice.worktreeOf work) [s "s1", s "s2", s "s3"])
                <$> planned
                    [ add "s1" []
                    , add "s2" []
                    , add "s3" []
                    , cut "s1" "/work/a"
                    , cut "s2" "/work/b"
                    , cut "s1" "/work/c"
                    ]
                `shouldBe` Right [Just (absolutePath "/work/c"), Just (absolutePath "/work/b"), Nothing]
        it "runs from its first worker's base to the head its last ended worker left" $
            let logged =
                    logOf
                        ( spawned "s1" 1 (revision "a")
                            :| [ endedAt 0 (Just (revision "b"))
                               , spawned "s2" 1 (revision "c")
                               , spawned "s1" 2 (revision "b")
                               , endedAt 3 (Just (revision "d"))
                               , endedAt 2 Nothing
                               ]
                        )
             in map (`Slice.revisionsIn` logged) [s "s1", s "s2", s "s3"]
                    `shouldBe` [Just (revision "a", revision "d"), Nothing, Nothing]

    describe "the slices' join" $ do
        it
            "waits on a done slice until the lead merges it, sending it no worker meanwhile"
            $ ( \work ->
                    ( Work.settled Slice.kind work
                    , map (.id) (Work.ready Slice.kind [] work)
                    , Work.unrecorded Slice.kind work (s "s1")
                    )
              )
                <$> planned [add "s1" [], add "s2" ["s1"], send "s1", done "s1"]
                `shouldBe` Right (False, [], True)
        it "frees a slice's dependents once it merged, and settles once all merged" $
            map
                ( fmap
                    ( \work -> (map (.id) (Work.ready Slice.kind [] work), Work.settled Slice.kind work)
                    )
                    . planned
                    . ([add "s1" [], add "s2" ["s1"], send "s1", done "s1", merge "s1"] <>)
                )
                [[], [send "s2", done "s2", merge "s2"]]
                `shouldBe` [Right ([s "s2"], False), Right ([], True)]

    it "takes a spawn the hook and the lead both record as one worker" $
        (`Work.attemptsOf` s "s1") . (.slices)
            <$> replay
                g
                ( logOf (Started start :| [fuelSet Low, SliceAdded (sliceOf "s1" []), spawn])
                    <> pure ((line 4 spawn) {source = Hook (Digest "00000000deadbeef")})
                )
            `shouldBe` Right [Attempt (Revision 1) Runs]

    it "acyclic: no sequence of slice edits stores a cycle" . hedgehog $ do
        edits <- forAll ((<>) <$> genPlan <*> Gen.list (Range.linear 1 12) genEdit)
        let work = lenient edited Work.empty edits
            live = Work.nodesOf Slice.kind work
        cover 10 "a slice waits on another" (not (all (null . (.deps)) live))
        kahn live === True

    it
        "ready: a slice takes a worker exactly when the graph lists it ready and the send is taken"
        . hedgehog
        $ do
            fuel <-
                forAll (Gen.frequency [(3, pure Low), (1, pure Balanced), (1, pure Max)])
            plan <- forAll genPlan
            moves <- forAll (Gen.list (Range.linear 0 30) genMove)
            let base = lenient edited Work.empty plan
                work = lenient (movedBy fuel) base moves
                standings =
                    [ (slice.id, Slice.standing fuel work slice)
                    | slice <- Work.nodesOf Slice.kind work
                    ]
                ready = map (.id) (Work.ready Slice.kind [] work)
                taken slice =
                    either
                        (const False)
                        (/= work)
                        (Slice.moved fuel (Stamp 99) slice (sent work slice) work)
            cover 10 "a slice takes a worker" (any (sendable . snd) standings)
            cover 1 "a slice is spent" (any (spent . snd) standings)
            [(slice, sendable standing, spent standing) | (slice, standing) <- standings]
                === [ ( slice
                      , slice `elem` ready && taken slice
                      , slice `elem` ready && not (taken slice)
                      )
                    | (slice, _) <- standings
                    ]

    it
        "bounded: a slice version's workers never pass 1 + its retries + its successors"
        . hedgehog
        $ do
            (fuel, work) <- spentVersions
            let perVersion =
                    Map.fromListWith
                        (+)
                        [ ((slice, attempt.briefed), 1 :: Natural)
                        | slice <- map sliceId ids
                        , attempt <- Work.attemptsOf work slice
                        ]
                workers =
                    1
                        + atFuel fuel Slice.retries
                        + atFuel fuel Slice.successors
            cover 5 "a version sent its cap of workers" (workers `elem` perVersion)
            filter (> workers) (Map.elems perVersion) === []

    it
        "bounded: a slice version's failed or stopped workers never pass 1 + its retries"
        . hedgehog
        $ do
            (fuel, work) <- spentVersions
            let retried = endedPerVersion (`elem` [Failed, Halted]) work
                cap = 1 + atFuel fuel Slice.retries
            cover 5 "a version spent its retries" (cap `elem` retried)
            filter (> cap) (Map.elems retried) === []

    it
        "bounded: a slice version's handed-over workers never pass 1 + its successors"
        . hedgehog
        $ do
            (fuel, work) <- spentVersions
            let handedOver = endedPerVersion (== HandedOver) work
                cap = 1 + atFuel fuel Slice.successors
            cover 5 "a version spent its successors" (cap `elem` handedOver)
            filter (> cap) (Map.elems handedOver) === []

    it "bounded: a plan never holds more live slices than its cap"
        . hedgehog
        $ do
            fuel <- forAll (Gen.element [Low, Balanced, Max])
            let cap = atFuel fuel Slice.kind.runsAs.perPlan
            -- Distinct adds, half the time past the cap, so each Fuel's cap comes into reach.
            count <-
                forAll
                    ( Gen.frequency
                        [ (1, Gen.integral (Range.constant 0 (cap + 10)))
                        , (1, Gen.integral (Range.constant cap (cap + 10)))
                        ]
                    )
            let slices = [sliceOf (Text.pack (show n)) [] | n <- [1 .. count]]
                live =
                    fromIntegral
                        ( length
                            (Work.nodesOf Slice.kind (lenient (Slice.added fuel 1) Work.empty slices))
                        )
            cover 5 "the plan holds its cap of slices" (live == cap)
            cover 5 "the plan holds its cap of slices at Max" (fuel == Max && live == cap)
            Hedgehog.assert (live <= cap)

    it "replay: merges joined in any order, or one again, give one status"
        . hedgehog
        $ do
            merges <-
                forAll (Gen.list (Range.linear 1 8) ((,) <$> Gen.element ids <*> genSha))
            shuffled <- forAll (Gen.shuffle (zip [1 ..] merges))
            again <- forAll (Gen.element (zip [1 ..] merges))
            let joined = foldl (\now (n, merge') -> merged n merge' now) base
                base = fromRight' (planned [add i [] | i <- ids])
                once = joined (zip [1 ..] merges)
            cover 10 "a slice merged twice" (length merges > length ids)
            ( Work.statuses (joined shuffled)
                , Work.statuses (joined (zip [1 ..] merges <> [again]))
                )
                === (Work.statuses once, Work.statuses once)
  where
    s = sliceId
    planned = foldM (&) Work.empty
    add slice deps = Slice.added Low 1 (sliceOf slice deps)
    change slice deps = Slice.changed (sliceOf slice deps)
    rebrief slice brief = Slice.changed (Slice (s slice) [] (titled brief) Builds)
    fixS2 = Slice (s "s2") [] (titled "fix A") (Fixes (Row (Label "A") :| []))
    implementer = Fan.implementer
    fixer = Fan.fixer
    send = movedBy Low . Send
    sendAt fuel = movedBy fuel (Send "s1")
    stop = movedBy Low (Stop "s1")
    merge = movedBy Low . Merge
    done slice work =
        Work.ended Slice.kind (s slice) (Work.versionOf work (s slice)) Completed work
    merged n (slice, sha') = fromRight' . Slice.moved Low (Stamp n) (s slice) (SliceMerged sha' Nothing)
    ringOf = either (Left . sortedRing) Right
    sortedRing = \case
        SpanGraph (Cycle ring) -> NonEmpty.toList (NonEmpty.sort ring)
        other -> error (show other)
    spawn = SliceMoved (s "s1") (WorkerSent 1)

ids :: [Text]
ids = ["s1", "s2", "s3"]

sha :: Sha
sha = Sha (Text.replicate 4 "0123456789")

fromRight' :: (Show e) => Either e a -> a
fromRight' = either (error . show) id

-- | The steps taken in order, each one refused skipped.
lenient ::
    (step -> SliceWork -> Either e SliceWork) -> SliceWork -> [step] -> SliceWork
lenient take' = foldl (\now step -> fromRight now (take' step now))

-- | A plan and a run of moves at some Fuel, mostly unfinished endings of @s1@, so a version's caps come into reach.
spentVersions :: PropertyT IO (Fuel, SliceWork)
spentVersions = do
    fuel <-
        forAll (Gen.frequency [(3, pure Low), (1, pure Balanced), (1, pure Max)])
    plan <- forAll genPlan
    moves <-
        forAll
            ( Gen.list
                (Range.linear 10 80)
                ( Gen.frequency
                    [ (6, pure (Send "s1"))
                    , (4, pure (HandBack "s1" BriefHandedOver))
                    , (1, pure (HandBack "s1" BriefFailed))
                    , (1, pure (Stop "s1"))
                    , (1, genMove)
                    ]
                )
            )
    pure (fuel, lenient (movedBy fuel) (lenient edited Work.empty plan) moves)

-- | How many of each slice version's workers ended so, by the version they count toward.
endedPerVersion ::
    (Ending -> Bool) -> SliceWork -> Map.Map (SliceId, Revision) Natural
endedPerVersion counts work =
    Map.fromListWith
        (+)
        [ ((slice, counted), 1)
        | slice <- map sliceId ids
        , Attempt _ (Over counted ending) <- Work.attemptsOf work slice
        , counts ending
        ]

-- | An edit the lead makes to a slice of the plan.
data Edit = Add Slice | Change Slice | Drop SliceId
    deriving stock (Show)

-- | What befalls a slice's worker, or the slice: a send, a hand-back, a stop, a merge or a new brief.
data Move
    = Send Text
    | HandBack Text SliceEnding
    | Stop Text
    | Merge Text
    | Rebrief Text Text
    deriving stock (Show)

-- | A move, most on the first slice, which waits on none, so its worker's caps come into reach.
genMove :: Gen Move
genMove = do
    slice <- Gen.frequency [(6, pure "s1"), (1, pure "s2"), (1, pure "s3")]
    Gen.frequency
        [ (4, pure (Send slice))
        , (4, HandBack slice <$> Gen.element [BriefDone, BriefFailed, BriefHandedOver])
        , (1, pure (Stop slice))
        , (2, pure (Merge slice))
        , (1, Rebrief slice <$> Gen.element ["again", "more"])
        ]

-- | The move as the slice's events take it, a worker sent and ended at the version the lead would name.
movedBy :: Fuel -> Move -> SliceWork -> Either (SpanRefusal SliceId) SliceWork
movedBy fuel move work = case move of
    Send slice -> Slice.moved fuel (Stamp 9) (sliceId slice) (sent work (sliceId slice)) work
    HandBack slice ending ->
        Slice.moved
            fuel
            (Stamp 9)
            (sliceId slice)
            (WorkerEnded (Slice.briefedAt work (sliceId slice)) ending Set.empty)
            work
    Stop slice -> Slice.moved fuel (Stamp 9) (sliceId slice) WorkerStopped work
    Merge slice -> Slice.moved fuel (Stamp 9) (sliceId slice) (SliceMerged sha Nothing) work
    Rebrief slice brief -> Slice.changed (Slice (sliceId slice) [] (titled brief) Builds) work

-- | A worker sent to the slice at its live version.
sent :: SliceWork -> SliceId -> SliceMove
sent work slice = WorkerSent (Slice.liveVersion work slice)

sendable :: Slice.Standing -> Bool
sendable = \case
    Slice.Sendable _ -> True
    Slice.MergedAt _ -> False
    Slice.Built -> False
    Slice.RunsLive -> False
    Slice.RunsStale -> False
    Slice.Waits _ -> False
    Slice.Spent _ -> False

spent :: Slice.Standing -> Bool
spent = \case
    Slice.Spent _ -> True
    Slice.Sendable _ -> False
    Slice.MergedAt _ -> False
    Slice.Built -> False
    Slice.RunsLive -> False
    Slice.RunsStale -> False
    Slice.Waits _ -> False

-- | Each slice added, waiting on some of those before it.
genPlan :: Gen [Edit]
genPlan =
    traverse
        (\(n, slice) -> Add . sliceOf slice <$> Gen.subsequence (take n ids))
        (zip [0 ..] ids)

-- | One edit of a few slices, which the plan takes or refuses.
genEdit :: Gen Edit
genEdit = do
    slice <- Gen.element ids
    deps <- Gen.subsequence ids
    Gen.element
        [Add (sliceOf slice deps), Change (sliceOf slice deps), Drop (sliceId slice)]

edited :: Edit -> SliceWork -> Either (SpanRefusal SliceId) SliceWork
edited = \case
    Add slice -> Slice.added Low 1 slice
    Change slice -> Slice.changed slice
    Drop slice -> Slice.dropped slice

{- | No slice waits on itself: Kahn's order, taking a slice once every slice
it waits on is taken, takes them all.
-}
kahn :: [Slice] -> Bool
kahn = go []
  where
    go taken left = case [slice | slice <- left, all (`elem` taken) slice.deps] of
        [] -> null left
        free ->
            go
                (taken <> map (.id) free)
                [slice | slice <- left, slice.id `notElem` map (.id) free]
