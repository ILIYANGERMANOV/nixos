{- | The kinds of text a review gathers, and who reads which. Its own module
so "State.Step.ReviewRun" can name them without reaching the run layer that
"State.Review.Log" imports.
-}
module State.Review.BodyKind (
    BodyKind (..),
    bodyKindText,
    Reader (..),
    readBy,
) where

import Data.Text (Text)

{- | A source the log holds as its text, which may be empty: none was found.

The constructor order is the reading priority: a reader under a cap reads
the kinds in this order, so the first are the last cut. The log names a
kind by its text, never by its place, so the order is free to change.
-}
data BodyKind
    = PrBody
    | Risk
    | RepoRules
    | CodeContext
    | LinkedIssue
    | SimilarPrs
    | EarlierThreads
    deriving stock (Eq, Ord, Show, Enum, Bounded)

bodyKindText :: BodyKind -> Text
bodyKindText = \case
    PrBody -> "pr_body"
    LinkedIssue -> "linked_issue"
    RepoRules -> "repo_rules"
    SimilarPrs -> "similar_prs"
    EarlierThreads -> "earlier_threads"
    CodeContext -> "code_context"
    Risk -> "risk"

{- | Who reads the gathered sources: the lead at @review_plan@, which writes
the requirements and shards from them, or a reviewer, in its packet.
-}
data Reader = PlanLead | ReviewerSlot
    deriving stock (Eq, Show)

-- | The kinds this reader is shown, in reading priority.
readBy :: Reader -> [BodyKind]
readBy reader = filter (readsSource reader) [minBound .. maxBound]

-- | Whether this reader is shown this kind of source.
readsSource :: Reader -> BodyKind -> Bool
readsSource = \case
    PlanLead -> \case
        PrBody -> True
        Risk -> True
        RepoRules -> True
        CodeContext -> True
        LinkedIssue -> True
        SimilarPrs -> True
        -- Reviewers weigh the diff against these; planning does not.
        EarlierThreads -> False
    ReviewerSlot -> \case
        PrBody -> True
        Risk -> True
        RepoRules -> True
        CodeContext -> True
        LinkedIssue -> True
        -- Planning reads them; in a reviewer's packet they cost tokens and found nothing (#838).
        SimilarPrs -> False
        EarlierThreads -> True
