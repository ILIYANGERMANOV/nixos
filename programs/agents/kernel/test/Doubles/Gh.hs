{- | GitHub as scripted: what @gh pr view@ does, which the shell reads with the
real parser, and the replies to GraphQL queries.
-}
module Doubles.Gh (runGhScripted, printedPr) where

import Data.Aeson (Value, encode, object, (.=))
import Data.ByteString.Lazy qualified as LBS
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Text.Encoding (decodeUtf8)
import Effectful (Eff)
import Effectful.Dispatch.Dynamic (interpret)
import Effectful.Exception (throwIO)
import Effects.Gh (Gh (..), GhOutage (..))
import State.Protocol.Advice (
    PrRef (..),
    PrView (..),
    PullRequest (..),
    Readiness (..),
    pullRequestOf,
 )
import State.Review.Gather (GraphQl)
import State.Run.Event (Branch (..), DraftPr (..), Url (..))
import State.Step.Artifact (shaText)

{- | GitHub holding this PR view, read in a worktree on this branch, or on a
detached HEAD for 'Nothing'. A branch read on a detached HEAD fails as gh
does. A read by URL gets the PR only when it is that PR's, else gh's
not-found; a view that names no PR (a failure, a timeout) is what any read
gets. A GraphQL query gets its scripted reply; any other is an outage.
-}
runGhScripted ::
    Maybe Branch -> PrView -> [(GraphQl, Value)] -> Eff (Gh : es) a -> Eff es a
runGhScripted branch reply replies = interpret $ \_ -> \case
    GraphQlQuery query -> case lookup query replies of
        Just answer -> pure answer
        Nothing -> throwIO (GhOutage "gh api graphql: HTTP 502: Bad Gateway\n")
    PrView BranchPr -> pure $ case branch of
        Just _ -> reply
        Nothing ->
            PrViewFailed
                "could not determine current branch: failed to run git: not on any branch\n"
    PrView (PrAt url) -> pure $ case pullRequestOf reply of
        Right (Just pr) | pr.draft.url /= url -> notFound url
        _ -> reply

-- | What gh prints for a PR URL that names no PR.
notFound :: Url -> PrView
notFound (Url url) =
    PrViewFailed
        ( "GraphQL: Could not resolve to a PullRequest with the number of "
            <> Text.takeWhileEnd (/= '/') url
            <> ". (repository.pullRequest)\n"
        )

-- | What @gh pr view --json url,baseRefName,baseRefOid,headRefName,isDraft,state@ prints for this PR.
printedPr :: PullRequest -> PrView
printedPr pr =
    PrViewPrinted . decodeUtf8 . LBS.toStrict . encode $
        object
            [ "url" .= url
            , "baseRefName" .= base
            , "baseRefOid" .= shaText pr.baseOid
            , "headRefName" .= branch
            , "isDraft" .= (pr.readiness == IsDraft)
            , "state" .= prState
            ]
  where
    Url url = pr.draft.url
    Branch base = pr.draft.base
    Branch branch = pr.draft.branch
    prState :: Text
    prState = case pr.readiness of
        IsDraft -> "OPEN"
        IsReady -> "OPEN"
        IsMerged -> "MERGED"
        IsClosed -> "CLOSED"
