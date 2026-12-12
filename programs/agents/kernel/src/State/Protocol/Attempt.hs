{- | A review reviewer's attempt as its hand-back settles it: the block it
carries read into the log's events, and the token its end records. Pure:
the shell dry-runs the events on the run before it writes them, and a
refusal there fails the attempt too ('State.Run.Event.Rejected').
-}
module State.Protocol.Attempt (
    AttemptCtx (..),
    attemptCtx,
    Settled (..),
    settleAttempt,
) where

import Data.Foldable (toList)
import Data.List (sortOn)
import Data.List.NonEmpty (nonEmpty)
import Data.Map.Strict qualified as Map
import Data.Maybe (fromMaybe)
import Data.Set (Set)
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as Text
import State.Protocol.Handback (
    lineOneWord,
    messageGaps,
    parseHandback,
    proseLines,
    refusalText,
 )
import State.Requirement.Id (RequirementId)
import State.Review.Finding (Finding (..), FindingId, Path)
import State.Review.Handback (
    Concern (..),
    ReviewBlock (..),
    omission,
    parseBlock,
    renderBlockError,
 )
import State.Review.Log (DiffFile (..), Raise (..), RaisedIn (..), ReviewLog)
import State.Review.Log qualified as Log
import State.Review.Reviewer (Reviewer (..))
import State.Review.Slot (Placed (..), Slot (..))
import State.Run.Event (
    AgentRole,
    Event (FileReviewed, FindingRaised, RequirementJudged),
    SpanId,
    TokenWord (..),
 )
import State.Run.Gap (GapArea)
import State.Run.Work qualified as Work
import State.Run.Work.Reviewer (ReviewerWork)
import State.Run.Work.Reviewer qualified as Reviewer
import State.Step.Artifact (NonBlank, knownNonBlank)

-- | What settling an attempt of a slot reads besides its hand-back.
data AttemptCtx = AttemptCtx
    { slot :: Slot
    , diffFiles :: Set Path
    -- ^ The diff's files, so a path keeps or loses git's @a/@ @b/@ prefix.
    , listed :: Set RequirementId
    -- ^ The requirements the slot judges: a group's, none for a lane.
    , freshIds :: [FindingId]
    -- ^ The ids its findings take, in their local @F<k>@ order ('Log.freshFindingIds').
    , handover :: Log.Remaining
    -- ^ The files its attempts left to read, before this one ('Log.remaining').
    , by :: Maybe SpanId
    -- ^ The span of the worker whose hand-back this is: none for one piped in by hand.
    }
    deriving stock (Eq, Show)

{- | The context of the slot's next settled attempt, by the span given, in
this review: none for a slot the plan lacks, whose end the work graph
refuses or ignores.
-}
attemptCtx ::
    ReviewLog -> ReviewerWork -> Slot -> Maybe SpanId -> Maybe AttemptCtx
attemptCtx log' work slot by =
    either (const Nothing) (Just . ctxOf) (Work.known Reviewer.kind slot work)
  where
    ctxOf placed =
        AttemptCtx
            { slot
            , diffFiles = Set.fromList (map (.path) (Log.diffFiles log'))
            , listed = case placed.reviewer of
                Locked _ -> Set.empty
                Grouped _ requirements -> Set.fromList (toList requirements)
            , freshIds = Log.freshFindingIds slot.reviewer log'
            , handover = Log.remaining slot log'
            , by
            }

{- | How an attempt settles: its hand-back taken, with the events its block
adds, in order, the token its end records and what of it the kernel did not
read; or refused with the reason its retry reads, adding nothing.
-}
data Settled = Accepted [Event] TokenWord (Maybe Concern) | Refused NonBlank
    deriving stock (Eq, Show)

{- | The attempt a hand-back of this text settles, given why the run refuses
events, if it does, and the gaps its @Gap:@ lines log, met here by this
worker, however it settles. Under any token its block is taken as far as it
reads ('parseBlock'), and what does not read, a trailer among it, is its
concern; a hand-back that is not @READY@ did not finish, so a section or a
verdict it left out is none. A @READY@, or no token, ends @AWAIT@, handing
over to a successor, while files the slot must read stay unread
('Log.Remaining'); any other token is the worker's own word. Refused: a
hand-back whose events the run refuses, so its span still ends.
-}
settleAttempt ::
    AttemptCtx ->
    GapArea ->
    AgentRole ->
    ([Event] -> Maybe Text) ->
    Text ->
    ([Event], Settled)
settleAttempt ctx here agent refusal message =
    ( messageGaps here agent message
    , maybe
        ( Accepted
            events
            told
            (Concern <$> nonEmpty (trailers <> map renderBlockError unread))
        )
        (Refused . knownNonBlank)
        (refusal events)
    )
  where
    said = fromMaybe ReadyWord (lineOneWord message)
    (block, errors) =
        parseBlock ctx.diffFiles ctx.listed (Text.unlines (proseLines message))
    events = blockEvents ctx block
    (told, unread) = case said of
        ReadyWord -> (readWord ctx.handover block.coverage, errors)
        other -> (other, filter (not . omission) errors)
    trailers = either (pure . refusalText) (const []) (parseHandback message)

{- | The block as events: each file read, each finding under its fresh id in
its @F<k>@ order, raised by the attempt's span, then each requirement's verdict.
-}
blockEvents :: AttemptCtx -> ReviewBlock -> [Event]
blockEvents ctx block =
    [ FileReviewed ctx.slot.reviewer ctx.slot.shard path
    | path <- Set.toList (Set.fromList block.coverage)
    ]
        <> zipWith
            ( \fid finding -> FindingRaised (At (ThisRound ctx.slot.shard ctx.by)) finding {id = fid}
            )
            ctx.freshIds
            (sortOn (.id) block.findings)
        <> [ RequirementJudged ctx.slot rid judgement why
           | (rid, (judgement, why)) <- Map.toList block.requirements
           ]

-- | @AWAIT@ while files the slot must read stay unread after this attempt, else @READY@.
readWord :: Log.Remaining -> [Path] -> TokenWord
readWord handover covered = case handover of
    Log.NeverHandsOver -> ReadyWord
    Log.Remaining left
        | Set.null (left `Set.difference` Set.fromList covered) -> ReadyWord
        | otherwise -> AwaitWord
