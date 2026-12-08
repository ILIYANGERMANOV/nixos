{- | GitHub, read with the @gh@ on PATH in the current directory, under a
timeout. The run's PR: the branch's, or the one a URL names; the effect
hands back what @gh@ did, unread, and
'State.Protocol.Advice.pullRequestOf' reads it. And a GraphQL query's
reply, which a review cannot do without: a failure throws 'GhOutage'.
-}
module Effects.Gh (
    Gh (..),
    GhOutage (..),
    prView,
    graphql,
    runGhIO,
) where

import Control.Exception (Exception)
import Data.Aeson (Value, eitherDecodeStrictText)
import Data.Text (Text)
import Data.Text qualified as Text
import Effectful (
    Dispatch (Dynamic),
    DispatchOf,
    Eff,
    Effect,
    IOE,
    liftIO,
    (:>),
 )
import Effectful.Dispatch.Dynamic (interpret, send)
import Effectful.Exception (throwIO)
import State.Protocol.Advice (PrRef (..), PrView (..), prViewFields)
import State.Review.Gather (GraphQl (..), Variable (..))
import State.Step.Artifact (urlText)
import System.Exit (ExitCode (..))
import System.Process (readProcessWithExitCode)
import System.Timeout (timeout)

data Gh :: Effect where
    PrView :: PrRef -> Gh m PrView
    GraphQlQuery :: GraphQl -> Gh m Value

type instance DispatchOf Gh = Dynamic

-- | Why a GraphQL query got no reply: gh's stderr, a timeout, or a reply that is no JSON.
newtype GhOutage = GhOutage Text
    deriving stock (Show)

instance Exception GhOutage

-- | What @gh pr view@ did for this PR.
prView :: (Gh :> es) => PrRef -> Eff es PrView
prView = send . PrView

{- | The reply of @gh api graphql@, or 'GhOutage' thrown. A reply with
@errors@ is one: gh exits 1 on it.
-}
graphql :: (Gh :> es) => GraphQl -> Eff es Value
graphql = send . GraphQlQuery

runGhIO :: (IOE :> es) => Eff (Gh : es) a -> Eff es a
runGhIO = interpret $ \_ -> \case
    PrView ref ->
        liftIO
            (timeout (seconds * 1000000) (readProcessWithExitCode "gh" (prViewArgs ref) ""))
            >>= \case
                Nothing -> pure (PrViewTimedOut seconds)
                Just (ExitSuccess, out, _) -> pure (PrViewPrinted (Text.pack out))
                Just (ExitFailure _, _, err) -> pure (PrViewFailed (Text.pack err))
    GraphQlQuery query ->
        liftIO
            ( timeout
                (seconds * 1000000)
                (readProcessWithExitCode "gh" (graphqlArgs query) "")
            )
            >>= \case
                Nothing ->
                    throwIO
                        (GhOutage ("gh api graphql: no reply in " <> Text.pack (show seconds) <> " s"))
                Just (ExitSuccess, out, _) ->
                    either
                        ( throwIO
                            . GhOutage
                            . ("gh api graphql: a reply that is no JSON: " <>)
                            . Text.pack
                        )
                        pure
                        (eitherDecodeStrictText (Text.pack out))
                Just (ExitFailure _, _, err) -> throwIO (GhOutage ("gh api graphql: " <> Text.pack err))

prViewArgs :: PrRef -> [String]
prViewArgs ref = ["pr", "view"] <> which <> ["--json", Text.unpack prViewFields]
  where
    which = case ref of
        BranchPr -> []
        PrAt url -> [Text.unpack (urlText url)]

-- | Each variable with the flag 'Variable' names for its type.
graphqlArgs :: GraphQl -> [String]
graphqlArgs query =
    ["api", "graphql", "-f", "query=" <> Text.unpack query.document]
        <> concatMap variable query.variables
  where
    variable (name, value) = case value of
        StringVariable text -> ["-f", Text.unpack (name <> "=" <> text)]
        IntVariable n -> ["-F", Text.unpack name <> "=" <> show n]

-- | How long a @gh@ call may take: @gh pr view@ then goes on without GitHub, a query throws.
seconds :: Int
seconds = 10
