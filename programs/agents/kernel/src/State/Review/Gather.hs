{- | A review's gather, its pure core: the two GitHub GraphQL queries it
sends, their replies read back, and the sources and earlier findings built
from them and from the folder @ctx diff@ writes. The shell runs the queries
and ctx; nothing here does IO.
-}
module State.Review.Gather (
    -- * Queries
    GraphQl (..),
    Variable (..),
    gatherQuery,
    similarPrsQuery,

    -- * The pull request
    GatherReply (..),
    Page (..),
    Issue (..),
    Comment (..),
    Author (..),
    Thread (..),
    Anchor (..),
    parseGather,
    FromPr (..),
    Earlier (..),
    fromPr,

    -- * Similar PRs
    SimilarCommit (..),
    parseSimilarCommits,
    SimilarPr (..),
    parseSimilarPrs,
    similarPrsBody,
    similarCommitsBody,

    -- * The diff index
    DiffFolder (..),
    diffIndex,

    -- * The agents' sources
    contextLoop,
    riskLoop,
    loopSource,
) where

import Control.Monad (join, when, zipWithM)
import Data.Aeson (Object, Value)
import Data.Aeson.Key qualified as Key
import Data.Aeson.Types (Parser, parseEither, withObject, (.:), (.:?))
import Data.ByteString qualified as ByteString
import Data.Char (isOctDigit, ord)
import Data.Either (partitionEithers)
import Data.List.NonEmpty (NonEmpty)
import Data.List.NonEmpty qualified as NonEmpty
import Data.Map.Strict qualified as Map
import Data.Maybe (catMaybes, fromMaybe, listToMaybe)
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Text.Encoding (decodeUtf8', encodeUtf8)
import Data.Text.Read (decimal)
import Data.Traversable (for)
import Numeric (readOct)
import Numeric.Natural (Natural)
import State.Category.Flow (Name)
import State.Review.Finding (
    Finding (..),
    FindingId,
    Location (..),
    Round,
    findingIdText,
    lineFrom,
    locationText,
    parseMarker,
    parsePath,
    roundText,
 )
import State.Review.Log (BodyKind (..), Change (..), DiffFile (..), Source (..))
import State.Review.Render (
    Hunk (..),
    PostedBullet (..),
    parseBullets,
    parseInline,
 )
import State.Show (tshow)
import State.Step.Artifact (
    PrAddress (..),
    Repo (..),
    Sha,
    parseNonBlank,
    parseSha,
    shaText,
 )

-- * Queries

-- | A GraphQL request: its document and its variables, by name.
data GraphQl = GraphQl {document :: Text, variables :: [(Text, Variable)]}
    deriving stock (Eq, Show)

{- | A variable's JSON type. @gh api graphql@ sends a string with @-f@, as
written, and an integer with @-F@, which also expands @{owner}@ and @\@file@
in a string: so @-F@ carries integers alone.
-}
data Variable = StringVariable Text | IntVariable Natural
    deriving stock (Eq, Show)

-- | The PR's body, linked issues, both refs, reviews and review threads, in one call of cost 1.
gatherQuery :: PrAddress -> GraphQl
gatherQuery pr =
    GraphQl
        { document = gatherDocument
        , variables = repoVariables pr.repo <> [("number", IntVariable pr.number)]
        }

{- | GitHub caps a page at 100 nodes; past it the reply's @totalCount@ says
how many were left out, and the sources name them. Linked issues stop at 10.
-}
gatherDocument :: Text
gatherDocument =
    Text.unlines
        [ "query Gather($owner: String!, $name: String!, $number: Int!) {"
        , "  repository(owner: $owner, name: $name) {"
        , "    pullRequest(number: $number) {"
        , "      body baseRefOid headRefOid"
        , "      closingIssuesReferences(first: 10) { totalCount nodes { number title body url } }"
        , "      reviews(first: 100) { totalCount nodes { " <> commentFields <> " } }"
        , "      reviewThreads(first: 100) {"
        , "        totalCount"
        , "        nodes {"
        , "          path line subjectType diffSide isResolved isOutdated"
        , "          comments(first: 100) { totalCount nodes { "
            <> commentFields
            <> " } }"
        , "        }"
        , "      }"
        , "    }"
        , "  }"
        , "}"
        ]
  where
    commentFields = "viewerDidAuthor author { login } body"

{- | The PR GitHub links each commit to, one alias per commit, in one call.
Each sha is a variable of its own: no sha text is spliced into the document.
-}
similarPrsQuery :: Repo -> NonEmpty Sha -> GraphQl
similarPrsQuery repo shas =
    GraphQl
        { document =
            Text.unlines $
                [ "query SimilarPrs($owner: String!, $name: String!, "
                    <> Text.intercalate ", " ["$" <> c <> ": GitObjectID!" | c <- aliases]
                    <> ") {"
                , "  repository(owner: $owner, name: $name) {"
                ]
                    <> [ "    "
                            <> c
                            <> ": object(oid: $"
                            <> c
                            <> ") { ... on Commit { associatedPullRequests(first: 1) { nodes { number title url state } } } }"
                       | c <- aliases
                       ]
                    <> ["  }", "}"]
        , variables =
            repoVariables repo
                <> zip aliases (map (StringVariable . shaText) (NonEmpty.toList shas))
        }
  where
    aliases = take (length shas) commitAliases

-- | @c0@, @c1@, ...: the alias of each commit, in order.
commitAliases :: [Text]
commitAliases = ["c" <> tshow i | i <- [0 :: Int ..]]

repoVariables :: Repo -> [(Text, Variable)]
repoVariables repo = [("owner", StringVariable repo.owner), ("name", StringVariable repo.name)]

-- * The pull request

-- | What 'gatherQuery' reads of the PR. Every body has its CRLF line ends made LF.
data GatherReply = GatherReply
    { body :: Text
    , baseOid :: Sha
    , headOid :: Sha
    , issues :: Page Issue
    , reviews :: Page Comment
    , threads :: Page Thread
    }
    deriving stock (Eq, Show)

-- | The first page of a list, and how long the whole list is.
data Page a = Page {total :: Natural, nodes :: [a]}
    deriving stock (Eq, Show)

-- | An issue the PR closes when merged.
data Issue = Issue {number :: Natural, title :: Text, body :: Text, url :: Text}
    deriving stock (Eq, Show)

-- | A review's body or a comment of a thread.
data Comment = Comment {author :: Author, body :: Text}
    deriving stock (Eq, Show)

-- | The account the query ran as, or another by login.
data Author = Viewer | Login Text
    deriving stock (Eq, Show)

data Thread = Thread
    { path :: Text
    , anchor :: Anchor
    , resolved :: Bool
    , outdated :: Bool
    , comments :: Page Comment
    }
    deriving stock (Eq, Show)

{- | Where a thread sits: a line of the diff's new (right) side, or else the
file. A comment on a whole file, on the old side, or on a line the diff no
longer shows (@line@ null) sits on the file.
-}
data Anchor = OnLine Natural | OnFile
    deriving stock (Eq, Show)

-- | 'gatherQuery''s reply. A reply of another shape is a bug or an outage: 'Left'.
parseGather :: Value -> Either String GatherReply
parseGather = parseEither $ withObject "reply" $ \reply -> do
    pr <- objectAt ["data", "repository", "pullRequest"] reply
    GatherReply
        <$> bodyOf pr
        <*> (pr .: "baseRefOid" >>= sha)
        <*> (pr .: "headRefOid" >>= sha)
        <*> (pr .: "closingIssuesReferences" >>= page issue)
        <*> (pr .: "reviews" >>= page comment)
        <*> (pr .: "reviewThreads" >>= page thread)
  where
    sha raw = maybe (fail ("not a commit sha: " <> Text.unpack raw)) pure (parseSha raw)
    issue = withObject "issue" $ \o ->
        Issue <$> o .: "number" <*> o .: "title" <*> bodyOf o <*> o .: "url"
    comment = withObject "comment" $ \o -> do
        viewer <- o .: "viewerDidAuthor"
        login <- o .:? "author" >>= traverse (.: "login")
        body <- bodyOf o
        pure Comment {author = authorOf viewer login, body}
    thread = withObject "thread" $ \o ->
        Thread
            <$> o .: "path"
            <*> (anchorOf <$> o .:? "subjectType" <*> o .:? "diffSide" <*> o .:? "line")
            <*> o .: "isResolved"
            <*> o .: "isOutdated"
            <*> (o .: "comments" >>= page comment)

{- | A deleted account's comments have a null author, which GitHub shows as
@ghost@.
-}
authorOf :: Bool -> Maybe Text -> Author
authorOf viewer login
    | viewer = Viewer
    | otherwise = Login (fromMaybe "ghost" login)

anchorOf :: Maybe Text -> Maybe Text -> Maybe Natural -> Anchor
anchorOf (Just "LINE") (Just "RIGHT") (Just line) = OnLine line
anchorOf _ _ _ = OnFile

page :: (Value -> Parser a) -> Value -> Parser (Page a)
page node = withObject "connection" $ \o ->
    Page <$> o .: "totalCount" <*> (o .: "nodes" >>= traverse node)

objectAt :: [Text] -> Object -> Parser Object
objectAt keys start = foldl step (pure start) keys
  where
    step parent key = parent >>= \o -> o .: Key.fromText key >>= withObject (Text.unpack key) pure

-- | A body with LF line ends: bodies edited on github.com end theirs in CRLF.
bodyOf :: Object -> Parser Text
bodyOf o = Text.replace "\r\n" "\n" <$> o .: "body"

{- | The PR's three sources, and our earlier findings: what triage decides
this round.
-}
data FromPr = FromPr {sources :: [Source], earlier :: [Earlier]}
    deriving stock (Eq, Show)

-- | A finding an earlier round posted, and the latest round that posted it.
data Earlier = Earlier {posted :: Round, finding :: Finding FindingId}
    deriving stock (Eq, Show)

{- | Ours is a comment the query's account wrote that ends in a marker: an
inline thread's first comment, or a bullet of a summary review. Each reads
back into a finding, once per id: an inline thread's text wins over the
bullets that raised it again. Its round is the latest of every marker that
posted it, so a round that only raised earlier findings again still counts.
A comment that does not read back is no finding: its text stays in the
@earlier_threads@ body for the lead to read.
-}
fromPr :: GatherReply -> FromPr
fromPr reply =
    FromPr
        { sources =
            [ Body PrBody reply.body
            , Body LinkedIssue (issuesBody reply.issues)
            , Body EarlierThreads (threadsBody reply threads unread)
            ]
        , earlier =
            Map.elems
                ( Map.unionWith
                    inlineText
                    ( Map.fromListWith
                        later
                        [(f.id, Earlier posted f) | (_, (_, posted), Just f) <- threads]
                    )
                    ( Map.fromListWith
                        later
                        [(b.id, Earlier b.posted (summaryFinding b)) | b <- bullets]
                    )
                )
        }
  where
    threads =
        [ (thread, marker, readInline thread first)
        | thread <- reply.threads.nodes
        , Comment {author = Viewer, body = first} : _ <- [thread.comments.nodes]
        , Just marker <- [parseMarker first]
        ]
    (unread, bullets) =
        partitionEithers
            ( concat
                [parseBullets body | Comment {author = Viewer, body} <- reply.reviews.nodes]
            )
    later a b = if a.posted >= b.posted then a else b
    inlineText inline bullet = Earlier (max inline.posted bullet.posted) inline.finding

readInline :: Thread -> Text -> Maybe (Finding FindingId)
readInline thread body = do
    path <- parsePath thread.path
    let location = case thread.anchor of
            OnLine n | Just line <- lineFrom n -> AtLine path line
            _ -> InFile path
    fst <$> parseInline location body

-- | A bullet shows no why nor fix: the finding points at the summary that listed it.
summaryFinding :: PostedBullet -> Finding FindingId
summaryFinding b =
    Finding
        { id = b.id
        , location = b.location
        , severity = b.severity
        , title = b.title
        , why = sentence ("Raised in round " <> roundText b.posted <> " summary.")
        , fix = sentence ("See round " <> roundText b.posted <> " summary.")
        }
  where
    sentence = fromMaybe (error "a sentence is not blank") . parseNonBlank

issuesBody :: Page Issue -> Text
issuesBody issues =
    paragraphs
        ( [ "## #" <> tshow i.number <> " " <> i.title <> "\n" <> i.url <> "\n\n" <> i.body
          | i <- issues.nodes
          ]
            <> unreadLine issues "linked issue" "linked issues"
        )

{- | Each of our threads with every reply, and the summary bullets that did
not read back. Resolved and outdated threads are marked: the lead decides
whether each still holds.
-}
threadsBody ::
    GatherReply ->
    [(Thread, (FindingId, Round), Maybe (Finding FindingId))] ->
    [Text] ->
    Text
threadsBody reply threads unread =
    paragraphs
        ( concatMap threadPart threads
            <> [ "## Summary bullets not read as findings\n\n" <> paragraphs unread
               | not (null unread)
               ]
            <> unreadLine reply.threads "review thread" "review threads"
            <> unreadLine reply.reviews "review" "reviews"
        )
  where
    threadPart (thread, (fid, posted), read') =
        ( "## "
            <> findingIdText fid
            <> " on `"
            <> maybe thread.path (locationText . (.location)) read'
            <> "`, posted in round "
            <> roundText posted
            <> Text.concat [", resolved" | thread.resolved]
            <> Text.concat [", outdated" | thread.outdated]
            <> maybe ", not read as a finding" (const "") read'
        )
            : map commentPart thread.comments.nodes
                <> unreadLine thread.comments "comment" "comments"
    commentPart c = "**" <> authorText c.author <> "**: " <> c.body
    authorText = \case
        Viewer -> "us"
        Login login -> "@" <> login

-- | A line naming what a page left out, if anything.
unreadLine :: Page a -> Text -> Text -> [Text]
unreadLine p one many = case p.total - fromIntegral (length p.nodes) of
    0 -> []
    left ->
        [tshow left <> " more " <> (if left == 1 then one else many) <> " not read."]

paragraphs :: [Text] -> Text
paragraphs = Text.intercalate "\n\n"

-- * Similar PRs

-- | A commit from ctx's @similar@ file: an earlier commit on the changed paths.
data SimilarCommit = SimilarCommit {sha :: Sha, subject :: Text}
    deriving stock (Eq, Show)

-- | ctx's @similar@ file: @<sha> <subject>@ per line, newest first.
parseSimilarCommits :: Text -> Either String [SimilarCommit]
parseSimilarCommits = traverse row . filter (not . Text.null) . Text.lines
  where
    row line = case Text.breakOn " " line of
        (raw, subject) | Just sha <- parseSha raw -> Right (SimilarCommit sha (Text.drop 1 subject))
        _ -> Left ("not a similar commit: " <> Text.unpack line)

data SimilarPr = SimilarPr {number :: Natural, title :: Text, url :: Text, state :: Text}
    deriving stock (Eq, Show)

{- | 'similarPrsQuery''s reply, each commit with its PR. A commit GitHub does
not know is null and one it links to no PR has none: both have no PR.
-}
parseSimilarPrs ::
    NonEmpty SimilarCommit ->
    Value ->
    Either String [(SimilarCommit, Maybe SimilarPr)]
parseSimilarPrs commits = parseEither $ withObject "reply" $ \reply -> do
    repo <- objectAt ["data", "repository"] reply
    for (zip commitAliases (NonEmpty.toList commits)) $ \(alias, commit) -> do
        object <- repo .: Key.fromText alias
        (commit,) . join <$> traverse firstPr object
  where
    firstPr = withObject "commit" $ \o -> do
        prs <- o .: "associatedPullRequests" >>= (.: "nodes")
        traverse pr (listToMaybe prs)
    pr = withObject "pull request" $ \o ->
        SimilarPr <$> o .: "number" <*> o .: "title" <*> o .: "url" <*> o .: "state"

{- | Each commit, newest first, with its PR. GitHub lists a commit's PRs
oldest first, so the PR is the first to carry the commit, usually the one
that merged it.
-}
similarPrsBody :: [(SimilarCommit, Maybe SimilarPr)] -> Text
similarPrsBody = \case
    [] -> ""
    commits ->
        Text.intercalate "\n" $
            "Earlier commits on the changed paths, newest first, each with the first PR that carries it:\n"
                : [commitLine c <> ": " <> prText found | (c, found) <- commits]
  where
    prText = \case
        Just pr ->
            "#" <> tshow pr.number <> " " <> pr.title <> " (" <> pr.state <> ") " <> pr.url
        Nothing -> "no PR"

-- | Each commit, newest first, with no PR looked up: a diff with no PR asks GitHub nothing.
similarCommitsBody :: [SimilarCommit] -> Text
similarCommitsBody = \case
    [] -> ""
    commits ->
        Text.intercalate "\n" $
            "Earlier commits on the changed paths, newest first:\n" : map commitLine commits

commitLine :: SimilarCommit -> Text
commitLine c = "- `" <> Text.take 7 (shaText c.sha) <> "` " <> c.subject

-- * The diff index

-- | The files of a @ctx diff@ folder the diff index reads.
data DiffFolder = DiffFolder {index :: Text, status :: Text, diff :: Text, generated :: Text}
    deriving stock (Eq, Show)

{- | The diff's files: paths from @index@ (from @--name-only -z@, so never
quoted), each change from @status@, row for row in the same order, and the
hunks from the @\@\@@ headers inside each file's range of @diff@. A folder
whose files disagree is a bug: 'Left'.

A path 'parsePath' refuses, with a space or a colon, is left out: no finding
can name it, and the reviewers still read it in the diff.
-}
diffIndex :: DiffFolder -> Either String [DiffFile]
diffIndex folder = do
    rows <- traverse indexRow (Text.lines folder.index)
    changes <- traverse changeOf (Text.lines folder.status)
    when (length rows /= length changes) $
        Left
            ( show (length rows)
                <> " index rows for "
                <> show (length changes)
                <> " status rows"
            )
    catMaybes <$> zipWithM file rows changes
  where
    file (raw, first, final) change = do
        hunks <- traverse hunkOf (filter (Text.isPrefixOf "@@ ") (slice first final))
        pure
            ( DiffFile
                <$> parsePath raw
                <*> change
                <*> pure (Set.member raw generated)
                <*> pure hunks
            )
    diffLines = Text.lines folder.diff
    slice first final = take (final - first + 1) (drop (first - 1) diffLines)
    generated = Set.fromList (Text.lines folder.generated)

-- | @<path> <first> <last>@, read from the right: the path may hold spaces.
indexRow :: Text -> Either String (Text, Int, Int)
indexRow row = case reverse (Text.splitOn " " row) of
    final : first : path@(_ : _)
        | Right (f, "") <- decimal first
        , Right (l, "") <- decimal final ->
            Right (Text.intercalate " " (reverse path), f, l)
    _ -> Left ("not an index row: " <> Text.unpack row)

{- | A @git diff --name-status@ row's change. 'Right' 'Nothing' for a rename
or copy whose source path 'parsePath' refuses.
-}
changeOf :: Text -> Either String (Maybe Change)
changeOf row = case Text.splitOn "\t" row of
    [code, _] -> case code of
        "A" -> Right (Just Added)
        "M" -> Right (Just Modified)
        "D" -> Right (Just Deleted)
        "T" -> Right (Just TypeChanged)
        _ -> unknown
    [code, from, _] -> case Text.uncons code of
        Just ('R', _) -> Right (Renamed <$> (gitPath from >>= parsePath))
        Just ('C', _) -> Right (Copied <$> (gitPath from >>= parsePath))
        _ -> unknown
    _ -> unknown
  where
    unknown = Left ("not a status row: " <> Text.unpack row)

{- | A hunk header, @\@\@ -a[,b] +c[,d] \@\@@: the new side's range from @c@,
@d@ lines long, 1 when @d@ is left out (GNU diffutils unified format).
-}
hunkOf :: Text -> Either String Hunk
hunkOf header = maybe (Left ("not a hunk header: " <> Text.unpack header)) Right $ do
    rest <- Text.stripPrefix "@@ -" header
    range <-
        Text.takeWhile (/= ' ') <$> Text.stripPrefix " +" (snd (Text.breakOn " +" rest))
    case Text.splitOn "," range of
        [start] -> Hunk <$> natural start <*> pure 1
        [start, count] -> Hunk <$> natural start <*> natural count
        _ -> Nothing
  where
    natural raw = case decimal raw of
        Right (n, "") -> Just n
        _ -> Nothing

{- | A path as git prints it under @core.quotePath@: as is, or in double
quotes with C escapes and each byte past ASCII in octal. 'Nothing' for
quoting git never writes, or bytes that are not UTF-8.
-}
gitPath :: Text -> Maybe Text
gitPath raw = case Text.stripPrefix "\"" raw >>= Text.stripSuffix "\"" of
    Nothing -> Just raw
    Just quoted ->
        bytes (Text.unpack quoted)
            >>= either (const Nothing) Just . decodeUtf8' . ByteString.pack
  where
    bytes = \case
        [] -> Just []
        '\\' : a : b : c : rest
            | all isOctDigit [a, b, c]
            , [(n, "")] <- readOct [a, b, c] ->
                (fromIntegral (n :: Int) :) <$> bytes rest
        '\\' : c : rest -> lookup c escapes >>= \e -> (fromIntegral (ord e) :) <$> bytes rest
        c : rest -> (ByteString.unpack (encodeUtf8 (Text.singleton c)) <>) <$> bytes rest
    escapes =
        [ ('a', '\a')
        , ('b', '\b')
        , ('t', '\t')
        , ('n', '\n')
        , ('v', '\v')
        , ('f', '\f')
        , ('r', '\r')
        , ('"', '"')
        , ('\\', '\\')
        ]

-- * The agents' sources

{- | The research loop of a review's gather whose researchers read the code
around the change: their hand-backs become its @code_context@.
-}
contextLoop :: Name
contextLoop = "context"

{- | The pre-mortem loop of a review's gather, its last: the skeptic's and
its researchers' hand-backs become its @risk@, and its notes end the gather.
-}
riskLoop :: Name
riskLoop = "risk"

-- | The source a loop of a review's gather writes from its researchers' hand-backs.
loopSource :: Name -> Maybe BodyKind
loopSource loop
    | loop == contextLoop = Just CodeContext
    | loop == riskLoop = Just Risk
    | otherwise = Nothing
