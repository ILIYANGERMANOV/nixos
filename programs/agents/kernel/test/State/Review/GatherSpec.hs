-- | Gather's pure core: the queries it sends, the replies it reads, and the sources and earlier findings it builds.
module State.Review.GatherSpec (spec) where

import Control.Monad (when)
import Data.Aeson (Value (Null), object, (.=))
import Data.Aeson.Types (Pair)
import Data.Either (isLeft)
import Data.List.NonEmpty (NonEmpty (..))
import Data.Maybe (fromMaybe, isJust)
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Time (UTCTime (..), addUTCTime, fromGregorian)
import Data.Traversable (for)
import Hedgehog (Gen, forAll, (===))
import Hedgehog qualified
import Hedgehog.Gen qualified as Gen
import Hedgehog.Range qualified as Range
import State.Review.Finding (
    Finding (..),
    FindingId,
    Location (..),
    Path,
    Severity (..),
    pathText,
    roundNumber,
 )
import State.Review.FindingGen (genPath)
import State.Review.Fixtures (findingId, line, path, text)
import State.Review.Gather (
    Anchor (..),
    DiffFolder (..),
    Earlier (..),
    FromPr (..),
    GatherReply (..),
    GraphQl (..),
    Page (..),
    SimilarCommit (..),
    Thread (..),
    Variable (..),
    bodyCap,
    capped,
    diffIndex,
    fromPr,
    gatherQuery,
    parseGather,
    parseSimilarCommits,
    parseSimilarPrs,
    similarPrsBody,
    similarPrsQuery,
 )
import State.Review.Log (BodyKind (..), Change (..), DiffFile (..), Source (..))
import State.Review.Render (Hunk (..))
import State.Show (tshow)
import State.Step.Artifact (
    PrAddress (..),
    Repo (..),
    Sha,
    Url (..),
    parseSha,
    prAddress,
 )
import Test.Hspec (Spec, describe, it, shouldBe, shouldSatisfy)
import Test.Hspec.Hedgehog (hedgehog)

spec :: Spec
spec = describe "State.Review.Gather" $ do
    describe "queries" $ do
        it "reads the repository and number a PR URL names" $ do
            prAddress (Url "https://github.com/acme/api/pull/42")
                `shouldBe` Just (PrAddress (Repo "acme" "api") 42)
            prAddress (Url "https://github.com/acme/api/issues/42") `shouldBe` Nothing

        it "sends owner and name as strings and the number as an integer" $
            (gatherQuery (PrAddress (Repo "acme" "api") 42)).variables
                `shouldBe` [ ("owner", StringVariable "acme")
                           , ("name", StringVariable "api")
                           , ("number", IntVariable 42)
                           ]

        it "asks for each similar commit under an alias of its own" $ do
            let query = similarPrsQuery (Repo "acme" "api") (shaA :| [shaB])
            drop 2 query.variables
                `shouldBe` [("c0", StringVariable hexA), ("c1", StringVariable hexB)]
            query.document `shouldSatisfy` Text.isInfixOf "c1: object(oid: $c1)"

    describe "the pull request" $ do
        it "reads the body with its CRLF line ends made LF" $
            (.body) <$> parseGather (reply [] [])
                `shouldBe` Right "Adds a limiter.\nIt counts requests."

        it "reads a thread on a whole file, an old line or a moved line as on the file" $ do
            let anchors =
                    [ thread' ["subjectType" .= ("FILE" :: Text)] []
                    , thread' ["diffSide" .= ("LEFT" :: Text)] []
                    , thread' ["line" .= Nothing @Int] []
                    , thread []
                    ]
            map (.anchor) . (.nodes) . (.threads) <$> parseGather (reply [] anchors)
                `shouldBe` Right [OnFile, OnFile, OnFile, OnLine 42]

        it "refuses a reply without the pull request" $
            parseGather
                ( object
                    ["data" .= object ["repository" .= object ["pullRequest" .= Nothing @Int]]]
                )
                `shouldSatisfy` isLeft

        it "gives the PR body and linked issues as sources" $
            fmap (take 2 . (.sources)) (fromPr <$> parseGather (reply [] []))
                `shouldBe` Right
                    [ Body PrBody "Adds a limiter.\nIt counts requests."
                    , Body
                        LinkedIssue
                        "## #7 Rate limit the API\nhttps://github.com/acme/api/issues/7\n\nClients flood us."
                    ]

        it
            "gives the description, then every comment, review and thread but ours, each by its author and time"
            $ prBodyOf
                [ "comments"
                    .= connection
                        2
                        [theirs "Why not Redis?", comment True "github-actions" 61 "Memory is enough."]
                ]
                [theirs "Looks fine.", ours ""]
                [thread [theirs "Rename it."], thread [ours inlineResets]]
                `shouldBe` Text.intercalate
                    "\n\n"
                    [ "Adds a limiter.\nIt counts requests."
                    , "## Comments"
                    , "**@alice** (2026-01-02T03:04:05Z): Why not Redis?"
                    , "**us** (2026-01-02T03:05:06Z): Memory is enough."
                    , "## Reviews"
                    , "**@alice** (2026-01-02T03:04:05Z): Looks fine."
                    , "## Review threads"
                    , "**Review thread on `src/limiter.ts:42`**"
                    , "**@alice** (2026-01-02T03:04:05Z): Rename it."
                    ]

        it "lists each kind oldest first, whatever order GitHub gave" $
            prBodyOf
                [ "comments"
                    .= connection
                        2
                        [comment False "alice" 60 "Second.", comment False "bob" 0 "First."]
                ]
                [comment False "alice" 60 "Approved.", comment False "bob" 0 "Changes needed."]
                [ thread [comment False "bob" 90 "Later thread."]
                , thread [comment False "bob" 50 "Fixed?", comment False "alice" 10 "Rename it."]
                ]
                `shouldSatisfy` ( `inOrder`
                                    [ "First."
                                    , "Second."
                                    , "Changes needed."
                                    , "Approved."
                                    , "Rename it."
                                    , "Fixed?"
                                    , "Later thread."
                                    ]
                                )

        it "keeps each kind oldest first in the PR body, for any order GitHub gives" $
            hedgehog $ do
                conversation <- forAll genConversation
                given <- forAll (shuffled conversation)
                let body =
                        prBodyOf
                            [ "comments"
                                .= connection
                                    (length given.comments)
                                    (stampedComments given.comments)
                            ]
                            (stampedComments given.reviews)
                            (map (thread . stampedComments) given.threads)
                Hedgehog.annotate (Text.unpack body)
                Hedgehog.assert
                    ( body
                        `inOrder` map
                            snd
                            ( conversation.comments
                                <> conversation.reviews
                                <> concat conversation.threads
                            )
                    )

        it "keeps a linked issue's comments oldest first, for any order GitHub gives" $
            hedgehog $ do
                conversation <- forAll genConversation
                given <- forAll (shuffled conversation)
                let body = case (.sources) . fromPr
                        <$> parseGather
                            ( reply'
                                [ "closingIssuesReferences"
                                    .= connection 1 [issue (stampedComments given.comments)]
                                ]
                                []
                                []
                            ) of
                        Right (_ : Body LinkedIssue issueBody : _) -> issueBody
                        other -> Text.pack (show other)
                Hedgehog.annotate (Text.unpack body)
                Hedgehog.assert (body `inOrder` map snd conversation.comments)

        it "names the comments a page left out" $
            prBodyOf ["comments" .= connection 101 [theirs "First."]] [] []
                `shouldSatisfy` Text.isInfixOf "100 more comments not read."

        it "cuts a long comment to the cap and marks it" $ do
            let long =
                    prBodyOf ["comments" .= connection 1 [theirs (Text.replicate 5000 "x")]] [] []
            long `shouldSatisfy` Text.isSuffixOf "[truncated]"
            long `shouldSatisfy` (not . Text.isInfixOf (Text.replicate bodyCap "x"))

        it "gives each linked issue with its comments" $
            fmap
                (take 1 . drop 1 . (.sources))
                ( fromPr
                    <$> parseGather
                        ( reply'
                            ["closingIssuesReferences" .= connection 1 [issue [theirs "Me too."]]]
                            []
                            []
                        )
                )
                `shouldBe` Right
                    [ Body
                        LinkedIssue
                        "## #7 Rate limit the API\nhttps://github.com/acme/api/issues/7\n\nClients flood us.\n\n**@alice** (2026-01-02T03:04:05Z): Me too."
                    ]

    describe "the cap" $
        it "never lets a body past the cap, and leaves a short one as it is" $
            hedgehog $ do
                size <-
                    forAll
                        ( Gen.choice
                            [ Gen.int (Range.constant (bodyCap - 20) (bodyCap + 20))
                            , Gen.int (Range.linear 0 (2 * bodyCap))
                            ]
                        )
                body <- forAll (Gen.text (Range.singleton size) Gen.unicode)
                Hedgehog.assert (Text.length (capped body) <= bodyCap)
                when (Text.length body <= bodyCap) (capped body === body)

    describe "earlier findings" $ do
        it "reads our inline thread back into its finding at the thread's line" $
            earlierOf [] [thread [ours inlineResets]] `shouldBe` [resets]

        it "reads our inline thread whose reply GitHub listed before it" $
            earlierOf [] [thread [comment False "alice" 60 "Why?", ours inlineResets]]
                `shouldBe` [resets]

        it "reads our inline thread whose body has CRLF line ends" $
            earlierOf [] [thread [ours (Text.replace "\n" "\r\n" inlineResets)]]
                `shouldBe` [resets]

        it "reads an escaped title back as the reviewer wrote it" $
            earlierOf
                []
                [ thread
                    [ ours
                        ( Text.replace
                            "**The limit resets.**"
                            "**Ends &lt;/details> --&gt;**"
                            inlineResets
                        )
                    ]
                ]
                `shouldBe` [resets {title = text "Ends </details> -->"}]

        it "reads a summary bullet into a finding that points at its summary" $
            earlierOf [ours summaryWithTestGap] []
                `shouldBe` [ Finding
                                { id = findingId "1.tests.1"
                                , location = InFile (path "src/api.test.ts")
                                , severity = Minor
                                , title = text "No test covers the 429 reply."
                                , why = text "Raised in round 1 summary."
                                , fix = text "See round 1 summary."
                                }
                           ]

        it "keeps the inline finding over its bullet raised again" $
            earlierOf [ours raisedAgain] [thread [ours inlineResets]] `shouldBe` [resets]

        it "carries the round its marker says posted it" $ do
            postedRounds [] [thread [ours inlineResets]] `shouldBe` [1]
            postedRounds [ours summaryWithTestGap] [] `shouldBe` [1]

        it "carries the latest round that posted it, over the inline thread's" $
            postedRounds [ours raisedAgain] [thread [ours inlineResets]] `shouldBe` [2]

        it "carries the latest round among threads with one id, in either order" $ do
            let again = Text.replace "round:1" "round:3" inlineResets
            postedRounds [] [thread [ours inlineResets], thread [ours again]] `shouldBe` [3]
            postedRounds [] [thread [ours again], thread [ours inlineResets]] `shouldBe` [3]

        it "strips Raised again from a bullet alone" $
            map (.title) (earlierOf [ours raisedAgain] [])
                `shouldBe` [text "The limit resets."]

        it "takes no comment of another author, nor one of ours without a marker" $
            earlierOf
                [theirs summaryWithTestGap, ours "LGTM"]
                [thread [theirs inlineResets], thread [ours "A note.", ours inlineResets]]
                `shouldBe` []

        it "never takes another author's comment, review or thread as a finding" $ hedgehog $ do
            login <- forAll (Gen.text (Range.linear 1 12) Gen.alphaNum)
            body <-
                forAll
                    ( Gen.choice
                        [ Gen.element [inlineResets, summaryWithTestGap, raisedAgain]
                        , Gen.text (Range.linear 0 200) Gen.unicode
                        ]
                    )
            let others = comment False login 0 body
            earlierOf [others] [thread [others, ours inlineResets]] === []

        it "keeps a resolved, outdated thread as a finding and marks it" $ do
            let resolved = thread' ["isResolved" .= True, "isOutdated" .= True] [ours inlineResets]
            earlierOf [] [resolved] `shouldBe` [resets]
            threadsText [] [resolved] `shouldSatisfy` Text.isInfixOf ", resolved, outdated"

        it "degrades a comment that does not read back to its text, with its replies" $ do
            let garbled = Text.replace "**Fix:** " "" inlineResets
                comments = [ours garbled, theirs "It does not reset: see the store."]
            earlierOf [] [thread comments] `shouldBe` []
            threadsText [] [thread comments]
                `shouldSatisfy` \body ->
                    all
                        (`Text.isInfixOf` body)
                        [ "not read as a finding"
                        , "Keep the counter in Redis."
                        , "**@alice** (2026-01-02T03:04:05Z): It does not reset"
                        ]

        it "names the threads a page left out" $
            threadsText [] []
                `shouldSatisfy` Text.isInfixOf "3 more review threads not read."

    describe "similar PRs" $ do
        it "reads each commit of ctx's similar file" $
            parseSimilarCommits (hexA <> " Add a limiter (#12)\n")
                `shouldBe` Right [SimilarCommit shaA "Add a limiter (#12)"]

        it "gives a commit GitHub does not know, or one with no PR, no PR" $ do
            let commits =
                    SimilarCommit shaA "Add a limiter"
                        :| [SimilarCommit shaB "Fix it", SimilarCommit shaA "Again"]
            map (isJust . snd)
                <$> parseSimilarPrs
                    commits
                    (similarAnswer [withPrs [similarPr], Null, withPrs []])
                `shouldBe` Right [True, False, False]

        it "writes each commit with its PR, and nothing when there is none" $ do
            similarPrsBody [] `shouldBe` ""
            similarPrsBody [(SimilarCommit shaA "Fix it", Nothing)]
                `shouldSatisfy` Text.isInfixOf "- `aaaaaaa` Fix it: no PR"

        it "writes each PR once, with its description, comments and review threads" $
            similarPrsBody
                <$> parseSimilarPrs
                    (SimilarCommit shaA "Add a limiter" :| [SimilarCommit shaB "Fix the limiter"])
                    (similarAnswer [withPrs [similarPr], withPrs [similarPr]])
                `shouldBe` Right
                    ( Text.intercalate
                        "\n\n"
                        [ "Earlier commits on the changed paths, newest first, each with the first PR that carries it:\n\n- `aaaaaaa` Add a limiter: #12 Add a limiter (MERGED) https://github.com/acme/api/pull/12\n- `bbbbbbb` Fix the limiter: #12 Add a limiter (MERGED) https://github.com/acme/api/pull/12"
                        , "## #12 Add a limiter (MERGED) https://github.com/acme/api/pull/12"
                        , "Counts in memory."
                        , "**@alice** (2026-01-02T03:04:05Z): Ship it."
                        , "**Review thread on `src/limiter.ts:42`**, resolved"
                        , "**@alice** (2026-01-02T03:04:05Z): Why a map?"
                        , "**us** (2026-01-02T03:04:05Z): It is small."
                        ]
                    )

        it
            "keeps a similar PR's comments and threads oldest first, for any order GitHub gives"
            $ hedgehog
            $ do
                conversation <- forAll genConversation
                given <- forAll (shuffled conversation)
                let body =
                        either Text.pack similarPrsBody $
                            parseSimilarPrs
                                (SimilarCommit shaA "Add a limiter" :| [])
                                ( similarAnswer
                                    [ withPrs
                                        [ similarPrWith
                                            (stampedComments given.comments)
                                            (map (thread . stampedComments) given.threads)
                                        ]
                                    ]
                                )
                Hedgehog.annotate (Text.unpack body)
                Hedgehog.assert
                    ( body
                        `inOrder` map snd (conversation.comments <> concat conversation.threads)
                    )

    describe "the diff index" $ do
        it "reads each file's change, generated mark and hunks" $
            diffIndex folder
                `shouldBe` Right
                    [ DiffFile (path "src/limiter.ts") Modified False [Hunk 1 2, Hunk 40 0]
                    , DiffFile (path "src/new.ts") (Renamed (path "src/ölder.ts")) False []
                    , DiffFile (path "gen/api.ts") Added True [Hunk 1 1]
                    ]

        it "leaves out a path a finding cannot name" $
            diffIndex
                ( DiffFolder
                    "a b.txt 1 3\n"
                    "A\ta b.txt\n"
                    "diff --git a/a b.txt b/a b.txt\n+++ b/a b.txt\n@@ -0,0 +1 @@\n"
                    ""
                )
                `shouldBe` Right []

        it "refuses a folder whose index and status disagree" $
            diffIndex folder {status = "M\tsrc/limiter.ts\n"}
                `shouldSatisfy` isLeft

        it "reads back the hunks of any diff" $ hedgehog $ do
            files <-
                forAll
                    ( Gen.list
                        (Range.linear 0 4)
                        ((,) <$> genPath <*> Gen.list (Range.linear 0 4) genHunk)
                    )
            let (index, diff) = diffOf files
                status = Text.concat ["M\t" <> pathText p <> "\n" | (p, _) <- files]
            diffIndex (DiffFolder index status diff "")
                === Right [DiffFile p Modified False hunks | (p, hunks) <- files]
  where
    earlierOf reviews threads = map (.finding) (postedOf reviews threads)
    postedOf reviews threads = either (const []) ((.earlier) . fromPr) (parseGather (reply reviews threads))
    postedRounds reviews threads = [roundNumber e.posted | e <- postedOf reviews threads]
    threadsText reviews threads = case (.sources) . fromPr <$> parseGather (reply reviews threads) of
        Right [_, _, Body EarlierThreads body] -> body
        other -> Text.pack (show other)
    prBodyOf changed reviews threads = case (.sources) . fromPr <$> parseGather (reply' changed reviews threads) of
        Right (Body PrBody body : _) -> body
        other -> Text.pack (show other)

-- * Replies

reply :: [Value] -> [Value] -> Value
reply = reply' []

-- | A PR with no comment, closing issue #7, with the fields given changed: the last of a key wins.
reply' :: [Pair] -> [Value] -> [Value] -> Value
reply' changed reviews threads =
    object
        [ "data"
            .= object
                [ "repository"
                    .= object
                        [ "pullRequest"
                            .= object
                                ( [ "body" .= ("Adds a limiter.\r\nIt counts requests." :: Text)
                                  , "baseRefOid" .= hexA
                                  , "headRefOid" .= hexB
                                  , "comments" .= connection 0 []
                                  , "closingIssuesReferences" .= connection 1 [issue []]
                                  , "reviews" .= connection (length reviews) reviews
                                  , "reviewThreads" .= connection (length threads + 3) threads
                                  ]
                                    <> changed
                                )
                        ]
                ]
        ]

-- | Issue #7 with the comments given.
issue :: [Value] -> Value
issue comments =
    object
        [ "number" .= (7 :: Int)
        , "title" .= ("Rate limit the API" :: Text)
        , "body" .= ("Clients flood us." :: Text)
        , "url" .= ("https://github.com/acme/api/issues/7" :: Text)
        , "comments" .= connection (length comments) comments
        ]

connection :: Int -> [Value] -> Value
connection total nodes = object ["totalCount" .= total, "nodes" .= nodes]

-- | A thread on line 42 of the limiter, with the fields given changed: the last of a key wins.
thread' :: [Pair] -> [Value] -> Value
thread' changed comments =
    object
        ( [ "path" .= ("src/limiter.ts" :: Text)
          , "line" .= (42 :: Int)
          , "subjectType" .= ("LINE" :: Text)
          , "diffSide" .= ("RIGHT" :: Text)
          , "isResolved" .= False
          , "isOutdated" .= False
          , "comments" .= connection (length comments) comments
          ]
            <> changed
        )

thread :: [Value] -> Value
thread = thread' []

ours, theirs :: Text -> Value
ours = comment True "github-actions" 0
theirs = comment False "alice" 0

-- | A comment by the login given, written that many seconds after 'epoch'.
comment :: Bool -> Text -> Integer -> Text -> Value
comment viewer login seconds body =
    object
        [ "viewerDidAuthor" .= viewer
        , "author" .= object ["login" .= login]
        , "createdAt" .= addUTCTime (fromInteger seconds) epoch
        , "body" .= body
        ]

-- | 2026-01-02T03:04:05Z, as the comments show it.
epoch :: UTCTime
epoch = UTCTime (fromGregorian 2026 1 2) (3 * 3600 + 4 * 60 + 5)

-- * Order

{- | A conversation as GitHub stamped it, each kind oldest first: comments,
reviews, and threads by their first comment, each thread's comments oldest
first. Each body is unique and holds no other.
-}
data Conversation = Conversation
    { comments :: [Stamped]
    , reviews :: [Stamped]
    , threads :: [[Stamped]]
    }
    deriving stock (Show)

-- | Seconds after 'epoch', and a body.
type Stamped = (Integer, Text)

genConversation :: Gen Conversation
genConversation =
    Conversation <$> kind "c" <*> kind "r" <*> (genThreads =<< ascending)
  where
    kind label = zipWith (\i s -> (s, bracket label i)) [0 :: Int ..] <$> ascending
    genThreads starts = for (zip [0 :: Int ..] starts) $ \(i, start) -> do
        offsets <- ascending
        pure
            [ (start + offset, bracket ("t" <> tshow i <> ".") j)
            | (j, offset) <- zip [0 :: Int ..] (0 : offsets)
            ]
    bracket label i = "[" <> label <> tshow i <> "]"

-- | Up to 4 seconds counts, each later than the one before.
ascending :: Gen [Integer]
ascending =
    scanl1 (+)
        <$> Gen.list (Range.linear 0 4) (Gen.integral (Range.linear 1 100000))

-- | The same conversation in any order GitHub might give it.
shuffled :: Conversation -> Gen Conversation
shuffled c =
    Conversation
        <$> Gen.shuffle c.comments
        <*> Gen.shuffle c.reviews
        <*> (Gen.shuffle =<< traverse Gen.shuffle c.threads)

stampedComments :: [Stamped] -> [Value]
stampedComments = map (uncurry (comment False "alice"))

-- | Whether each body shows in the text, each after the one before it.
inOrder :: Text -> [Text] -> Bool
inOrder source bodies =
    all (`Text.isInfixOf` source) bodies
        && and (zipWith (<) positions (drop 1 positions))
  where
    positions = [Text.length (fst (Text.breakOn b source)) | b <- bodies]

-- | An inline comment as round 1 posted it.
inlineResets :: Text
inlineResets =
    "**Major** - regressions\n\n**The limit resets.**\n\nThe counter lives in memory.\n\n**Fix:** Keep the counter in Redis.\n\n<!-- review:F1.regressions.1 round:1 -->\n"

resets :: Finding FindingId
resets =
    Finding
        { id = findingId "1.regressions.1"
        , location = AtLine (path "src/limiter.ts") (line 42)
        , severity = Major
        , title = text "The limit resets."
        , why = text "The counter lives in memory."
        , fix = text "Keep the counter in Redis."
        }

summaryWithTestGap :: Text
summaryWithTestGap =
    "## ⚠️ Changes needed\n\nThis PR adds rate limiting.\n\n- **Minor** - No test covers the 429 reply. `src/api.test.ts`\n  <!-- review:F1.tests.1 round:1 -->\n\nRead 2 changed files for 6 aspects."

-- | Round 2's summary, listing round 1's inline finding again.
raisedAgain :: Text
raisedAgain =
    "## ⚠️ Changes needed\n\n- **Major** - Raised again: The limit resets. `src/limiter.ts:42`\n  <!-- review:F1.regressions.1 round:2 -->"

-- * Similar PRs

-- | GitHub's SimilarPrs reply, each commit's object under its alias in turn.
similarAnswer :: [Value] -> Value
similarAnswer commits =
    object
        [ "data"
            .= object
                ["repository" .= object (zipWith (.=) ["c0", "c1", "c2"] commits)]
        ]

-- | A commit's object, linked to the PRs given.
withPrs :: [Value] -> Value
withPrs prs = object ["associatedPullRequests" .= object ["nodes" .= prs]]

-- | PR #12, merged, with a comment and a resolved thread.
similarPr :: Value
similarPr =
    similarPrWith
        [theirs "Ship it."]
        [thread' ["isResolved" .= True] [theirs "Why a map?", ours "It is small."]]

-- | PR #12, merged, with the comments and threads given.
similarPrWith :: [Value] -> [Value] -> Value
similarPrWith comments threads =
    object
        [ "number" .= (12 :: Int)
        , "title" .= ("Add a limiter" :: Text)
        , "url" .= ("https://github.com/acme/api/pull/12" :: Text)
        , "state" .= ("MERGED" :: Text)
        , "body" .= ("Counts in memory." :: Text)
        , "comments" .= connection (length comments) comments
        , "reviewThreads" .= connection (length threads) threads
        ]

-- * The diff

folder :: DiffFolder
folder =
    DiffFolder
        { index = "src/limiter.ts 1 7\nsrc/new.ts 8 11\ngen/api.ts 12 16\n"
        , status =
            "M\tsrc/limiter.ts\nR090\t\"src/\\303\\266lder.ts\"\tsrc/new.ts\nA\tgen/api.ts\n"
        , diff =
            Text.unlines
                [ "diff --git a/src/limiter.ts b/src/limiter.ts"
                , "--- a/src/limiter.ts"
                , "+++ b/src/limiter.ts"
                , "@@ -1 +1,2 @@"
                , " a"
                , "+b"
                , "@@ -40,2 +40,0 @@ class Limiter"
                , "diff --git a/src/ölder.ts b/src/new.ts"
                , "similarity index 90%"
                , "rename from src/ölder.ts"
                , "rename to src/new.ts"
                , "diff --git a/gen/api.ts b/gen/api.ts"
                , "new file mode 100644"
                , "--- /dev/null"
                , "+++ b/gen/api.ts"
                , "@@ -0,0 +1 @@"
                ]
        , generated = "gen/api.ts\n"
        }

-- | A diff of the files given, each with its hunks' headers, and its index.
diffOf :: [(Path, [Hunk])] -> (Text, Text)
diffOf files = (Text.concat indexRows, Text.unlines (concat sections))
  where
    sections =
        [ ("diff --git a/" <> pathText p <> " b/" <> pathText p) : map header hunks
        | (p, hunks) <- files
        ]
    starts = scanl (+) 1 (map length sections)
    indexRows =
        [ pathText p
            <> " "
            <> tshow first
            <> " "
            <> tshow (first + length section - 1)
            <> "\n"
        | ((p, _), section, first) <- zip3 files sections starts
        ]
    header h = "@@ -1,3 +" <> tshow h.start <> "," <> tshow h.count <> " @@"

genHunk :: Gen Hunk
genHunk =
    Hunk <$> Gen.integral (Range.linear 0 500) <*> Gen.integral (Range.linear 0 40)

hexA, hexB :: Text
hexA = Text.replicate 40 "a"
hexB = Text.replicate 40 "b"

shaA, shaB :: Sha
shaA = fromMaybe (error "40 hex digits are a sha") (parseSha hexA)
shaB = fromMaybe (error "40 hex digits are a sha") (parseSha hexB)
