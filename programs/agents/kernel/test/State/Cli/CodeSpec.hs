{- | Each refusal's code: one per constructor, stable, never @other@; and
each refusal's fix: shell lines that run as written once the agent's own
slots are filled.
-}
module State.Cli.CodeSpec (spec, continues) where

import Data.Char (isAsciiLower)
import Data.Foldable (toList)
import Data.List (nub)
import Data.List.NonEmpty (NonEmpty (..))
import Data.List.NonEmpty qualified as NonEmpty
import Data.Map.Strict qualified as Map
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as Text
import Hedgehog (Gen, annotateShow, assert, forAll, (===))
import Hedgehog.Gen qualified as Gen
import Hedgehog.Range qualified as Range
import State.Category.Flow (Name (..))
import State.Category.Fuel (Fuel (..))
import State.Category.Graph (Node (..), OpenGraph (..), places)
import State.Category.Step (EventName (..), OutcomeName (..))
import State.Cli.Command (
    Command (OnRun),
    CommandRefusal (..),
    Failure (..),
    RunCommand (Record),
    explainRefusal,
    hatchOf,
    refusalCode,
 )
import State.Cli.Query (SqlRefusal (..))
import State.Cli.Route (Segment (..), segments, stateCommands)
import State.FlowName (FlowName (ReviewFlow))
import State.Golden (golden)
import State.Protocol.Record (Recording (Plain), slotName)
import State.Protocol.SlotFill (fill)
import State.Requirement (Version (..))
import State.Requirement qualified as Requirement
import State.Review.Cause qualified as Cause
import State.Review.Finding (
    ConcernId,
    LineCount (..),
    Path,
    Undecided (OnConcern, OnFinding),
    pathText,
 )
import State.Review.Fixtures qualified as Review
import State.Review.Log qualified as Log
import State.Review.Reviewer (Lane (BlockersLane), ReviewerId (LaneId))
import State.Review.Slot (ShardRef (Planned, WholeDiff), Slot (..))
import State.Role (Rung (..))
import State.Run.Ask (Above (..), Kind (..), QId (..), Reply (..), qidText)
import State.Run.Ask qualified as Ask
import State.Run.Epic qualified as Epic
import State.Run.Event (
    Event (ShardPlanned),
    InstructionKind (GoalInstruction),
    Label (..),
    RefusalCode (..),
    RunId,
    SliceId,
    SpanId (..),
    StateName (..),
    Stop (..),
    StopReason (..),
    TaskId (..),
    VerdictKey (..),
 )
import State.Run.Event qualified as Event
import State.Run.EventGen (
    absolutePath,
    causeId,
    epicNamed,
    fuelSet,
    genShard,
    genSliceId,
    genTaskId,
    oneLine,
    requirementId,
    runId,
    shardId,
    sliceId,
    titled,
    uri,
 )
import State.Run.Fold (Barred (..), Break (..), Refusal (..), RunState (..))
import State.Run.Fold qualified as Fold
import State.Run.Gap qualified as Gap
import State.Run.Id (
    Digest (..),
    EventId (..),
    EventRef (..),
    seamsShard,
    sliceIdText,
 )
import State.Run.RunGen (flowGraph, g, loadSteps, runAt)
import State.Run.Strictness (Hatch (..), Strictness (..))
import State.Run.Work qualified as Work
import State.Run.Work.Reviewer qualified as Reviewer
import State.Run.Work.Task qualified as Task
import State.Step.Artifact (EpicName, Url (..))
import State.Table (Steps)
import Test.Hspec (Spec, describe, it, runIO, shouldBe, shouldSatisfy)
import Test.Hspec.Hedgehog (hedgehog)

spec :: Spec
spec = do
    steps <- runIO loadSteps
    describe "refusalCode" $ do
        it "names each refusal constructor by its code" $
            golden
                "refusal-codes.txt"
                (Text.unlines (nub (map ((.codeText) . refusalCode) (samplesWith ids))))

        it "gives no two constructors the same code" $
            let codes = map refusalCode (constructorSamples ids)
             in nub codes `shouldBe` codes

        it "never names a refusal other" $
            map refusalCode (samplesWith ids) `shouldSatisfy` notElem (RefusalCode "other")

        it "spells every code in snake_case" $
            map ((.codeText) . refusalCode) (samplesWith ids)
                `shouldSatisfy` all (Text.all (\c -> isAsciiLower c || c == '_'))

        it "gives a wrapped refusal its inner code" $
            map
                refusalCode
                [ FoldRefused (NotAllowed (Ask.NoBasis ids.qid))
                , FoldRefused (FanRefused (Task.WorkRefused (Work.AtWork ids.task)))
                ]
                `shouldBe` [RefusalCode "no_basis", RefusalCode "at_work"]

        it "names a void that breaks the log void_breaks, whatever it breaks" $
            refusalCode
                ( FoldRefused
                    ( VoidBreaks
                        3
                        ( BreaksAt
                            4
                            (FanRefused (Task.WorkRefused (Work.ChildGraph (Work.Unknown ids.task))))
                        )
                    )
                )
                `shouldBe` RefusalCode "void_breaks"

    describe "explainRefusal's fix" $ do
        it "prints each code's fix lines" $
            golden "refusal-fixes.txt" (Text.unlines (concatMap fixLines (samplesWith ids)))

        it
            "runs as written once the agent's slots are filled: state commands, cd and && alone"
            $ concatMap (problems steps) (samplesWith ids) `shouldBe` []

        it "law: a fix line re-adding a shard adds the same shard, its scope too"
            . hedgehog
            $ do
                shard <-
                    forAll
                        -- As the parser reads it: paths it keeps, --after in order, each once.
                        ( Gen.filter
                            ( \shard ->
                                all shardPathRoundTrips (toList shard.assigned <> shard.context <> shard.ports)
                                    && Set.toAscList (Set.fromList shard.after) == shard.after
                            )
                            genShard
                        )
                -- The fix drops seams from --after, giving back the shard as drawn.
                let refused =
                        FoldRefused
                            (ReviewRefused (Log.AfterSeams shard {Log.after = shard.after <> [seamsShard]}))
                [ event
                  | fix <- toList (fixesOf refused)
                  , (_, _, OnRun (Record (Plain event)), _) <-
                        stateCommands steps Nothing (fill fix)
                  ]
                    === [ShardPlanned shard]

        it "runs as written, and names the run's ids, whatever they are" . hedgehog $ do
            drawn <- forAll genIds
            concatMap (problems steps) (samplesWith drawn) === []
            let missing =
                    [ (code, fix)
                    | refusal <- constructorSamples drawn
                    , let code = codeOf refusal
                    , (named, idText) <-
                        [ (namesQid, qidText drawn.qid)
                        , (namesTask, (\(TaskId t) -> t) drawn.task)
                        , (namesSlice, sliceIdText drawn.slice)
                        ]
                    , code `elem` named
                    , fix <- toList (fixesOf refusal)
                    , not (idText `Text.isInfixOf` fix)
                    , not ("state next" `Text.isPrefixOf` fix)
                    ]
            annotateShow missing
            assert (null missing)

        it
            "fills each argument of a step's events with a slot, at every state of every flow"
            $ concat
                [ problemsAt steps graph (At place) refusal
                | flow <- [minBound .. maxBound]
                , let graph = flowGraph flow
                , place <- Set.toList (places graph)
                , refusal <-
                    NoEdge Out (EventName (StateName "nowhere") (OutcomeName "done"))
                        : [OutOfBudget cap 1 | cap <- Map.elems graph.caps]
                ]
                `shouldBe` []

        it
            "never names a hatch in a strict review run, at any place of its graph"
            $ concat
                [ hatchesIn steps (At place) refusal
                | place <- Set.toList (places review)
                , refusal <- samplesWith ids
                , reachableWhenStrict refusal
                ]
                `shouldBe` []

        it "names each slot in lowercase words joined by dashes, in angle brackets" $
            map slotName [minBound .. maxBound]
                `shouldSatisfy` all (Text.all (\c -> isAsciiLower c || c `elem` ['-', '<', '>']))

-- | The review flow's graph: a strict run is a review run.
review :: OpenGraph
review = flowGraph ReviewFlow

{- | Each fix line of a refusal told at this place of a strict review run
that runs a hatch ('hatchOf'), with the hatch: none in a run with no dead end.
-}
hatchesIn :: Steps -> Node -> CommandRefusal -> [(Text, Text, Hatch)]
hatchesIn steps at refusal =
    [ (codeOf refusal, fix, hatch)
    | fix <- toList (explainRefusal review Strict Balanced at refusal).fixes
    , (_, _, command, _) <- stateCommands steps Nothing (fill fix)
    , Just hatch <- [hatchOf command]
    ]

{- | Whether a strict review run can meet this refusal: not one only a hatch
meets, which the run refuses first (an override's, a void's), nor a slice's
or a task's, which a review run has none of.
-}
reachableWhenStrict :: CommandRefusal -> Bool
reachableWhenStrict = \case
    FoldRefused refusal -> foldReachableWhenStrict refusal
    FileUnreadable {} -> True
    UnknownEvent {} -> True
    OutsideRunTree {} -> True
    SqlRefused {} -> True
    ReReviewLeft {} -> True
    FixSliceRefused {} -> False
    SliceJobFixed {} -> False
    ReviewersPastCap {} -> True
    NoRequirement -> True
    UnownedCauses {} -> True
    ShardOutsidePlan -> True
    OwnerOutsidePlan -> True
    StrictHatch {} -> True
    UnreadyResearch {} -> True
    ResearchSpent {} -> True
    TriageRefused {} -> True

-- | 'reachableWhenStrict' of the fold's refusal.
foldReachableWhenStrict :: Refusal -> Bool
foldReachableWhenStrict = \case
    NoSingleState {} -> False
    NotVoidable {} -> False
    VoidBreaks {} -> False
    SliceRefused {} -> False
    FanRefused {} -> False
    NotStarted -> True
    StartedTwice -> True
    OtherRun {} -> True
    Barred {} -> True
    NoEdge {} -> True
    NotSkippable {} -> True
    OutOfBudget {} -> True
    StillOpen {} -> True
    NothingToExtend -> True
    AskedTwice {} -> True
    NotPending {} -> True
    AlreadyForwarded {} -> True
    NotForwarded {} -> True
    IsParked {} -> True
    AnsweredOtherwise {} -> True
    NotAllowed {} -> True
    NotAbove {} -> True
    UnknownBasis {} -> True
    NoSlice -> True
    RequirementRefused {} -> True
    ReviewerRefused {} -> True
    ReviewRefused {} -> True
    Unjudged {} -> True
    Ungroupable {} -> True
    GroupsOnTrivial -> True
    NotAtFan -> True
    UnknownGap {} -> True
    GapClosed {} -> True
    SpanNotOpen {} -> True
    EpicRefused {} -> True
    NoActiveInstruction {} -> True
    NoOpenNeed {} -> True
    UnknownItem {} -> True

{- | What is wrong with each fix line of a refusal, once its slots are
filled: nothing for a line that runs as written. Read by the gate hook's own
shell reader, every segment is a @cd@ or a @state@ command that parses.
-}
problems :: Steps -> CommandRefusal -> [(Text, Text, Text)]
problems steps refusal = linesProblems steps refusal (fixesOf refusal)

-- | 'problems' of a fold's refusal told at this node of this graph.
problemsAt :: Steps -> OpenGraph -> Node -> Refusal -> [(Text, Text, Text)]
problemsAt steps graph at refusal =
    linesProblems
        steps
        (FoldRefused refusal)
        (explainRefusal graph Lenient Balanced at (FoldRefused refusal)).fixes

linesProblems ::
    Steps -> CommandRefusal -> NonEmpty Text -> [(Text, Text, Text)]
linesProblems steps refusal fixes =
    [ (code, fix, problem)
    | fix <- toList fixes
    , problem <- lineProblems (fill fix)
    ]
  where
    code = codeOf refusal
    lineProblems line = case segments line of
        Nothing -> ["the shell reader leaves it be"]
        Just found ->
            [ "a segment is neither cd nor a state command that parses"
            | length found
                /= length (filter isCd found) + length (stateCommands steps Nothing line)
            ]
                <> ["it runs no command" | null found, code `notElem` exceptions]
                <> ["a placeholder is left" | any (placeholder . snd) (Text.breakOnAll "<" line)]
                <> ["a $ outside \"$PWD\"" | "$" `Text.isInfixOf` Text.replace "\"$PWD\"" "" line]
                <> ["a bare view" | [only] <- [found], isView only, code `notElem` exceptions]
                <> [ "state next off the list"
                   | map (.tokens) found == [["state", "next"]]
                   , code `notElem` continues
                   ]
    isCd segment = take 1 segment.tokens == ["cd"]
    -- A slot's @<name>@, not a redirection's @<@.
    placeholder = maybe False (isAsciiLower . fst) . Text.uncons . Text.drop 1
    isView segment = case segment.tokens of
        "state" : sub : _ -> sub `elem` ["show", "pending", "resume", "dump", "requirements", "sql"]
        _ -> False

{- | Where the remedy is to go on with the run or wait for a worker: its fix
is @state next@ (D3), and only these codes' may be. A wrong child's or
reviewer's id gets it too: the refusal holds only the id given, and @next@
names the run's own. So does a review event's that no command writes yet:
a shard, a read or a finding, and a concern's raise or drop, which a
concern no hand-back left or one settled refuses; a triage's decisions are refused with
their own fix. A gap or need to close gets it only when the run has
none open; an event refused, only at a state that records none; a void,
only of the run's started line.
-}
continues :: [Text]
continues =
    [ "started_twice"
    , "not_skippable"
    , "still_open"
    , "nothing_to_extend"
    , "asked_twice"
    , "not_pending"
    , "answered_otherwise"
    , "never_asked_of"
    , "still_running"
    , "spawned_twice"
    , "unknown_child"
    , "child_over"
    , "at_work"
    , "untasked_child"
    , "awaits_user"
    , "busy"
    , "unmerged"
    , "task_merged"
    , "unsettled"
    , "unstopped"
    , "not_live"
    , "version_done"
    , "out_of_retries"
    , "out_of_successors"
    , "out_of_attempts"
    , "ended_already"
    , "reviewer_locked"
    , "unknown_reviewer"
    , "reviewer_exists"
    , "reviewer_dropped"
    , "unknown_finding"
    , "unknown_concern"
    , "concern_settled"
    , "unknown_cause"
    , "finding_id_taken"
    , "shard_id_taken"
    , "unknown_shard"
    , "mixed_shards"
    , "shard_reviewed"
    , "shard_outside_plan"
    , "owner_outside_plan"
    , "nothing_to_defer"
    , "deferred_twice"
    , "gathered_twice"
    , "gather_incomplete"
    , "not_this_round"
    , "not_at_fan"
    , "void_breaks"
    , "span_not_open"
    , "epic_exists"
    , "unknown_gap"
    , "no_open_need"
    , "outside_run_tree"
    , "no_edge"
    , "out_of_budget"
    , "strict_hatch"
    , "unready_research"
    ]

{- | The codes whose fix may be a bare view, or no command. A refused
query's fix is a query that runs; an event no run stores is found in the
run's lines, and a retier's item in its notes and artifacts, which no
refusal holds; a missing file is written by the agent.
-}
exceptions :: [Text]
exceptions =
    [ "sql_not_read_only"
    , "sql_not_one_statement"
    , "sql_error"
    , "unknown_event"
    , "file_unreadable"
    , "unknown_item"
    ]

-- | The codes whose every fix but @state next@ names the refusal's question, task or slice.
namesQid, namesTask, namesSlice :: [Text]
namesQid =
    [ "already_forwarded"
    , "not_forwarded"
    , "is_parked"
    , "may_not_rule"
    , "must_answer"
    , "no_basis"
    , "not_above"
    , "unknown_basis"
    ]
namesTask =
    [ "unknown_task"
    , "task_exists"
    , "task_cycle"
    , "task_needed"
    , "not_a_round"
    , "not_its_round"
    ]
namesSlice =
    [ "unknown_slice"
    , "slice_exists"
    , "slice_cycle"
    , "slice_needed"
    , "unstopped"
    , "version_done"
    , "out_of_retries"
    , "out_of_successors"
    , "out_of_attempts"
    , "never_sent"
    , "fix_problem_unpicked"
    , "fix_slices_overlap"
    , "too_many_fix_slices"
    , "slice_job_fixed"
    ]

-- | The code, then each fix line, as the golden lists them.
fixLines :: CommandRefusal -> [Text]
fixLines refusal = codeOf refusal : map ("  fix: " <>) (toList (fixesOf refusal))

codeOf :: CommandRefusal -> Text
codeOf = (.codeText) . refusalCode

{- | The fixes at a run past its Fuel step, where the run takes the gather's
events: a refusal's fix is told where the run is.
-}
fixesOf :: CommandRefusal -> NonEmpty Text
fixesOf = (.fixes) . explainRefusal g Lenient Balanced (runAt [fuelSet Balanced]).at

-- | The ids a refusal names: the run's, its question, task, slice and reviewer.
data Ids = Ids
    { run :: RunId
    , qid :: QId
    , task :: TaskId
    , slice :: SliceId
    , reviewer :: Slot
    }
    deriving stock (Show)

ids :: Ids
ids =
    Ids
        (runId "r7f2")
        (QId (runId "r7f2") 2)
        (TaskId "t1")
        (sliceId "s1")
        (Slot (LaneId BlockersLane) WholeDiff)

{- | Ids as the kernel mints them. A run id from a hand-edited log may hold
any text but a colon or a line break; a fix naming such a one is not quoted.
-}
genIds :: Gen Ids
genIds = do
    run <- runId . ("r" <>) <$> Gen.text (Range.linear 1 8) Gen.alphaNum
    seq' <- Gen.integral (Range.linear 0 1000)
    Ids run (QId run seq')
        <$> genTaskId
        <*> genSliceId
        <*> pure (Slot (LaneId BlockersLane) WholeDiff)

{- | Every refusal: one per constructor, then the reviewer's of the codes a
slice shares, then those with nothing open to name.
-}
samplesWith :: Ids -> [CommandRefusal]
samplesWith given =
    constructorSamples given
        <> childVariants given
        <> sourceVariants given
        <> reviewerVariants given
        <> noneOpen given
        <> hatchVariants

-- | The refusals that share a code with a constructor sample: every other hatch a strict run refuses.
hatchVariants :: [CommandRefusal]
hatchVariants = [StrictHatch hatch | hatch <- [minBound .. maxBound], hatch /= Override]

-- | The refusals that share a code with a constructor sample: a child's agent at work is @at_work@.
childVariants :: Ids -> [CommandRefusal]
childVariants given =
    [ FoldRefused
        (FanRefused (Task.WorkRefused (Work.ChildAtWork given.task given.run)))
    ]

-- | The refusals that share a code with a constructor sample: a gap's source on a seq that is no gap is @unknown_gap@.
sourceVariants :: Ids -> [CommandRefusal]
sourceVariants given = [FoldRefused (UnknownGap 5 (Gap.Sources Gap.Code) [EventRef given.run 4])]

{- | One refusal per constructor, in declaration order, but a fan-out's in
the order the golden first listed them, each new one after them. A constructor added
without a sample here goes unchecked for a distinct code: the no-@_@ case of
'refusalCode' proves only that it has one.
-}
constructorSamples :: Ids -> [CommandRefusal]
constructorSamples given =
    map FoldRefused folds
        <> [ FileUnreadable (absolutePath "/work/gone.md")
           , UnknownEvent (EventRef given.run 9)
           , OutsideRunTree
                (EventRef given.run 10)
                (runId "a1b2")
                [EventRef (runId "a1b2") 3]
           , SqlRefused SqlNotReadOnly
           , SqlRefused SqlNotOneStatement
           , SqlRefused (SqlError "no such table: nope")
           , ReReviewLeft (requirementId 2 :| [])
           , NoRequirement
           , ReviewersPastCap (Reviewer.PastCap 9 8) 1
           , UnownedCauses
                ( Cause.NoOwner (causeId 2)
                    :| [ Cause.NotPlanted
                            (causeId 4)
                            (Cause.LaneSlot BlockersLane (Planned (shardId "api")))
                       ]
                )
           , ShardOutsidePlan
           , OwnerOutsidePlan
           , StrictHatch Override
           , UnreadyResearch (Name "risk")
           , ResearchSpent 4
           , TriageRefused
                ( Log.NoLiveRequirement
                    (OnFinding (Review.findingId "1.blockers.2"))
                    (requirementId 9)
                )
           , TriageRefused
                ( Log.DuplicateNotKept
                    (OnFinding (Review.findingId "1.blockers.2"))
                    (Review.findingId "1.blockers.1")
                )
           , TriageRefused
                ( Log.NoFileAtHead
                    (OnConcern (Review.concernId "1.blockers.c1"))
                    (Review.path "src/Gone.hs")
                )
           , TriageRefused
                ( Log.PastFileEnd
                    (OnFinding (Review.findingId "1.blockers.2"))
                    (Review.path "src/Api.hs")
                    (Review.line 40)
                    (LineCount 12)
                )
           , FixSliceRefused
                ( Fold.Unsliced
                    [(slice, row "F1" :| [unmet 2]), (other, row "F2" :| [])]
                    (Requirement.NotLive (unmet 2 :| []))
                )
           , FixSliceRefused
                ( Fold.Unsliced
                    [(other, row "F1" :| [row "F2"]), (slice, row "F2" :| [])]
                    (Requirement.Overlapping (row "F2" :| []))
                )
           , FixSliceRefused
                ( Fold.Unsliced
                    [(slice, row "F1" :| [])]
                    (Requirement.Ungrouped (row "F3" :| [unmet 4]))
                )
           , FixSliceRefused
                ( Fold.Unsliced
                    [(slice, row "F1" :| []), (other, row "F2" :| [])]
                    (Requirement.TooManyGroups 2 1)
                )
           , FixSliceRefused (Fold.FixSlicesLive (slice :| [other]))
           , SliceJobFixed
                (Event.Slice slice [] (titled "Fix it") (Event.Fixes (row "F1" :| [unmet 2])))
           ]
  where
    task = given.task
    slice = given.slice
    other = sliceId "s9"
    row = Event.Row . Label
    unmet n = Event.Unmet (Keyed (requirementId n) (Version 1))
    qid = given.qid
    run = given.run
    folds =
        [ NotStarted
        , StartedTwice
        , OtherRun run
        , Barred run (AfterStop (Stop Blocked "why"))
        , Barred run NotStopped
        , Barred run AfterFinish
        , NoEdge Out (EventName (StateName "plan") (OutcomeName "done"))
        , NotSkippable "engineer/ready"
        , OutOfBudget cap 3
        , StillOpen 2
        , NothingToExtend
        , NoSingleState (StateName "nowhere")
        , AskedTwice qid
        , NotPending qid
        , AlreadyForwarded qid
        , NotForwarded qid
        , IsParked qid
        , AnsweredOtherwise qid (Chose "yes")
        , NotAllowed (Ask.MayNotRule qid Lead Design)
        , NotAllowed (Ask.MustAnswer qid Worker Fact)
        , NotAllowed (Ask.NeverAskedOf User Stuck)
        , NotAllowed (Ask.NoBasis qid)
        , NotAllowed (Ask.ConfirmedRules qid Ask.Design)
        , NotAbove qid TheUser
        , UnknownBasis qid (Hashed (Digest "00000000deadbeef"))
        , FanRefused (Task.WorkRefused (Work.ChildGraph (Work.Unknown task)))
        , FanRefused (Task.WorkRefused (Work.StillRunning task run))
        , FanRefused (Task.WorkRefused (Work.SpawnedTwice run))
        , FanRefused (Task.WorkRefused (Work.UnknownChild run [runId "c4d5"]))
        , FanRefused (Task.WorkRefused (Work.ChildOver run))
        , FanRefused (Task.WorkRefused (Work.AtWork task))
        , FanRefused (Task.WorkRefused (Work.StopUntriaged run))
        , FanRefused (Task.WorkRefused (Work.AwaitsUser run))
        , FanRefused (Task.WorkRefused (Work.Busy (task :| [])))
        , FanRefused (Task.Unmerged (task :| []))
        , FanRefused (Task.NotARound task)
        , FanRefused (Task.NotItsRound task (Url "https://github.com/o/r/pull/7"))
        , FanRefused (Task.WorkRefused (Work.ChildGraph (Work.Exists task)))
        , FanRefused (Task.TaskMerged task (Url "https://github.com/o/r/pull/7"))
        , FanRefused Task.NoTaskAdded
        , FanRefused (Task.Taken task 3)
        , FanRefused (Task.WorkRefused (Work.NotTasked run))
        , FanRefused (Task.WorkRefused (Work.ChildGraph (Work.Cycle (task :| []))))
        , FanRefused (Task.WorkRefused (Work.ChildGraph (Work.Dropped task)))
        , FanRefused
            (Task.WorkRefused (Work.ChildGraph (Work.Needed task (TaskId "t9" :| []))))
        , SliceRefused (Work.SpanGraph (Work.Unknown slice))
        , SliceRefused (Work.SpanGraph (Work.Exists slice))
        , SliceRefused (Work.SpanGraph (Work.Cycle (slice :| [])))
        , SliceRefused (Work.SpanGraph (Work.Dropped slice))
        , SliceRefused (Work.SpanGraph (Work.Needed slice (sliceId "s9" :| [])))
        , SliceRefused (Work.Unsettled (slice :| []))
        , SliceRefused (Work.Full 8)
        , SliceRefused (Work.Unstopped slice)
        , SliceRefused (Work.NotLive slice (Work.Revision 2))
        , SliceRefused (Work.VersionDone slice (Work.Revision 1))
        , SliceRefused (Work.OutOfRetries slice (Work.Revision 1))
        , SliceRefused (Work.OutOfSuccessors slice (Work.Revision 1))
        , SliceRefused (Work.OutOfAttempts slice 4)
        , SliceRefused (Work.NeverSent slice (Work.Revision 1))
        , SliceRefused (Work.EndedAlready slice (Work.Revision 1))
        , NoSlice
        , RequirementRefused (Requirement.Unknown requirement)
        , RequirementRefused (Requirement.Dropped requirement)
        , RequirementRefused (Requirement.Taken requirement)
        , ReviewerRefused (Reviewer.KeptLocked given.reviewer)
        , ReviewerRefused
            (Reviewer.SpanRefused (Work.SpanGraph (Work.Unknown given.reviewer)))
        , ReviewerRefused
            (Reviewer.SpanRefused (Work.SpanGraph (Work.Exists given.reviewer)))
        , ReviewerRefused
            (Reviewer.SpanRefused (Work.SpanGraph (Work.Dropped given.reviewer)))
        , ReviewRefused (Log.UnknownFinding (Review.findingId "1.blockers.1"))
        , ReviewRefused (Log.FindingTaken (Review.findingId "1.blockers.1"))
        , ReviewRefused (Log.ShardTaken (shardId "api"))
        , ReviewRefused (Log.UnknownShard (shardId "api"))
        , ReviewRefused Log.MixedShards
        , ReviewRefused (Log.ShardNeeded (shardId "api") (shardId "seams" :| []))
        , ReviewRefused (Log.ShardReviewed (shardId "api") (given.reviewer :| []))
        , ReviewRefused (Log.Unassigned (Review.path "src/Api.hs" :| []))
        , ReviewRefused (Log.Unmatched (Review.path "src/Gone.hs" :| []))
        , ReviewRefused
            ( Log.SeamsMissing
                (shardOf "api" ["src/Api.hs"] [] :| [shardOf "ui" ["src/Ui.hs"] []])
            )
        , ReviewRefused (Log.SeamsAfter (shardOf "seams" ["src/Wire.hs"] ["api", "ui"]))
        , ReviewRefused (Log.AfterSeams (shardOf "ui" ["src/Ui.hs"] ["api", "seams"]))
        , ReviewRefused
            (Log.SeamsTests (shardOf "seams" ["src/Wire.hs"] []) {Log.scope = Log.TestsOnly})
        , ReviewRefused
            ( Log.ShardTooLarge
                (Log.ReadShard (shardOf "api" ["src"] []))
                ( Review.path "src/F1.hs"
                    :| [Review.path ("src/F" <> Text.pack (show n) <> ".hs") | n <- [2 .. 13 :: Int]]
                )
            )
        , ReviewRefused
            ( Log.PortsMissing
                (shardOf "api" ["src/Api.hs"] []) {Log.ports = [Review.path "src/Old.hs"]}
                (Review.path "src/Old.hs" :| [])
            )
        , ReviewRefused (Log.NothingToDefer (Review.path "gen"))
        , ReviewRefused (Log.DeferredTwice (Review.path "src"))
        , ReviewRefused (Log.GatheredTwice (Log.BodyOf Log.Risk))
        , ReviewRefused (Log.GatherIncomplete (Log.DiffIndexKind :| []))
        , ReviewRefused (Log.NotThisRound (Review.findingId "2.blockers.1"))
        , ReviewRefused (Log.NotNew (Review.findingId "1.blockers.1"))
        , ReviewRefused
            ( Log.Unsettled
                ( OnFinding (Review.findingId "1.blockers.1")
                    :| [OnFinding (Review.findingId "1.G1.2"), OnConcern concern]
                )
            )
        , ReviewRefused (Log.UnknownConcern concern)
        , ReviewRefused (Log.ConcernSettled concern)
        , ReviewRefused (Log.UnknownCause (causeId 3))
        , Unjudged
            (EventName (StateName "pick") (OutcomeName "final"))
            (requirement :| [])
        , Ungroupable live (Requirement.NotLive (requirementId 9 :| []))
        , Ungroupable live (Requirement.Overlapping (requirement :| []))
        , Ungroupable live (Requirement.Ungrouped (requirement :| []))
        , Ungroupable live (Requirement.TooManyGroups 2 1)
        , GroupsOnTrivial
        , NotAtFan
        , NotVoidable 4
        , VoidBreaks 4 (BreaksAt 5 StartedTwice)
        , UnknownGap
            5
            (Gap.Moves (Gap.Close (Gap.WontFix (oneLine "it's out of scope"))))
            [EventRef run 4]
        , GapClosed (EventRef run 5) Gap.Code (Gap.WontFix (oneLine "out of scope"))
        , SpanNotOpen (SpanId 6)
        , EpicRefused (Epic.EpicExists epic)
        , EpicRefused (Epic.EpicNotOpen epic)
        , EpicRefused (Epic.EpicNotReady epic)
        , EpicRefused (Epic.UnknownEpic epic)
        , EpicRefused (Epic.EpicUnmerged epic)
        , NoActiveInstruction 7 GoalInstruction [3, 6]
        , NoOpenNeed 8 [EventRef run 2]
        , UnknownItem given.run 9
        ]
    live = [requirement, requirementId 2]
    cap = case Map.elems g.caps of
        first : _ -> first
        [] -> error "the engineer's graph has no cap"

-- | The reviewer's refusals of the codes a slice's share: the same code, its own fix.
reviewerVariants :: Ids -> [CommandRefusal]
reviewerVariants given =
    map
        (FoldRefused . ReviewerRefused . Reviewer.SpanRefused)
        [ Work.Unsettled (given.reviewer :| [])
        , Work.Full 3
        , Work.Unstopped given.reviewer
        , Work.NotLive given.reviewer (Work.Revision 2)
        , Work.VersionDone given.reviewer (Work.Revision 1)
        , Work.OutOfRetries given.reviewer (Work.Revision 1)
        , Work.OutOfSuccessors given.reviewer (Work.Revision 1)
        , Work.OutOfAttempts given.reviewer 4
        , Work.NeverSent given.reviewer (Work.Revision 1)
        , Work.EndedAlready given.reviewer (Work.Revision 1)
        ]

-- | The refusals that name what is open, with none open.
noneOpen :: Ids -> [CommandRefusal]
noneOpen given =
    [ FoldRefused
        (UnknownGap 5 (Gap.Moves (Gap.Propose (uri "https://github.com/o/r/pull/7"))) [])
    , FoldRefused (NoActiveInstruction 7 GoalInstruction [])
    , FoldRefused (NoOpenNeed 8 [])
    , OutsideRunTree (EventRef given.run 10) (runId "a1b2") []
    , FoldRefused (Ungroupable [] (Requirement.NotLive (requirement :| [])))
    ]

requirement :: Requirement.RequirementId
requirement = requirementId 1

concern :: ConcernId
concern = Review.concernId "1.blockers.c1"

epic :: EpicName
epic = epicNamed "auth"

-- | Whether @state shard add@ reads the path back as written: no @.@ or @..@ segment.
shardPathRoundTrips :: Path -> Bool
shardPathRoundTrips path = Log.shardPath (pathText path) == Just path

-- | A shard under this id, assigning these paths, after these shards.
shardOf :: Text -> [Text] -> [Text] -> Log.Shard
shardOf id' assigned after =
    Log.Shard
        (shardId id')
        (titled ("the " <> id'))
        (titled "its files change together")
        (Review.path <$> NonEmpty.fromList assigned)
        []
        []
        (map shardId after)
        Log.Whole
