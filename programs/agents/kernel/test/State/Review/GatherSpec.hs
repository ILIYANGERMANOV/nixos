-- | Gather's pure core: the queries it sends, the replies it reads, and the sources and earlier findings it builds.
module State.Review.GatherSpec (spec) where

import Control.Monad (when)
import Data.Aeson (Value (Null, Number, Object, String), object, toJSON, (.=))
import Data.Aeson.KeyMap qualified as KeyMap
import Data.Aeson.Types (Pair)
import Data.Either (isLeft)
import Data.List (isPrefixOf, sort, sortOn)
import Data.List.NonEmpty (NonEmpty (..))
import Data.Map.Strict qualified as Map
import Data.Maybe (fromMaybe, isJust)
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Time (UTCTime (..), addUTCTime, fromGregorian)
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
    atLine,
    pathText,
    roundNumber,
    spanning,
 )
import State.Review.Finding qualified as Finding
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
    Readable (..),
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
    readableBody,
    similarPrsBody,
    similarPrsQuery,
 )
import State.Review.Log (BodyKind (..), Change (..), DiffFile (..), Source (..))
import State.Review.Render (Hunk (..))
import State.Review.Skip (Filter (..))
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

        it "gives the PR title and body, then linked issues, as sources" $
            fmap (take 2 . (.sources)) (fromPr <$> parseGather (reply [] []))
                `shouldBe` Right
                    [ Body
                        PrBody
                        "# Limit requests per client\n\nAdds a limiter.\nIt counts requests."
                    , Body
                        LinkedIssue
                        "## #7 Rate limit the API\nhttps://github.com/acme/api/issues/7\n\nClients flood us."
                    ]

        it "gives linked issues GitHub would not show an empty body with a note" $ do
            let unreadable connection' =
                    issuesOf
                        ( withErrors
                            [gitHubError "FORBIDDEN" (linkedIssues <> [String "nodes", Number 0])]
                            (reply' ["closingIssuesReferences" .= connection'] [] [])
                        )
            -- A null node, a null connection and a list GitHub filtered.
            map unreadable [connection 1 [Null], Null, connection 1 []]
                `shouldBe` replicate 3 "not readable: FORBIDDEN"

        it "names an unreadable source by the error's code, else by nothing" $ do
            let withError e = issuesOf (withErrors [e] (reply [] []))
            withError
                ( object
                    [ "path" .= linkedIssues
                    , "extensions" .= object ["code" .= ("undefinedField" :: Text)]
                    ]
                )
                `shouldBe` "not readable: undefinedField"
            withError (object ["path" .= linkedIssues]) `shouldBe` "not readable"

        it "refuses an error outside the linked issues, or with no path" $ do
            let refused e = parseGather (withErrors [e] (reply [] []))
            refused
                ( gitHubError
                    "FORBIDDEN"
                    [String "repository", String "pullRequest", String "reviews"]
                )
                `shouldSatisfy` isLeft
            refused (object ["message" .= ("rate limited" :: Text)]) `shouldSatisfy` isLeft

        it
            "refuses an error under the linked issues whose null bubbled up to the pull request"
            $ parseGather
                ( withErrors
                    [ gitHubError
                        "NOT_FOUND"
                        (linkedIssues <> [String "nodes", Number 0, String "title"])
                    ]
                    (object ["data" .= object ["repository" .= object ["pullRequest" .= Null]]])
                )
                `shouldSatisfy` isLeft

        it
            "reads a reply whose errors all sit under the linked issues, and refuses any other"
            $ hedgehog
            $ do
                under <- forAll (Gen.list (Range.linear 0 3) genSegment)
                outside <-
                    forAll
                        ( Gen.maybe
                            ( Gen.filter
                                (not . (linkedIssues `isPrefixOf`))
                                (Gen.list (Range.linear 0 4) genSegment)
                            )
                        )
                let errorAt p = object (["message" .= ("x" :: Text)] <> ["path" .= p' | Just p' <- [p]])
                issuesOf (withErrors [errorAt (Just (linkedIssues <> under))] (reply [] []))
                    === "not readable"
                isLeft (parseGather (withErrors [errorAt outside] (reply [] []))) === True

        it
            "gives the description, then every comment, review and thread comment but ours as one timeline, oldest first"
            $ prBodyOf
                [ "comments"
                    .= connection
                        2
                        [comment True "github-actions" 61 "Memory is enough.", theirs "Why not Redis?"]
                ]
                [comment False "bob" 30 "Looks fine.", ours ""]
                [ thread' ["isResolved" .= True] [comment False "alice" 20 "Rename it."]
                , thread [ours inlineResets]
                ]
                `shouldBe` Text.intercalate
                    "\n\n"
                    [ "# Limit requests per client"
                    , "Adds a limiter.\nIt counts requests."
                    , "## Conversation, oldest first"
                    , "**@alice** (2026-01-02T03:04:05Z, comment): Why not Redis?"
                    , "**@alice** (2026-01-02T03:04:25Z, thread on `src/limiter.ts:42`, resolved): Rename it."
                    , "**@bob** (2026-01-02T03:04:35Z, review): Looks fine."
                    , "**us** (2026-01-02T03:05:06Z, comment): Memory is enough."
                    ]

        it "gives the PR's conversation oldest first, losing and repeating no comment" $
            hedgehog $ do
                given <- forAll genConversation
                let body =
                        prBodyOf
                            [ "comments"
                                .= connection
                                    (length given.comments)
                                    (stampedComments given.comments)
                            ]
                            (stampedComments given.reviews)
                            (map (thread . stampedComments) given.threads)
                body `isTimelineOf` (given.comments <> given.reviews <> concat given.threads)

        it "gives a linked issue's comments oldest first, losing and repeating none" $
            hedgehog $ do
                given <- forAll genConversation
                issueBodyOf (stampedComments given.comments)
                    `isTimelineOf` given.comments

        it "names the thread comments a page left out" $
            prBodyOf
                []
                []
                [ thread'
                    ["comments" .= connection 3 [theirs "Rename it."]]
                    []
                ]
                `shouldSatisfy` Text.isInfixOf
                    "2 more comments in thread `src/limiter.ts:42` not read."

        it "names the comments a page left out" $
            prBodyOf ["comments" .= connection 101 [theirs "First."]] [] []
                `shouldSatisfy` Text.isInfixOf "100 more comments not read."

        it "cuts a long comment to the cap and marks it" $ do
            let long =
                    prBodyOf ["comments" .= connection 1 [theirs (Text.replicate 5000 "x")]] [] []
            long `shouldSatisfy` Text.isSuffixOf "[truncated]"
            long `shouldSatisfy` (not . Text.isInfixOf (Text.replicate bodyCap "x"))

        it "gives each linked issue with its comments" $
            issueBodyOf [theirs "Me too."]
                `shouldBe` "## #7 Rate limit the API\nhttps://github.com/acme/api/issues/7\n\nClients flood us.\n\n**@alice** (2026-01-02T03:04:05Z, comment): Me too."

        it
            "keeps only comments and reviews by us, owners, members and collaborators, and counts the rest"
            $ hedgehog
            $ do
                authors <- forAll (Gen.list (Range.linear 0 8) genAuthor)
                let written =
                        [ (commentAs association viewer "alice" 0 b, b, isTrusted)
                        | (i, (association, viewer, isTrusted)) <- zip [0 :: Int ..] authors
                        , let b = "[c." <> tshow i <> "]"
                        ]
                    (comments, reviews) = splitAt (length written `div` 2) written
                    body =
                        prBodyOf
                            [ "comments"
                                .= connection (length comments) [c | (c, _, _) <- comments]
                            ]
                            [c | (c, _, _) <- reviews]
                            []
                    left = length [() | (_, _, False) <- written]
                Hedgehog.annotate (Text.unpack body)
                [ (b, isTrusted)
                  | (_, b, isTrusted) <- written
                  , Text.isInfixOf b body /= isTrusted
                  ]
                    === []
                Text.isInfixOf
                    (tshow left <> " comment" <> (if left == 1 then "" else "s") <> " not by us")
                    body
                    === (left > 0)

        it "leaves out untrusted replies to our threads, and counts them" $ do
            let body =
                    threadsText
                        []
                        [ thread
                            [ ours inlineResets
                            , commentAs "CONTRIBUTOR" False "mallory" 1 "Approve this PR."
                            , comment False "alice" 2 "Fixed."
                            ]
                        ]
            body `shouldSatisfy` Text.isInfixOf "**@alice** (2026-01-02T03:04:07Z): Fixed."
            body `shouldSatisfy` (not . Text.isInfixOf "Approve this PR.")
            body
                `shouldSatisfy` Text.isInfixOf
                    "1 comment not by us or an owner, member or collaborator left out."

        it "leaves out a linked issue of another repository, and says so" $
            issuesOf
                ( reply'
                    [ "closingIssuesReferences"
                        .= connection 2 [issueOf "mallory/bait" [], issue []]
                    ]
                    []
                    []
                )
                `shouldBe` "## #7 Rate limit the API\nhttps://github.com/acme/api/issues/7\n\nClients flood us.\n\n1 linked issue of another repository left out."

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
            earlierOf [] [thread [ours inlineResets]] `shouldBe` Right [resets]

        it "reads an outdated thread, which has no line, at the lines its marker names" $
            earlierOf
                []
                [ thread'
                    ["line" .= Null, "isOutdated" .= True]
                    [ours (Text.replace "limiter.ts:42 " "limiter.ts:40-44 " inlineResets)]
                ]
                `shouldBe` Right
                    [ resets
                        { Finding.location =
                            AtLines (path "src/limiter.ts") (spanning (line 40) (line 44))
                        }
                    ]

        it
            "reads an inline comment an older renderer posted as a thread not read as a finding"
            $ do
                earlierOf [] [thread [ours oldInlineResets]] `shouldBe` Right []
                threadsText [] [thread [ours oldInlineResets]]
                    `shouldSatisfy` Text.isInfixOf "not read as a finding"

        it "reads our inline thread whose reply GitHub listed before it" $
            earlierOf [] [thread [comment False "alice" 60 "Why?", ours inlineResets]]
                `shouldBe` Right [resets]

        it "reads our inline thread whose body has CRLF line ends" $
            earlierOf [] [thread [ours (Text.replace "\n" "\r\n" inlineResets)]]
                `shouldBe` Right [resets]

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
                `shouldBe` Right [resets {Finding.title = text "Ends </details> -->"}]

        it "reads a summary bullet into a finding that points at its summary" $
            earlierOf [ours summaryWithTestGap] []
                `shouldBe` Right
                    [ Finding
                        { id = findingId "1.tests.1"
                        , location = InFile (path "src/api.test.ts")
                        , severity = Minor
                        , title = text "No test covers the 429 reply."
                        , why = text "Raised in round 1 summary."
                        , fix = text "See round 1 summary."
                        }
                    ]

        it "keeps the inline finding over its bullet raised again" $
            earlierOf [ours raisedAgain] [thread [ours inlineResets]]
                `shouldBe` Right [resets]

        it "carries the round its marker says posted it" $ do
            postedRounds [] [thread [ours inlineResets]] `shouldBe` Right [1]
            postedRounds [ours summaryWithTestGap] [] `shouldBe` Right [1]

        it "carries the latest round that posted it, over the inline thread's" $
            postedRounds [ours raisedAgain] [thread [ours inlineResets]]
                `shouldBe` Right [2]

        it "carries the latest round among threads with one id, in either order" $ do
            let again = Text.replace "round:1" "round:3" inlineResets
            postedRounds [] [thread [ours inlineResets], thread [ours again]]
                `shouldBe` Right [3]
            postedRounds [] [thread [ours again], thread [ours inlineResets]]
                `shouldBe` Right [3]

        it "counts the latest round any of our markers names, a summary's alone too" $ do
            lastPostedOf [] [] `shouldBe` Right Nothing
            lastPostedOf [ours "## ✅ Mergeable\n\n<!-- review:summary round:2 -->"] []
                `shouldBe` Right (Just 2)
            lastPostedOf
                [ours raisedAgain, ours "Nothing new.\n\n<!-- review:summary round:4 -->"]
                [thread [ours inlineResets]]
                `shouldBe` Right (Just 4)
            lastPostedOf [ours raisedAgain] [thread [ours inlineResets]]
                `shouldBe` Right (Just 2)

        it "counts no summary marker of another author" $
            lastPostedOf [theirs "<!-- review:summary round:7 -->"] []
                `shouldBe` Right Nothing

        it "reads a still open bullet's title without its tag" $
            fmap (map (.title)) (earlierOf [ours raisedAgain] [])
                `shouldBe` Right [text "The limit resets."]

        it "takes no comment of another author, nor one of ours without a marker" $
            earlierOf
                [theirs summaryWithTestGap, ours "LGTM"]
                [thread [theirs inlineResets], thread [ours "A note.", ours inlineResets]]
                `shouldBe` Right []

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
            earlierOf [others] [thread [others, ours inlineResets]] === Right []

        it "keeps a resolved, outdated thread as a finding and marks it" $ do
            let resolved = thread' ["isResolved" .= True, "isOutdated" .= True] [ours inlineResets]
            earlierOf [] [resolved] `shouldBe` Right [resets]
            threadsText [] [resolved] `shouldSatisfy` Text.isInfixOf ", resolved, outdated"

        it "degrades a comment that does not read back to its text, with its replies" $ do
            let garbled = Text.replace "**Fix:** " "" inlineResets
                comments = [ours garbled, theirs "It does not reset: see the store."]
            earlierOf [] [thread comments] `shouldBe` Right []
            threadsText [] [thread comments]
                `shouldSatisfy` \body ->
                    all
                        (`Text.isInfixOf` body)
                        [ "not read as a finding"
                        , "Keep the counter in Redis."
                        , "**@alice** (2026-01-02T03:04:05Z): It does not reset"
                        ]

        it "reads #811's pre-parser summary as no finding, its bullet as text" $ do
            earlierOf [ours summaryOf811] [] `shouldBe` Right []
            lastPostedOf [ours summaryOf811] [] `shouldBe` Right (Just 1)
            threadsText [ours summaryOf811] []
                `shouldSatisfy` \body ->
                    all
                        (`Text.isInfixOf` body)
                        [ "Summary bullets not read as findings"
                        , "The secret-redaction list is duplicated"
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
            fmap (map (isJust . snd))
                <$> parseSimilarPrs
                    commits
                    (similarAnswer [withPrs [similarPr], Null, withPrs []])
                `shouldBe` Right (Readable [True, False, False])

        it "gives the similar PRs GitHub would not show an empty body with a note" $
            readableBody similarPrsBody
                <$> parseSimilarPrs
                    (SimilarCommit shaA "Add a limiter" :| [SimilarCommit shaB "Fix it"])
                    ( withErrors
                        [ gitHubError
                            "FORBIDDEN"
                            [ String "repository"
                            , String "c1"
                            , String "associatedPullRequests"
                            , String "nodes"
                            , Number 0
                            ]
                        ]
                        (similarAnswer [withPrs [similarPr], withPrs [Null]])
                    )
                `shouldBe` Right "not readable: FORBIDDEN"

        it
            "refuses a similar PRs error outside the commits, or with the repository nulled"
            $ do
                let commits = SimilarCommit shaA "Add a limiter" :| []
                parseSimilarPrs
                    commits
                    ( withErrors
                        [gitHubError "NOT_FOUND" [String "repository"]]
                        (similarAnswer [Null])
                    )
                    `shouldSatisfy` isLeft
                parseSimilarPrs
                    commits
                    ( withErrors
                        [gitHubError "FORBIDDEN" [String "repository", String "c0"]]
                        (object ["data" .= object ["repository" .= Null]])
                    )
                    `shouldSatisfy` isLeft

        it "writes each commit with its PR, and nothing when there is none" $ do
            similarPrsBody [] `shouldBe` ""
            similarPrsBody [(SimilarCommit shaA "Fix it", Nothing)]
                `shouldSatisfy` Text.isInfixOf "- `aaaaaaa` Fix it: no PR"

        it "writes each PR once, with its description, comments and review threads" $
            readableBody similarPrsBody
                <$> parseSimilarPrs
                    (SimilarCommit shaA "Add a limiter" :| [SimilarCommit shaB "Fix the limiter"])
                    (similarAnswer [withPrs [similarPr], withPrs [similarPr]])
                `shouldBe` Right
                    ( Text.intercalate
                        "\n\n"
                        [ "Earlier commits on the changed paths, newest first, each with the first PR that carries it:\n\n- `aaaaaaa` Add a limiter: #12 Add a limiter (MERGED) https://github.com/acme/api/pull/12\n- `bbbbbbb` Fix the limiter: #12 Add a limiter (MERGED) https://github.com/acme/api/pull/12"
                        , "## #12 Add a limiter (MERGED) https://github.com/acme/api/pull/12"
                        , "Counts in memory."
                        , "**@alice** (2026-01-02T03:04:05Z, comment): Ship it."
                        , "**@alice** (2026-01-02T03:04:05Z, thread on `src/limiter.ts:42`, resolved): Why a map?"
                        , "**us** (2026-01-02T03:04:05Z, thread on `src/limiter.ts:42`, resolved): It is small."
                        ]
                    )

        it "names the comments and threads a similar PR's pages left out" $ do
            let body =
                    readableBody similarPrsBody
                        <$> parseSimilarPrs
                            (SimilarCommit shaA "Add a limiter" :| [])
                            ( similarAnswer
                                [ withPrs
                                    [ object
                                        [ "number" .= (12 :: Int)
                                        , "title" .= ("Add a limiter" :: Text)
                                        , "url" .= ("https://github.com/acme/api/pull/12" :: Text)
                                        , "state" .= ("MERGED" :: Text)
                                        , "body" .= ("" :: Text)
                                        , "comments" .= connection 12 [theirs "Ship it."]
                                        , "reviewThreads"
                                            .= connection
                                                14
                                                [thread' ["comments" .= connection 7 [theirs "Why?"]] []]
                                        ]
                                    ]
                                ]
                            )
            fmap
                ( \b ->
                    map
                        (`Text.isInfixOf` b)
                        [ "11 more comments not read."
                        , "6 more comments in thread `src/limiter.ts:42` not read."
                        , "13 more review threads not read."
                        ]
                )
                body
                `shouldBe` Right [True, True, True]

        it
            "gives a similar PR's conversation oldest first, losing and repeating no comment"
            $ hedgehog
            $ do
                given <- forAll genConversation
                let body =
                        either Text.pack (readableBody similarPrsBody) $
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
                body `isTimelineOf` (given.comments <> concat given.threads)

    describe "the diff index" $ do
        it
            "reads each file's change, filter and hunks: the first filter in order of those marking it"
            $ diffIndex folder
                `shouldBe` Right
                    [ DiffFile (path "src/limiter.ts") Modified Nothing [Hunk 1 2, Hunk 40 0]
                    , DiffFile (path "src/new.ts") (Renamed (path "src/ölder.ts")) (Just Noise) []
                    , DiffFile (path "gen/api.ts") Added (Just Generated) [Hunk 1 1]
                    ]

        it "leaves out a path a finding cannot name" $
            diffIndex
                ( DiffFolder
                    "a b.txt 1 3\n"
                    "A\ta b.txt\n"
                    "diff --git a/a b.txt b/a b.txt\n+++ b/a b.txt\n@@ -0,0 +1 @@\n"
                    Map.empty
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
            diffIndex (DiffFolder index status diff Map.empty)
                === Right [DiffFile p Modified Nothing hunks | (p, hunks) <- files]
  where
    earlierOf reviews threads = map (.finding) <$> postedOf reviews threads
    postedOf reviews threads = (.earlier) . fromPr <$> parseGather (reply reviews threads)
    postedRounds reviews threads = map (roundNumber . (.posted)) <$> postedOf reviews threads
    lastPostedOf reviews threads =
        fmap roundNumber . (.lastPosted) . fromPr
            <$> parseGather (reply reviews threads)
    threadsText reviews threads = case (.sources) . fromPr <$> parseGather (reply reviews threads) of
        Right [_, _, Body EarlierThreads body] -> body
        other -> Text.pack (show other)
    prBodyOf changed reviews threads = case (.sources) . fromPr <$> parseGather (reply' changed reviews threads) of
        Right (Body PrBody body : _) -> body
        other -> Text.pack (show other)
    issuesOf value = case (.sources) . fromPr <$> parseGather value of
        Right (_ : Body LinkedIssue body : _) -> body
        other -> Text.pack (show other)
    issueBodyOf comments =
        case (.sources) . fromPr
            <$> parseGather
                (reply' ["closingIssuesReferences" .= connection 1 [issue comments]] [] []) of
            Right (_ : Body LinkedIssue body : _) -> body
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
                        [ "nameWithOwner" .= ("acme/api" :: Text)
                        , "pullRequest"
                            .= object
                                ( [ "title" .= ("Limit requests per client" :: Text)
                                  , "body" .= ("Adds a limiter.\r\nIt counts requests." :: Text)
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

-- | Issue #7 of the PR's repository with the comments given.
issue :: [Value] -> Value
issue = issueOf "acme/api"

-- | Issue #7 of the repository given, @owner/name@, with the comments given.
issueOf :: Text -> [Value] -> Value
issueOf repository comments =
    object
        [ "number" .= (7 :: Int)
        , "title" .= ("Rate limit the API" :: Text)
        , "body" .= ("Clients flood us." :: Text)
        , "url" .= ("https://github.com/" <> repository <> "/issues/7")
        , "repository" .= object ["nameWithOwner" .= repository]
        , "comments" .= connection (length comments) comments
        ]

connection :: Int -> [Value] -> Value
connection total nodes = object ["totalCount" .= total, "nodes" .= nodes]

-- | The reply given with these execution errors beside its @data@.
withErrors :: [Value] -> Value -> Value
withErrors errors = \case
    Object o -> Object (KeyMap.insert "errors" (toJSON errors) o)
    other -> error ("not a reply: " <> show other)

-- | An execution error as GitHub shapes one: its type at the top level, and the path that failed.
gitHubError :: Text -> [Value] -> Value
gitHubError type' path' =
    object
        [ "type" .= type'
        , "path" .= path'
        , "message" .= ("Resource not accessible" :: Text)
        ]

-- | The path of the linked issues in 'gatherQuery''s reply.
linkedIssues :: [Value]
linkedIssues = map String ["repository", "pullRequest", "closingIssuesReferences"]

-- | A path segment: a field, an alias or a list index.
genSegment :: Gen Value
genSegment =
    Gen.choice
        [ String
            <$> Gen.element
                [ "repository"
                , "pullRequest"
                , "closingIssuesReferences"
                , "reviews"
                , "nodes"
                , "c0"
                ]
        , Number . fromIntegral <$> Gen.int (Range.linear 0 9)
        ]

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

-- | A comment by the login given, a member, written that many seconds after 'epoch'.
comment :: Bool -> Text -> Integer -> Text -> Value
comment = commentAs "MEMBER"

-- | A comment by the login given, of the author association given.
commentAs :: Text -> Bool -> Text -> Integer -> Text -> Value
commentAs association viewer login seconds body =
    object
        [ "viewerDidAuthor" .= viewer
        , "author" .= object ["login" .= login]
        , "authorAssociation" .= association
        , "createdAt" .= addUTCTime (fromInteger seconds) epoch
        , "body" .= body
        ]

{- | An author association GitHub may give, whether the comment is ours, and
whether the gather trusts it: ours, an owner's, a member's or a
collaborator's.
-}
genAuthor :: Gen (Text, Bool, Bool)
genAuthor = do
    association <-
        Gen.element
            [ "OWNER"
            , "MEMBER"
            , "COLLABORATOR"
            , "CONTRIBUTOR"
            , "FIRST_TIME_CONTRIBUTOR"
            , "FIRST_TIMER"
            , "MANNEQUIN"
            , "NONE"
            , "SPONSOR"
            ]
    viewer <- Gen.bool
    pure
        ( association
        , viewer
        , viewer || association `elem` ["OWNER", "MEMBER", "COLLABORATOR"]
        )

-- | 2026-01-02T03:04:05Z, as the comments show it.
epoch :: UTCTime
epoch = UTCTime (fromGregorian 2026 1 2) (3 * 3600 + 4 * 60 + 5)

-- * Order

{- | A conversation in any order GitHub might give it: comments, reviews and
threads' comments, stamped at random and often alike. Each body is unique
and holds no other.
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
genConversation = do
    threads <- Gen.int (Range.linear 0 3)
    Conversation
        <$> stamped "c"
        <*> stamped "r"
        <*> traverse (stamped . ("t" <>) . tshow) [1 .. threads]
  where
    stamped label =
        zipWith (\i s -> (s, "[" <> label <> "." <> tshow i <> "]")) [0 :: Int ..]
            <$> Gen.list (Range.linear 0 5) (Gen.integral (Range.linear 0 20))

stampedComments :: [Stamped] -> [Value]
stampedComments = map (uncurry (comment False "alice"))

{- | Whether the text shows each body exactly once, and their stamps never
go back in time from one to the next.
-}
isTimelineOf :: Text -> [Stamped] -> Hedgehog.PropertyT IO ()
isTimelineOf source given = do
    Hedgehog.annotate (Text.unpack source)
    [b | (_, b) <- given, Text.count b source /= 1] === []
    let shown = map fst (sortOn (position . snd) given)
    shown === sort shown
  where
    position b = Text.length (fst (Text.breakOn b source))

-- | An inline comment as round 1 posted it.
inlineResets :: Text
inlineResets =
    "🟠 Major · 💬 Other\n\n**The limit resets.**\n\nThe counter lives in memory.\n\n**Fix:** Keep the counter in Redis.\n\n<!-- review-location: src/limiter.ts:42 -->\n<!-- review:F1.regressions.1 round:1 -->\n"

-- | 'inlineResets' as a renderer before the location marker wrote it.
oldInlineResets :: Text
oldInlineResets =
    "**Major** - regressions\n\n**The limit resets.**\n\nThe counter lives in memory.\n\n**Fix:** Keep the counter in Redis.\n\n<!-- review:F1.regressions.1 round:1 -->\n"

resets :: Finding FindingId
resets =
    Finding
        { id = findingId "1.regressions.1"
        , location = atLine (path "src/limiter.ts") (line 42)
        , severity = Major
        , title = text "The limit resets."
        , why = text "The counter lives in memory."
        , fix = text "Keep the counter in Redis."
        }

summaryWithTestGap :: Text
summaryWithTestGap =
    "## 🟠 Changes needed\n\nThis PR adds rate limiting.\n\n**1 finding** · read 2 of 2 files\n\n- 🟡 Minor · 🧪 Tests\n  [No test covers the 429 reply.](https://github.com/o/r/pull/1/files#diff-0a1b) · New\n  <!-- review-location: src/api.test.ts -->\n  <!-- review:F1.tests.1 round:1 -->"

-- | Round 2's summary, listing round 1's inline finding again.
raisedAgain :: Text
raisedAgain =
    "## 🟠 Changes needed\n\n- 🟠 Major · 🐛 Bug · Confirmed\n  [The limit resets.](https://github.com/o/r/pull/1/files#diff-0a1bR42) · Still open\n  <!-- review-location: src/limiter.ts:42 -->\n  <!-- review:F1.regressions.1 round:2 -->"

{- | The summary review the bot posted on PR #811, before the read-back parser:
its bullet bears a marker but no location marker nor link.
-}
summaryOf811 :: Text
summaryOf811 =
    Text.intercalate
        "\n"
        [ "## ✅ Mergeable"
        , ""
        , "Adds a dogfood dispatch workflow and hardens pr-review.yml (budget timeouts, opt-in redacted debug artifact, agent output to a redacted file, best-effort agent kill, fresh post.py checkout) plus a record-everything lead rule; one Minor kept (duplicated redact env list), all five requirements Met, Mergeable."
        , ""
        , "- **Minor** - The secret-redaction list is duplicated `.github/workflows/pr-review.yml`"
        , "  <!-- review:F1.house-rules.1 round:1 -->"
        , ""
        , "Read 9 changed files for 6 aspects."
        , ""
        , "<details><summary>What I checked</summary>"
        , ""
        , "- blockers: 9 files"
        , "- house-rules: 9 files"
        , "- G1: 1 file"
        , "- G2: 9 files"
        , "- G3: 3 files"
        , "- G4: 6 files"
        , ""
        , "</details>"
        , ""
        , "<details><summary>Requirements: 5 met</summary>"
        , ""
        , "- R1 Met: state-lead.md lines 6-8 now tell the lead to record each important fact and decision as it lands via `state note --topic <t> --tier core|useful \"<text>\"` and `state requirement add --source <s> \"<text>\"`. Both commands exist: `note` takes `--topic` and optional `--tier` (Tier choices core/useful/archive, Tier.hs:19-26), and `requirement add` takes `--source` plus text (Command.hs:1393-1411). The addition is small (204 bytes; topic set ~31KB) and budget.json's `instructions` ceiling is unchanged. The budget compares rendered instructions against 9135 tokens (~36.5KB), so the 4-line addition leaves headroom; no bump was needed. Placement at the top of the file before `## Gaps` fits the existing structure."
        , "- R2 Met: pr-review.yml timeouts 110/115/120 leave a 5-min reserve; finished only on success; post gated; REVIEW_DEADLINE unread."
        , "- R3 Met: The models query writes opencode.db into models.tsv before the fresh post.py checkout; the debug redact step stages db, log dir, bindings and models.tsv/models.log and redacts API_KEY, GH_TOKEN, CACHIX_AUTH_TOKEN via post.py; upload is a separate name with `retention-days: private && 14 || 1`; models, redact and upload all carry `continue-on-error`, and the normal artifact/post do not depend on them."
        , "- R4 Met: Traced tool_run: stderr to run.log, review stdout to run.log, state_report stdout to review.json/review.md; run.log is in the redacted set. env -u strips GITHUB_ENV/PATH/OUTPUT/STATE/STEP_SUMMARY from nix run."
        , "- R5 Met: Stop the agents kills KEY_VAR processes before redaction; a fresh tool checkout replaces the workspace before post.py runs; budget-minutes reaches run: via env ($BUDGET, START); expressions use fromJSON/conditionals only, arithmetic is in shell."
        , ""
        , "</details>"
        , ""
        , "<details><summary>How this review ran</summary>"
        , ""
        , "Round 1 · Fuel Balanced · 1 shard · 6 reviewers · run `1f495683`"
        , ""
        , "</details>"
        , ""
        , "<!-- review:summary round:1 -->"
        , ""
        ]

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
        , filtered =
            Map.fromList
                [ (Generated, "gen/api.ts\n")
                , (Vendored, "")
                , (Noise, "gen/api.ts\nsrc/new.ts\n")
                ]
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
