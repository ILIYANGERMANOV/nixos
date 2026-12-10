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
    Association (..),
    Thread (..),
    Anchor (..),
    parseGather,
    Readable (..),
    ErrorType (..),
    readableBody,
    FromPr (..),
    Earlier (..),
    fromPr,
    prKinds,
    bodyCap,
    capped,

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
) where

import Control.Applicative ((<|>))
import Control.Monad (join, when, zipWithM)
import Data.Aeson (Object, Value (String))
import Data.Aeson.Key qualified as Key
import Data.Aeson.Types (Parser, parseEither, withObject, (.:), (.:?))
import Data.ByteString qualified as ByteString
import Data.Char (isOctDigit, ord)
import Data.Containers.ListUtils (nubOrdOn)
import Data.Either (partitionEithers)
import Data.List (find, isPrefixOf, sortOn)
import Data.List.NonEmpty (NonEmpty)
import Data.List.NonEmpty qualified as NonEmpty
import Data.Map.Strict (Map)
import Data.Map.Strict qualified as Map
import Data.Maybe (catMaybes, fromMaybe, isNothing, listToMaybe, mapMaybe)
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Text.Encoding (decodeUtf8', encodeUtf8)
import Data.Text.Read (decimal)
import Data.Time (UTCTime)
import Data.Time.Format.ISO8601 (iso8601Show)
import Data.Traversable (for)
import Numeric (readOct)
import Numeric.Natural (Natural)
import State.Review.BodyKind (BodyKind (..))
import State.Review.Finding (
    Finding (..),
    FindingId,
    Location (..),
    Marker (..),
    Round,
    atLine,
    findingIdText,
    lineFrom,
    locationText,
    markerRound,
    parseMarker,
    parsePath,
    roundText,
 )
import State.Review.Log (Change (..), DiffFile (..), Source (..))
import State.Review.Render (
    Hunk (..),
    PostedBullet (..),
    parseBullets,
    parseInline,
 )
import State.Review.Skip (Filter)
import State.Show (tshow)
import State.Step.Artifact (
    PrAddress (..),
    Repo (..),
    Sha,
    knownNonBlank,
    parseRepo,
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

{- | The PR's title, body, comments, linked issues with theirs, both refs,
reviews and review threads, in one call of cost 1.
-}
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
        , "    nameWithOwner"
        , "    pullRequest(number: $number) {"
        , "      title body baseRefOid headRefOid"
        , "      " <> commentsField 100
        , "      closingIssuesReferences(first: 10) { totalCount nodes { number title body url "
            <> "repository { nameWithOwner } "
            <> commentsField 100
            <> " } }"
        , "      reviews(first: 100) { totalCount nodes { " <> commentFields <> " } }"
        , "      " <> threadsField 100 100
        , "    }"
        , "  }"
        , "}"
        ]

-- | A PR's or an issue's first comments, this many.
commentsField :: Natural -> Text
commentsField n =
    "comments(first: "
        <> tshow n
        <> ") { totalCount nodes { "
        <> commentFields
        <> " } }"

commentFields :: Text
commentFields = "viewerDidAuthor author { login } authorAssociation createdAt body"

-- | A PR's first review threads, this many, each with its first comments, this many.
threadsField :: Natural -> Natural -> Text
threadsField threads comments =
    "reviewThreads(first: "
        <> tshow threads
        <> ") { totalCount nodes { path line subjectType diffSide isResolved isOutdated "
        <> commentsField comments
        <> " } }"

{- | The PR GitHub links each commit to, one alias per commit, in one call,
with its description, comments and review threads. Each sha is a variable of
its own: no sha text is spliced into the document. ctx names at most 10
commits, so at most 10 PRs. Their pages are small: an earlier PR is context,
not the PR under review, and at 100 per page GitHub answered a heavy PR with
a 502. 10 comments, 10 threads of 5 comments: at most 700 comments in all.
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
                            <> ") { ... on Commit { associatedPullRequests(first: 1) { nodes { number title url state body "
                            <> commentsField 10
                            <> " "
                            <> threadsField 10 5
                            <> " } } } }"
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

{- | What 'gatherQuery' reads of the PR. Every body has its CRLF line ends
made LF. Each list of comments is oldest first, so a thread's first
comment is its first: 'parseGather' sorts them, whatever order GitHub gave.
-}
data GatherReply = GatherReply
    { repository :: Repo
    -- ^ The PR's repository, from GitHub's @nameWithOwner@.
    , title :: Text
    , body :: Text
    , baseOid :: Sha
    , headOid :: Sha
    , comments :: Page Comment
    , issues :: Readable (Page Issue)
    , reviews :: Page Comment
    , threads :: Page Thread
    }
    deriving stock (Eq, Show)

{- | An optional source: read, or refused by GitHub while the rest of the
reply read, with the error's type when it names one.
-}
data Readable a = Readable a | Unreadable (Maybe ErrorType)
    deriving stock (Eq, Show, Functor, Foldable, Traversable)

-- | An execution error's kind as GitHub names it, such as @FORBIDDEN@.
newtype ErrorType = ErrorType Text
    deriving stock (Eq, Show)

{- | Which optional source, if any, an execution error leaves unread. Every
error must sit at or under one of these paths, else the reply is 'Left':
an outage. An error's @path@ names the field that failed, aliases by their
alias and list items by index (GraphQL spec, September 2026, 7.1.4 and
7.1.6). One under them makes the source 'Unreadable', named by the first
error's type. Its null may have bubbled higher, past the source: the
caller's parse of @data@ still refuses that.
-}
optionalErrors :: [[Text]] -> Value -> Either String (Readable ())
optionalErrors prefixes = parseEither $ withObject "reply" $ \reply -> do
    errors <- fromMaybe [] <$> reply .:? "errors"
    types <- traverse optionalError errors
    pure
        (maybe (Readable ()) (Unreadable . NonEmpty.head) (NonEmpty.nonEmpty types))
  where
    optionalError = withObject "error" $ \e -> do
        path <- e .:? "path"
        case path of
            Just segments
                | any (\prefix -> map String prefix `isPrefixOf` segments) prefixes ->
                    errorType e
            _ -> do
                message <- e .:? "message"
                fail ("an error outside the optional sources: " <> maybe "" Text.unpack message)
    -- GitHub names the type at the top level, the spec's way is extensions.code.
    errorType e = do
        type' <- e .:? "type"
        code <- e .:? "extensions" >>= maybe (pure Nothing) (.:? "code")
        pure (ErrorType <$> (type' <|> code))

-- | A source's text, or for one GitHub would not show, an empty body with a note.
readableBody :: (a -> Text) -> Readable a -> Text
readableBody body = \case
    Readable a -> body a
    Unreadable Nothing -> "not readable"
    Unreadable (Just (ErrorType kind)) -> "not readable: " <> kind

-- | The first page of a list, and how long the whole list is.
data Page a = Page {total :: Natural, nodes :: [a]}
    deriving stock (Eq, Show)

-- | An issue the PR closes when merged, with its comments.
data Issue = Issue
    { number :: Natural
    , title :: Text
    , body :: Text
    , url :: Text
    , repository :: Repo
    -- ^ The issue's repository: a PR may close another repository's issue.
    , comments :: Page Comment
    }
    deriving stock (Eq, Show)

-- | A comment on a PR or an issue, a review's body or a comment of a thread.
data Comment = Comment
    { author :: Author
    , association :: Association
    , createdAt :: UTCTime
    , body :: Text
    }
    deriving stock (Eq, Show)

-- | The account the query ran as, or another by login.
data Author = Viewer | Login Text
    deriving stock (Eq, Show)

{- | The author's tie to the repository, GitHub's @CommentAuthorAssociation@.
A value GitHub adds later is 'UnknownAssociation': untrusted until read.
-}
data Association
    = Owner
    | Member
    | Collaborator
    | Contributor
    | FirstTimeContributor
    | FirstTimer
    | Mannequin
    | NoAssociation
    | UnknownAssociation Text
    deriving stock (Eq, Show)

{- | A comment whose text may reach a source: ours, or by the repository's
owner, a member of its organization or a collaborator. Anyone else may open
a PR or comment on one, so their text never reaches a model. Only 'trusted'
makes one.
-}
newtype Trusted = Trusted Comment

trusted :: Comment -> Maybe Trusted
trusted c = case c.author of
    Viewer -> Just (Trusted c)
    Login _ -> case c.association of
        Owner -> Just (Trusted c)
        Member -> Just (Trusted c)
        Collaborator -> Just (Trusted c)
        Contributor -> Nothing
        FirstTimeContributor -> Nothing
        FirstTimer -> Nothing
        Mannequin -> Nothing
        NoAssociation -> Nothing
        UnknownAssociation _ -> Nothing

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

{- | 'gatherQuery''s reply. A reply of another shape is a bug or an outage:
'Left'. So is an execution error anywhere but under the linked issues,
which GitHub may refuse to show while the PR reads.
-}
parseGather :: Value -> Either String GatherReply
parseGather value = do
    linked <-
        optionalErrors [["repository", "pullRequest", "closingIssuesReferences"]] value
    flip parseEither value $ withObject "reply" $ \reply -> do
        repo <- objectAt ["data", "repository"] reply
        pr <- objectAt ["pullRequest"] repo
        GatherReply
            <$> repoNamed repo
            <*> pr .: "title"
            <*> bodyOf pr
            <*> (pr .: "baseRefOid" >>= sha)
            <*> (pr .: "headRefOid" >>= sha)
            <*> commentsOf pr
            <*> for linked (\() -> pr .: "closingIssuesReferences" >>= page issue)
            <*> (pr .: "reviews" >>= page comment)
            <*> threadsOf pr
  where
    sha raw = maybe (fail ("not a commit sha: " <> Text.unpack raw)) pure (parseSha raw)
    issue = withObject "issue" $ \o ->
        Issue
            <$> o .: "number"
            <*> o .: "title"
            <*> bodyOf o
            <*> o .: "url"
            <*> (o .: "repository" >>= repoNamed)
            <*> commentsOf o
    repoNamed o = do
        raw <- o .: "nameWithOwner"
        maybe (fail ("not a repository: " <> Text.unpack raw)) pure (parseRepo raw)

commentsOf :: Object -> Parser (Page Comment)
commentsOf o = oldestFirst <$> (o .: "comments" >>= page comment)

threadsOf :: Object -> Parser (Page Thread)
threadsOf o = o .: "reviewThreads" >>= page thread
  where
    thread = withObject "thread" $ \t ->
        Thread
            <$> t .: "path"
            <*> (anchorOf <$> t .:? "subjectType" <*> t .:? "diffSide" <*> t .:? "line")
            <*> t .: "isResolved"
            <*> t .: "isOutdated"
            <*> commentsOf t

{- | Sorted in code, not trusted to GitHub's order. A stable sort: comments
stamped alike keep GitHub's order.
-}
oldestFirst :: Page Comment -> Page Comment
oldestFirst p = p {nodes = sortOn (.createdAt) p.nodes}

comment :: Value -> Parser Comment
comment = withObject "comment" $ \o -> do
    viewer <- o .: "viewerDidAuthor"
    login <- o .:? "author" >>= traverse (.: "login")
    association <- associationOf <$> o .: "authorAssociation"
    createdAt <- o .: "createdAt"
    body <- bodyOf o
    pure Comment {author = authorOf viewer login, association, createdAt, body}

associationOf :: Text -> Association
associationOf = \case
    "OWNER" -> Owner
    "MEMBER" -> Member
    "COLLABORATOR" -> Collaborator
    "CONTRIBUTOR" -> Contributor
    "FIRST_TIME_CONTRIBUTOR" -> FirstTimeContributor
    "FIRST_TIMER" -> FirstTimer
    "MANNEQUIN" -> Mannequin
    "NONE" -> NoAssociation
    other -> UnknownAssociation other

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
data FromPr = FromPr
    { sources :: [Source]
    , earlier :: [Earlier]
    , lastPosted :: Maybe Round
    -- ^ The latest round any of our markers names: none before our first review.
    }
    deriving stock (Eq, Show)

-- | A finding an earlier round posted, and the latest round that posted it.
data Earlier = Earlier {posted :: Round, finding :: Finding FindingId}
    deriving stock (Eq, Show)

{- | Ours is a comment the query's account wrote that ends in a marker: an
inline thread's first comment, or a bullet of a summary review. Each reads
back into a finding, once per id: an inline thread's text wins over the
bullets that raised it again. Its round is the latest of every marker that
posted it, so a round that only raised earlier findings again still counts.
A summary's own marker counts its round too, so a round that kept no
finding still counts. A comment that does not read back is no finding: its
text stays in the @earlier_threads@ body for the lead to read. What else
the 'trusted' authors wrote on the PR or its issues is data, in the
@pr_body@ and @linked_issue@ bodies, and never a finding. Other authors'
comments are left out of every body, and counted.
-}
fromPr :: GatherReply -> FromPr
fromPr reply =
    FromPr
        { sources =
            zipWith
                Body
                prKinds
                [ prBody reply others
                , readableBody (issuesBody reply.repository) reply.issues
                , threadsBody reply threads unread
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
        , lastPosted =
            fmap maximum . NonEmpty.nonEmpty $
                [posted | (_, (_, posted), _) <- threads]
                    <> [b.posted | b <- bullets]
                    <> [ markerRound marker
                       | Comment {author = Viewer, body} <- reply.reviews.nodes
                       , Just marker <- [parseMarker body]
                       ]
        }
  where
    threads =
        [ (thread, marker, readInline thread first)
        | thread <- reply.threads.nodes
        , Just (first, marker) <- [ourMarker thread]
        ]
    others = [thread | thread <- reply.threads.nodes, isNothing (ourMarker thread)]
    (unread, bullets) =
        partitionEithers
            ( concat
                [parseBullets body | Comment {author = Viewer, body} <- reply.reviews.nodes]
            )
    later a b = if a.posted >= b.posted then a else b
    inlineText inline bullet = Earlier (max inline.posted bullet.posted) inline.finding

-- | The kinds of a PR's own sources, in the order 'fromPr' builds them: a diff with no PR logs each empty.
prKinds :: [BodyKind]
prKinds = [PrBody, LinkedIssue, EarlierThreads]

-- | Our thread's first comment and the marker it ends in.
ourMarker :: Thread -> Maybe (Text, (FindingId, Round))
ourMarker thread = case thread.comments.nodes of
    Comment {author = Viewer, body} : _ -> case parseMarker body of
        Just (FindingMarker fid posted) -> Just (body, (fid, posted))
        Just (SummaryMarker _) -> Nothing
        Nothing -> Nothing
    Comment {author = Login _} : _ -> Nothing
    [] -> Nothing

readInline :: Thread -> Text -> Maybe (Finding FindingId)
readInline thread body = do
    path <- parsePath thread.path
    let location = case thread.anchor of
            OnLine n | Just line <- lineFrom n -> atLine path line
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
    sentence = knownNonBlank

{- | The title, the description, then the conversation as one 'timeline':
every comment, every review with a body, and every comment of each review
thread but ours, which @earlier_threads@ holds.
-}
prBody :: GatherReply -> [Thread] -> Text
prBody reply others =
    paragraphs
        ( ["# " <> reply.title]
            <> [capped reply.body | not (Text.null reply.body)]
            <> case conversation of
                [] -> []
                entries -> "## Conversation, oldest first" : entries
        )
  where
    conversation =
        timeline
            reply.comments
            [r | r <- reply.reviews.nodes, not (Text.null (Text.strip r.body))]
            others

{- | Each issue of the PR's own repository: its number, title, URL, body and
comments as a 'timeline'. Another repository's issue is left out: anyone
may write one, and @Fixes other/repo#1@ links it.
-}
issuesBody :: Repo -> Page Issue -> Text
issuesBody repository issues =
    paragraphs
        ( concatMap issuePart own
            <> unreadLine issues "linked issue" "linked issues"
            <> leftOutLine
                (length issues.nodes - length own)
                "linked issue of another repository"
                "linked issues of other repositories"
        )
  where
    own = [i | i <- issues.nodes, i.repository == repository]
    issuePart i =
        ( "## #"
            <> tshow i.number
            <> " "
            <> i.title
            <> "\n"
            <> i.url
            <> "\n\n"
            <> capped i.body
        )
            : timeline i.comments [] []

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
            <> threadMarks thread
            <> maybe ", not read as a finding" (const "") read'
        )
            : map (stampedText [] . snd) replies
                <> unreadLine thread.comments "comment" "comments"
                <> untrusted
      where
        (replies, untrusted) = keepTrusted [((), c) | c <- thread.comments.nodes]

{- | A conversation's comments, review bodies and review threads' comments
merged into one list, oldest first, each labelled with its kind, then a
line per page that left comments out and one counting the untrusted ones.
Sorted here, never trusted to GitHub's order. A stable sort: comments
stamped alike keep the order given.
-}
timeline :: Page Comment -> [Comment] -> [Thread] -> [Text]
timeline comments reviews threads =
    map
        (\(label, c) -> stampedText [label] c)
        (sortOn (\(_, Trusted c) -> c.createdAt) kept)
        <> unreadLine comments "comment" "comments"
        <> concatMap threadUnread threads
        <> untrusted
  where
    (kept, untrusted) =
        keepTrusted
            ( map ("comment",) comments.nodes
                <> map ("review",) reviews
                <> [(threadLabel t, c) | t <- threads, c <- t.comments.nodes]
            )
    threadLabel t = "thread on `" <> threadPlace t <> "`" <> threadMarks t
    threadUnread t =
        let place = " in thread `" <> threadPlace t <> "`"
         in unreadLine t.comments ("comment" <> place) ("comments" <> place)

-- | A thread's file, and its line if it sits on one.
threadPlace :: Thread -> Text
threadPlace thread = thread.path <> lineText
  where
    lineText = case thread.anchor of
        OnLine n -> ":" <> tshow n
        OnFile -> ""

threadMarks :: Thread -> Text
threadMarks thread =
    Text.concat [", resolved" | thread.resolved]
        <> Text.concat [", outdated" | thread.outdated]

{- | The comments 'trusted' lets through, each with its label, and a line
counting the ones it left out.
-}
keepTrusted :: [(label, Comment)] -> ([(label, Trusted)], [Text])
keepTrusted given =
    ( kept
    , leftOutLine
        (length given - length kept)
        "comment not by us or an owner, member or collaborator"
        "comments not by us or an owner, member or collaborator"
    )
  where
    kept = [(label, t) | (label, c) <- given, Just t <- [trusted c]]

-- | A comment by its author, stamped in ISO 8601 and followed by the labels given.
stampedText :: [Text] -> Trusted -> Text
stampedText labels (Trusted c) =
    "**"
        <> authorText
        <> "** ("
        <> Text.intercalate ", " (Text.pack (iso8601Show c.createdAt) : labels)
        <> "): "
        <> capped c.body
  where
    authorText = case c.author of
        Viewer -> "us"
        Login login -> "@" <> login

{- | The most characters one body keeps, its truncation mark included: a
long description or comment would crowd out the rest of the source.
-}
bodyCap :: Int
bodyCap = 4000

-- | A body cut to 'bodyCap', marked when cut.
capped :: Text -> Text
capped body
    | Text.length body <= bodyCap = body
    | otherwise = Text.take (bodyCap - Text.length mark) body <> mark
  where
    mark = "\n\n[truncated]"

-- | A line naming what a page left out, if anything.
unreadLine :: Page a -> Text -> Text -> [Text]
unreadLine p one many = case p.total - fromIntegral (length p.nodes) of
    0 -> []
    left ->
        [tshow left <> " more " <> (if left == 1 then one else many) <> " not read."]

-- | A line naming how many the gather left out, if any.
leftOutLine :: Int -> Text -> Text -> [Text]
leftOutLine left one many = case left of
    0 -> []
    1 -> ["1 " <> one <> " left out."]
    _ -> [tshow left <> " " <> many <> " left out."]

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

-- | An earlier PR, with what was said on it.
data SimilarPr = SimilarPr
    { number :: Natural
    , title :: Text
    , url :: Text
    , state :: Text
    , body :: Text
    , comments :: Page Comment
    , threads :: Page Thread
    }
    deriving stock (Eq, Show)

{- | 'similarPrsQuery''s reply, each commit with its PR. A commit GitHub does
not know is null and one it links to no PR has none: both have no PR. An
execution error under a commit leaves the whole source unread; one
elsewhere is 'Left'.
-}
parseSimilarPrs ::
    NonEmpty SimilarCommit ->
    Value ->
    Either String (Readable [(SimilarCommit, Maybe SimilarPr)])
parseSimilarPrs commits value = do
    readable <- optionalErrors [["repository", alias] | (alias, _) <- aliased] value
    flip parseEither value $ withObject "reply" $ \reply -> do
        repo <- objectAt ["data", "repository"] reply
        for readable $ \() -> for aliased $ \(alias, commit) -> do
            object <- repo .: Key.fromText alias
            (commit,) . join <$> traverse firstPr object
  where
    aliased = zip commitAliases (NonEmpty.toList commits)
    firstPr = withObject "commit" $ \o -> do
        prs <- o .: "associatedPullRequests" >>= (.: "nodes")
        traverse pr (listToMaybe prs)
    pr = withObject "pull request" $ \o ->
        SimilarPr
            <$> o .: "number"
            <*> o .: "title"
            <*> o .: "url"
            <*> o .: "state"
            <*> bodyOf o
            <*> commentsOf o
            <*> threadsOf o

{- | Each commit, newest first, with its PR. GitHub lists a commit's PRs
oldest first, so the PR is the first to carry the commit, usually the one
that merged it. Then each PR once, with its description and its comments
and review threads as one 'timeline': untrusted text, never a finding.
-}
similarPrsBody :: [(SimilarCommit, Maybe SimilarPr)] -> Text
similarPrsBody = \case
    [] -> ""
    commits ->
        paragraphs $
            Text.intercalate
                "\n"
                ( "Earlier commits on the changed paths, newest first, each with the first PR that carries it:\n"
                    : [commitLine c <> ": " <> maybe "no PR" prLine found | (c, found) <- commits]
                )
                : concatMap prPart (nubOrdOn (.number) (mapMaybe snd commits))
  where
    prLine pr =
        "#" <> tshow pr.number <> " " <> pr.title <> " (" <> pr.state <> ") " <> pr.url
    prPart pr =
        ("## " <> prLine pr)
            : [capped pr.body | not (Text.null pr.body)]
                <> timeline pr.comments [] pr.threads.nodes
                <> unreadLine pr.threads "review thread" "review threads"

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

{- | The files of a @ctx diff@ folder the diff index reads: each filter's
paths, one per line, under its 'filterName'.
-}
data DiffFolder = DiffFolder
    { index :: Text
    , status :: Text
    , diff :: Text
    , filtered :: Map Filter Text
    }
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
                <*> pure (find (Set.member raw . marked) [minBound .. maxBound])
                <*> pure hunks
            )
    diffLines = Text.lines folder.diff
    slice first final = take (final - first + 1) (drop (first - 1) diffLines)
    -- The first filter in order wins: ctx lists a file under each it matches.
    marked kind = Map.findWithDefault Set.empty kind byFilter
    byFilter = Set.fromList . Text.lines <$> folder.filtered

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
