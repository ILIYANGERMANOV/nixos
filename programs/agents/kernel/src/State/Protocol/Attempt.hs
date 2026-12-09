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
    reportError,
) where

import Data.Bifunctor qualified as Bifunctor
import Data.Foldable (toList)
import Data.List (sortOn)
import Data.Map.Strict qualified as Map
import Data.Set (Set)
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as Text
import State.Protocol.Handback (
    Handback (..),
    handbackGaps,
    handbackWord,
    parseHandback,
    refusalText,
 )
import State.Requirement.Id (RequirementId)
import State.Review.Finding (Finding (..), FindingId, Path)
import State.Review.Handback (
    BlockError (MalformedLine),
    ReviewBlock (..),
    Section (Findings),
    parseBlock,
    renderBlockError,
 )
import State.Review.Log (DiffFile (..), RaisedIn (..), ReviewLog)
import State.Review.Log qualified as Log
import State.Review.Reviewer (Reviewer (..))
import State.Review.Slot (Placed (..), Slot (..))
import State.Run.Event (
    AgentRole,
    Event (FileReviewed, FindingRaised, RequirementJudged),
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
    }
    deriving stock (Eq, Show)

{- | The context of the slot's next settled attempt, in this review: none for
a slot the plan lacks, whose end the work graph refuses or ignores.
-}
attemptCtx :: ReviewLog -> ReviewerWork -> Slot -> Maybe AttemptCtx
attemptCtx log' work slot =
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
            }

{- | How an attempt settles: its hand-back taken, with the events its block
adds, in order, the token its end records and the finding bullets it
dropped, as written; or refused with the reason its retry reads, adding
nothing.
-}
data Settled = Accepted [Event] TokenWord [Text] | Refused NonBlank
    deriving stock (Eq, Show)

{- | The attempt a hand-back of this text settles, given why the run refuses
events, if it does, and the gaps its @Gap:@ lines log, met here by this
worker, however it settles. A token other than @READY@ is the worker's own
word and adds nothing; a @READY@, or no token, carries the block
('parseBlock'), less the bullets that read as no finding. It ends @AWAIT@,
handing over to a successor, while files the slot must read stay unread
('Log.Remaining'). Refused: a hand-back whose trailers or block do not
parse, or whose events the run refuses, so its span still ends.
-}
settleAttempt ::
    AttemptCtx ->
    GapArea ->
    AgentRole ->
    ([Event] -> Maybe Text) ->
    Text ->
    ([Event], Settled)
settleAttempt ctx here agent refusal message =
    ( either (const []) (handbackGaps here agent) (parseHandback message)
    , settle ctx refusal message
    )

-- | How the attempt settles, 'settleAttempt' less its gaps.
settle :: AttemptCtx -> ([Event] -> Maybe Text) -> Text -> Settled
settle ctx refusal message = either Refused id $ do
    parsed <- Bifunctor.first (knownNonBlank . refusalText) (parseHandback message)
    case handbackWord parsed.token of
        ReadyWord -> do
            block <-
                Bifunctor.first
                    (knownNonBlank . renderBlockError)
                    (parseBlock ctx.diffFiles ctx.listed message)
            let events = blockEvents ctx block
            maybe
                (Right (Accepted events (readWord ctx.handover block.coverage) block.dropped))
                (Left . knownNonBlank)
                (refusal events)
        other -> Right (Accepted [] other [])

{- | Why a hand-back of this text does not parse, as 'settleAttempt' reads
it: its trailers or its block, or the first finding bullet it would drop, as
no finding should drop while the reviewer can still rewrite it. None for one
that parses whole, whether or not the run takes its events: only the
attempt's end asks the run.
-}
reportError :: AttemptCtx -> Text -> Maybe NonBlank
reportError ctx message = case settle ctx (const Nothing) message of
    Refused why -> Just why
    Accepted _ _ [] -> Nothing
    Accepted _ _ (bullet : _) ->
        Just
            ( knownNonBlank
                ( renderBlockError
                    (MalformedLine Findings (Text.strip (Text.takeWhile (/= '\n') bullet)))
                )
            )

{- | The block as events: each file read, each finding under its fresh id in
its @F<k>@ order, then each requirement's verdict.
-}
blockEvents :: AttemptCtx -> ReviewBlock -> [Event]
blockEvents ctx block =
    [ FileReviewed ctx.slot.reviewer ctx.slot.shard path
    | path <- Set.toList (Set.fromList block.coverage)
    ]
        <> zipWith
            (\fid finding -> FindingRaised (ThisRound ctx.slot.shard) finding {id = fid})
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
