-- | Each refusal's code: one per constructor, stable, never @other@.
module State.Cli.CodeSpec (spec) where

import Data.Char (isAsciiLower)
import Data.List (nub)
import Data.List.NonEmpty (NonEmpty (..))
import Data.Map.Strict qualified as Map
import Data.Text qualified as Text
import State.Category.Graph (Node (..), OpenGraph (..))
import State.Category.Step (EventName (..), OutcomeName (..))
import State.Cli.Command (CommandRefusal (..), refusalCode)
import State.Cli.Query (SqlRefusal (..))
import State.Golden (golden)
import State.Requirement qualified as Requirement
import State.Review.Reviewer (Lane (BlockersLane), ReviewerId (LaneId))
import State.Role (Rung (..))
import State.Run.Ask (Above (..), Kind (..), QId (..), Reply (..))
import State.Run.Ask qualified as Ask
import State.Run.Epic qualified as Epic
import State.Run.Event (
    RefusalCode (..),
    RunId,
    SliceId,
    SpanId (..),
    StateName (..),
    Stop (..),
    StopReason (..),
    TaskId (..),
    TaskNo (..),
 )
import State.Run.EventGen (
    absolutePath,
    epicNamed,
    oneLine,
    requirementId,
    runId,
    sliceId,
 )
import State.Run.Feedback qualified as Feedback
import State.Run.Fold (Refusal (..))
import State.Run.Gap qualified as Gap
import State.Run.Id (Digest (..), EventId (..), EventRef (..))
import State.Run.RunGen (g)
import State.Run.Work qualified as Work
import State.Run.Work.Reviewer qualified as Reviewer
import State.Run.Work.Task qualified as Task
import State.Step.Artifact (EpicName, Url (..))
import Test.Hspec (Spec, describe, it, shouldBe, shouldSatisfy)

spec :: Spec
spec = describe "refusalCode" $ do
    it "names each refusal constructor by its code" $
        golden
            "refusal-codes.txt"
            (Text.unlines (map ((.codeText) . refusalCode) samples))

    it "gives no two constructors the same code" $
        let codes = map refusalCode samples in nub codes `shouldBe` codes

    it "never names a refusal other" $
        map refusalCode samples `shouldSatisfy` notElem (RefusalCode "other")

    it "spells every code in snake_case" $
        map ((.codeText) . refusalCode) samples
            `shouldSatisfy` all (Text.all (\c -> isAsciiLower c || c == '_'))

    it "gives a wrapped refusal its inner code" $
        map
            refusalCode
            [ FoldRefused (NotAllowed (Ask.NoBasis qid))
            , FoldRefused (FanRefused (Task.WorkRefused (Work.AtWork task)))
            ]
            `shouldBe` [RefusalCode "no_basis", RefusalCode "at_work"]

    it "names a void that breaks the log void_breaks, whatever it breaks" $
        refusalCode
            ( FoldRefused
                ( VoidBreaks
                    3
                    (FanRefused (Task.WorkRefused (Work.ChildGraph (Work.Unknown task))))
                )
            )
            `shouldBe` RefusalCode "void_breaks"

{- | One refusal per constructor, in declaration order, but a fan-out's in
the order the golden first listed them, each new one after them. A constructor added
without a sample here goes unchecked for a distinct code: the no-@_@ case of
'refusalCode' proves only that it has one.
-}
samples :: [CommandRefusal]
samples =
    map FoldRefused folds
        <> [ FileUnreadable (absolutePath "/work/gone.md")
           , UnknownEvent (EventRef run 9)
           , OutsideRunTree (EventRef run 10) (runId "a1b2")
           , SqlRefused SqlNotReadOnly
           , SqlRefused SqlNotOneStatement
           , SqlRefused (SqlError "no such table: nope")
           , ReReviewLeft (requirementId 2 :| [])
           ]
  where
    folds =
        [ NotStarted
        , StartedTwice
        , OtherRun run
        , AfterStop (Stop Blocked "why")
        , NoEdge Out (EventName (StateName "plan") (OutcomeName "done"))
        , NotSkippable "engineer/ready"
        , OutOfBudget cap 3
        , StillOpen 2
        , NothingToExtend
        , TargetOffFuel
        , NoSingleState (StateName "nowhere")
        , AskedTwice qid
        , NotPending qid
        , AlreadyForwarded qid
        , NotForwarded qid
        , IsParked qid
        , AnsweredOtherwise qid (Chose "yes")
        , NotAllowed (Ask.MayNotRule Lead Design)
        , NotAllowed (Ask.MustAnswer Worker Fact)
        , NotAllowed (Ask.NeverAskedOf User Stuck)
        , NotAllowed (Ask.NoBasis qid)
        , NotAbove TheUser
        , UnknownBasis qid (Hashed (Digest "00000000deadbeef"))
        , FanRefused (Task.WorkRefused (Work.ChildGraph (Work.Unknown task)))
        , FanRefused (Task.WorkRefused (Work.StillRunning task run))
        , FanRefused (Task.WorkRefused (Work.SpawnedTwice run))
        , FanRefused (Task.WorkRefused (Work.UnknownChild run))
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
        , FanRefused (Task.WorkRefused (Work.ChildGraph (Work.Cycle (task :| []))))
        , FanRefused (Task.WorkRefused (Work.ChildGraph (Work.Dropped task)))
        , FanRefused (Task.WorkRefused (Work.ChildGraph (Work.Needed task (task :| []))))
        , SliceRefused (Work.SpanGraph (Work.Unknown slice))
        , SliceRefused (Work.SpanGraph (Work.Exists slice))
        , SliceRefused (Work.SpanGraph (Work.Cycle (slice :| [])))
        , SliceRefused (Work.SpanGraph (Work.Dropped slice))
        , SliceRefused (Work.SpanGraph (Work.Needed slice (slice :| [])))
        , SliceRefused (Work.Unsettled (slice :| []))
        , SliceRefused (Work.Full 8)
        , SliceRefused (Work.Unstopped slice)
        , SliceRefused (Work.NotLive slice (Work.Revision 2))
        , SliceRefused (Work.VersionDone slice (Work.Revision 1))
        , SliceRefused (Work.OutOfRetries slice (Work.Revision 1))
        , SliceRefused (Work.OutOfSuccessors slice (Work.Revision 1))
        , SliceRefused (Work.NeverSent slice (Work.Revision 1))
        , NoSlice
        , RequirementRefused (Requirement.Unknown requirement)
        , RequirementRefused (Requirement.Dropped requirement)
        , RequirementRefused (Requirement.Taken requirement)
        , ReviewerRefused (Reviewer.KeptLocked reviewer)
        , ReviewerRefused (Reviewer.SpanRefused (Work.SpanGraph (Work.Unknown reviewer)))
        , ReviewerRefused (Reviewer.SpanRefused (Work.SpanGraph (Work.Exists reviewer)))
        , ReviewerRefused (Reviewer.SpanRefused (Work.SpanGraph (Work.Dropped reviewer)))
        , Unjudged (requirement :| [])
        , Ungroupable (Requirement.NotLive (requirement :| []))
        , Ungroupable (Requirement.Overlapping (requirement :| []))
        , Ungroupable (Requirement.Ungrouped (requirement :| []))
        , Ungroupable (Requirement.TooManyGroups 2 1)
        , FeedbackRefused Feedback.NotEngineer
        , FeedbackRefused Feedback.BeforeImplement
        , FeedbackRefused Feedback.AtAwait
        , FeedbackRefused (Feedback.UsedUp 5)
        , SweptAlone
        , NotAtFan
        , NotVoidable 4
        , VoidBreaks 4 NotStarted
        , NoFocus
        , NotInFocus (TaskNo 1)
        , NotSuspended (TaskNo 1)
        , FocusRecorded (TaskNo 1)
        , UnknownGap 5
        , GapClosed 5 (Gap.WontFix (oneLine "out of scope"))
        , SpanNotOpen (SpanId 6)
        , EpicRefused (Epic.EpicExists epic)
        , EpicRefused (Epic.EpicNotOpen epic)
        , EpicRefused (Epic.EpicNotReady epic)
        , EpicRefused (Epic.UnknownEpic epic)
        , NoActiveInstruction 7
        , NoOpenNeed 8
        ]
    cap = case Map.elems g.caps of
        first : _ -> first
        [] -> error "the engineer's graph has no cap"

run :: RunId
run = runId "r7f2"

qid :: QId
qid = QId run 2

task :: TaskId
task = TaskId "t1"

requirement :: Requirement.RequirementId
requirement = requirementId 1

reviewer :: ReviewerId
reviewer = LaneId BlockersLane

slice :: SliceId
slice = sliceId "s1"

epic :: EpicName
epic = epicNamed "auth"
