{- | The kinds of text a review gathers for its reviewers. Its own module so
"State.Step.ReviewRun" can name them without reaching the run layer that
"State.Review.Log" imports.
-}
module State.Review.BodyKind (
    BodyKind (..),
    bodyKindText,
) where

import Data.Text (Text)

-- | A source the log holds as its text, which may be empty: none was found.
data BodyKind
    = PrBody
    | LinkedIssue
    | RepoRules
    | SimilarPrs
    | EarlierThreads
    | CodeContext
    | Risk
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
