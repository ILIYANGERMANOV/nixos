-- | The posted review: where each finding goes, what reviewer text cannot do, and the three shapes.
module State.Review.RenderSpec (spec) where

import Data.Foldable (for_)
import Data.List (sort)
import Data.Map.Strict qualified as Map
import Data.Maybe (mapMaybe)
import Data.Ord (Down (..))
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as Text
import Hedgehog (Gen, annotate, assert, failure, forAll, (===))
import Hedgehog.Gen qualified as Gen
import Hedgehog.Range qualified as Range
import Numeric.Natural (Natural)
import State.Category.Fuel (Fuel (..))
import State.Golden (golden)
import State.Review.Finding (
    Category (..),
    Confidence (..),
    Coverage (..),
    Decision (..),
    Discard (..),
    DiscardReason (..),
    DropReason (..),
    Finding (..),
    FindingId (..),
    Location (..),
    Marker (..),
    Path,
    Round,
    Severity (..),
    Shortfall (..),
    atLine,
    categoryCase,
    lineNumber,
    linesEnd,
    linesStart,
    linesText,
    oneLine,
    parseMarker,
    pathText,
    roundNumber,
    spanning,
 )
import State.Review.FindingGen (
    genCategory,
    genDecision,
    genFinding,
    genPath,
    genReviewerId,
    genRound,
    genSeverity,
 )
import State.Review.Fixtures (findingId, line, no, path, rid, round', text)
import State.Review.Render (
    Hunk (..),
    Hunks,
    InlineComment (..),
    Markdown,
    PostedBullet (PostedBullet),
    RenderedReview (..),
    ReviewView (..),
    markdownText,
    parseBullets,
    parseInline,
    render,
 )
import State.Review.Render qualified as Posted (PostedBullet (..))
import State.Review.Reviewer (Lane (..), ReviewerId (..))
import State.Review.Skip (Filter (..), Skip (..))
import State.Step.Artifact (Judgement (..))
import Test.Hspec (
    Spec,
    describe,
    it,
    shouldBe,
    shouldNotSatisfy,
    shouldSatisfy,
 )
import Test.Hspec.Hedgehog (hedgehog)

spec :: Spec
spec = describe "State.Review.Render" $ do
    describe "placement" $ do
        it "posts a finding of this round on a line inside a hunk as an inline comment" $ do
            let review = render limiterHunks (viewOf [(resets, Kept Major Other)])
            map (\c -> (c.path, c.lines)) review.inline
                `shouldBe` [(limiter, oneLine (line 42))]
            summaryOf review `shouldNotSatisfy` Text.isInfixOf "resets"

        it "lists a finding on a line outside every hunk in the summary" $ do
            let review =
                    render
                        limiterHunks
                        (viewOf [(resets {location = atLine limiter (line 12)}, Kept Major Other)])
            review.inline `shouldBe` []
            summaryOf review `shouldSatisfy` Text.isInfixOf "resets"

        it "posts a range inside one hunk as one comment over its lines" $ do
            let review =
                    render
                        limiterHunks
                        (viewOf [(resets {location = limiterAt 40 44}, Kept Major Other)])
            map (\c -> (c.path, c.lines)) review.inline
                `shouldBe` [(limiter, spanning (line 40) (line 44))]
            map (markdownText . (.body)) review.inline
                `shouldSatisfy` all (Text.isPrefixOf "**Major** - regressions - lines 40-44\n\n")

        it "posts a range across two hunks on its last line, the range in its text" $ do
            let hunks = Map.fromList [(limiter, [Hunk 30 5, Hunk 40 10])]
                review =
                    render hunks (viewOf [(resets {location = limiterAt 32 44}, Kept Major Other)])
            map (\c -> (c.path, c.lines)) review.inline
                `shouldBe` [(limiter, oneLine (line 44))]
            map (markdownText . (.body)) review.inline
                `shouldSatisfy` all (Text.isPrefixOf "**Major** - regressions - lines 32-44\n\n")

        it "lists a range whose last line is outside every hunk in the summary" $ do
            let review =
                    render
                        limiterHunks
                        (viewOf [(resets {location = limiterAt 44 52}, Kept Major Other)])
            review.inline `shouldBe` []
            summaryOf review `shouldSatisfy` Text.isInfixOf "`src/limiter.ts:44-52`"

        it "lists a finding beside a deletion-only hunk in the summary" $
            ( render
                (Map.fromList [(limiter, [Hunk 42 0])])
                (viewOf [(resets, Kept Major Other)])
            ).inline
                `shouldBe` []

        it "lists a finding on a whole file in the summary" $ do
            let review =
                    render
                        limiterHunks
                        (viewOf [(resets {location = InFile limiter}, Kept Major Other)])
            review.inline `shouldBe` []
            summaryOf review `shouldSatisfy` Text.isInfixOf "`src/limiter.ts`"

        it
            "lists an earlier finding raised again in the summary alone, even inside a hunk"
            $ do
                let review =
                        render
                            limiterHunks
                            (viewOf [(resets {id = findingId "1.regressions.1"}, Kept Major Other)])
                review.inline `shouldBe` []
                summaryOf review `shouldSatisfy` Text.isInfixOf "Raised again: The limit resets"

        it "shows no dropped finding, and counts it by reason" $ do
            let disputed = Disputed (text "the limit is per process by design")
                review =
                    render
                        limiterHunks
                        (viewOf [(resets, Dropped (Discarded (Discard disputed Nothing)))])
            review.inline `shouldBe` []
            summaryOf review `shouldNotSatisfy` Text.isInfixOf "resets"
            summaryOf review `shouldSatisfy` Text.isInfixOf "- Disputed: 1"

        it "shows five findings worst first and collapses the rest" $ do
            let review = render Map.empty (viewOf ((resets, Kept Major Other) : map nit [1 .. 6]))
                visible = Text.lines (fst (Text.breakOn "<details>" (summaryOf review)))
            filter (Text.isPrefixOf "- **") visible `shouldSatisfy` ((== 5) . length)
            take 1 (filter (Text.isPrefixOf "- **") visible)
                `shouldSatisfy` all (Text.isPrefixOf "- **Major**")
            summaryOf review
                `shouldSatisfy` Text.isInfixOf "<summary>2 more findings</summary>"

        it "lists a bug before a design finding of the same severity" $ do
            let design = (resets, Kept Major Design)
                bug = (resets {id = findingId "2.regressions.2"}, Kept Major (Bug Potential))
                listed review = [fid | FindingMarker fid _ <- markersIn review.summary]
            listed (render Map.empty (viewOf [design, bug]))
                `shouldBe` [findingId "2.regressions.2", findingId "2.regressions.1"]

        it
            "law: the summary lists each kept finding once, worst first, bugs before style within a severity"
            . hedgehog
            $ do
                calls <-
                    forAll (Gen.list (Range.linear 0 12) ((,) <$> genSeverity <*> genCategory))
                let findings =
                        [ ( resets {id = FindingId (round' 2) (LaneId BlockersLane) (no k)}
                          , Kept severity category
                          )
                        | (k, (severity, category)) <- zip [1 ..] calls
                        ]
                    rankOf = Map.fromList [(f.id, (Down s, categoryCase c)) | (f, Kept s c) <- findings]
                    listed =
                        [ fid
                        | FindingMarker fid _ <- markersIn (render Map.empty (viewOf findings)).summary
                        ]
                    ranks = mapMaybe (`Map.lookup` rankOf) listed
                length listed === length findings
                Set.fromList listed === Map.keysSet rankOf
                ranks === sort ranks

        it "says how many files each aspect left unread, after the coverage line" $ do
            let view =
                    (viewOf [])
                        { uncovered =
                            Map.fromList
                                [ (LaneId BlockersLane, Set.fromList [limiter, apiTest])
                                , (LaneId TestsLane, Set.singleton apiTest)
                                ]
                        }
            summaryOf (render Map.empty view)
                `shouldSatisfy` Text.isInfixOf
                    "aspects.\n\nLeft unread: 2 files for blockers, 1 file for tests.\n\n"

        it "says nothing of unread files when every aspect read its own" $
            summaryOf (render Map.empty (viewOf []))
                `shouldNotSatisfy` Text.isInfixOf "Left unread"

    describe "verdict" $ do
        it "needs changes for a requirement Not met, with only a Minor kept" $ do
            let view =
                    (viewOf [(resets, Kept Minor Other)])
                        { requirements =
                            Map.fromList [(rid "R1", (NotMet, Just (text "The limit resets.")))]
                        }
            summaryOf (render Map.empty view)
                `shouldSatisfy` Text.isPrefixOf "## ⚠️ Changes needed"

        it "says a review that falls short is incomplete, never that it found nothing" $ do
            let summary = summaryOf (render Map.empty (viewOf []) {shortfalls = [NoPlan]})
            ( Text.isPrefixOf "## ❓ Review incomplete" summary
                , Text.isInfixOf "found nothing" summary
                )
                `shouldBe` (True, False)

    describe "reviewer text" $ do
        it "cannot close a collapsed block nor open or close a comment" $ do
            let hostile = resets {title = text "Ends </DETAILS> <details> and <!-- hides -->"}
                summary = summaryOf (render Map.empty (viewOf [(hostile, Kept Major Other)]))
            summary
                `shouldSatisfy` Text.isInfixOf "Ends &lt;/DETAILS> &lt;details> and &lt;!-- hides --&gt;"

        it "cannot open a code fence on a line of its own" $
            inlineWhy "```ts" `shouldSatisfy` elem "\\```ts"

        it "cannot open an HTML block on a line of its own" $
            inlineWhy "<div>" `shouldSatisfy` elem "\\<div>"

    describe "properties" $ do
        it
            "shows each kept finding once, inline only when this round's line is in a hunk"
            $ hedgehog
            $ do
                (current, hunks, findings) <- forAll genReview
                let review = render hunks (viewWith current findings)
                    inlineIds =
                        [ fid
                        | Just (FindingMarker fid _) <-
                            map (parseMarker . markdownText . (.body)) review.inline
                        ]
                    summaryIds = [fid | FindingMarker fid _ <- markersIn review.summary]
                    kept = [f | (f, Kept _ _) <- findings]
                    anchored f = case f.location of
                        AtLines file lines'
                            | let at = linesEnd lines' ->
                                f.id.round == current
                                    && any
                                        (\h -> h.start <= lineNumber at && lineNumber at < h.start + h.count)
                                        (Map.findWithDefault [] file hunks)
                        InFile _ -> False
                annotate (Text.unpack (markdownText review.summary))
                Set.fromList inlineIds === Set.fromList [f.id | f <- kept, anchored f]
                Set.fromList summaryIds === Set.fromList [f.id | f <- kept, not (anchored f)]
                length inlineIds + length summaryIds === length kept

        it
            "spans each inline comment over lines one hunk holds, ending on its finding's"
            $ hedgehog
            $ do
                (current, hunks, findings) <- forAll genReview
                let review = render hunks (viewWith current findings)
                    ends = Map.fromList [(f.id, f.location) | (f, Kept _ _) <- findings]
                for_ review.inline $ \c -> do
                    annotate (Text.unpack (markdownText c.body))
                    let holds h l = h.start <= lineNumber l && lineNumber l < h.start + h.count
                    assert $
                        any
                            (\h -> holds h (linesStart c.lines) && holds h (linesEnd c.lines))
                            (Map.findWithDefault [] c.path hunks)
                    case parseMarker (markdownText c.body) of
                        Just (FindingMarker fid _) -> case Map.lookup fid ends of
                            Just (AtLines file lines'') -> (file, linesEnd lines'') === (c.path, linesEnd c.lines)
                            _ -> failure
                        _ -> failure

        it "reads back each shown finding's own marker, whatever the reviewer wrote" $
            hedgehog $ do
                (current, hunks, findings) <- forAll genReview
                let review = render hunks (viewWith current findings)
                    markers =
                        map (parseMarker . markdownText . (.body)) review.inline
                            <> map Just (markersIn review.summary)
                Set.fromList markers
                    === Set.fromList
                        ( Just (SummaryMarker current)
                            : [Just (FindingMarker f.id current) | (f, Kept _ _) <- findings]
                        )

        it "ends the summary with its round's marker, whatever it kept" $
            hedgehog $ do
                (current, hunks, findings) <- forAll genReview
                let review = render hunks (viewWith current findings)
                parseMarker (markdownText review.summary) === Just (SummaryMarker current)

        it "reads each inline comment back into its finding at the kept severity" $
            hedgehog $ do
                (current, hunks, findings) <- forAll genReview
                let review = render hunks (viewWith current findings)
                    readBack =
                        -- Gather reads a thread's last line alone.
                        [ parseInline (atLine c.path (linesEnd c.lines)) (markdownText c.body)
                        | c <- review.inline
                        ]
                for_ readBack $ \case
                    Just (finding, posted) -> do
                        posted === current
                        Just finding === Map.lookup finding.id (keptAt findings)
                    Nothing -> failure

        it "reads each summary bullet back into what it shows of its finding" $
            hedgehog $ do
                (current, hunks, findings) <- forAll genReview
                let review = render hunks (viewWith current findings)
                    bullets = parseBullets (markdownText review.summary)
                annotate (Text.unpack (markdownText review.summary))
                length bullets === length [() | FindingMarker _ _ <- markersIn review.summary]
                for_ bullets $ \case
                    Right posted ->
                        Just posted
                            === (shown current <$> Map.lookup posted.id (keptAt findings))
                    Left raw -> do
                        annotate (Text.unpack raw)
                        failure

    describe "golden" $ do
        it "renders a clean review" $
            goldenReview "review/clean.md" Map.empty cleanView
        it "renders a review whose verdict is Changes needed" $
            goldenReview "review/changes-needed.md" limiterHunks changesNeededView
        it "renders a review whose verdict is Don't merge" $
            goldenReview "review/dont-merge.md" limiterHunks dontMergeView
        it "renders a review that falls short of a verdict" $
            goldenReview "review/incomplete.md" limiterHunks incompleteView
  where
    goldenReview file hunks view = golden file (asFile (render hunks view))

{- | The summary, then each inline comment after an HTML comment naming its
place, as one file @vale-house@ lints.
-}
asFile :: RenderedReview -> Text
asFile review =
    Text.intercalate "\n" (summaryOf review : map comment review.inline)
  where
    comment c =
        "\n<!-- inline comment on "
            <> pathText c.path
            <> ":"
            <> linesText c.lines
            <> " -->\n\n"
            <> markdownText c.body

summaryOf :: RenderedReview -> Text
summaryOf review = markdownText review.summary <> "\n"

-- | Each marker on a line of its own in a summary.
markersIn :: Markdown -> [Marker]
markersIn = mapMaybe (parseMarker . Text.strip) . Text.lines . markdownText

-- | The kept findings by id, each at the severity the lead kept it at.
keptAt ::
    [(Finding FindingId, Decision)] -> Map.Map FindingId (Finding FindingId)
keptAt findings = Map.fromList [(f.id, f {severity}) | (f, Kept severity _) <- findings]

-- | All a summary bullet of the round given shows of a finding.
shown :: Round -> Finding FindingId -> PostedBullet
shown posted f = PostedBullet f.id posted f.severity f.title f.location

inlineWhy :: Text -> [Text]
inlineWhy why = case (render limiterHunks (viewOf [(resets {why = text why}, Kept Major Other)])).inline of
    [comment] -> Text.lines (markdownText comment.body)
    _ -> []

{- | A round, its hunks over a few files, and findings on lines near them, so
some land inside a hunk and some beside one. Each finding has its own id.
-}
genReview :: Gen (Round, Hunks, [(Finding FindingId, Decision)])
genReview = do
    current <- genRound
    paths <- Gen.list (Range.linear 1 3) genPath
    hunks <-
        Map.fromList
            <$> traverse (\p -> (p,) <$> Gen.list (Range.linear 0 3) genHunk) paths
    raw <-
        Gen.list
            (Range.linear 0 10)
            ((,) <$> genFinding (pure ()) (genNear paths) <*> genDecision)
    findings <- traverse (identify current) (zip [1 ..] raw)
    pure (current, hunks, findings)
  where
    genHunk = Hunk <$> Gen.integral (Range.linear 0 30) <*> Gen.integral (Range.linear 0 8)
    genNear paths =
        Gen.choice
            [ InFile <$> Gen.element paths
            , atLine <$> Gen.element paths <*> genLine'
            , AtLines <$> Gen.element paths <*> (spanning <$> genLine' <*> genLine')
            ]
    genLine' = line <$> Gen.integral (Range.linear 1 40)
    identify current (k, (finding, decision)) = do
        raised <- round' <$> Gen.integral (Range.linear 1 (roundNumber current))
        reviewer <- genReviewerId
        pure (FindingId raised reviewer (no k) <$ finding, decision)

-- * Fixtures

viewOf :: [(Finding FindingId, Decision)] -> ReviewView
viewOf = viewWith (round' 2)

viewWith :: Round -> [(Finding FindingId, Decision)] -> ReviewView
viewWith current findings =
    ReviewView
        { round = current
        , fuel = Max
        , run = "8f3c2a1e"
        , shards = 1
        , reviewers = 6
        , assessment = Just (text "This PR adds rate limiting to the API.")
        , findings
        , requirements = Map.empty
        , checked =
            Map.fromList
                [ (LaneId lane', Set.fromList [limiter, apiTest])
                | lane' <- [minBound .. maxBound]
                ]
        , uncovered = Map.empty
        , skipped = []
        , filesRead = Coverage {read = 2, total = 2}
        , shortfalls = []
        }

limiter, apiTest :: Path
limiter = path "src/limiter.ts"
apiTest = path "src/api.test.ts"

-- | Lines of the limiter, from one to the other.
limiterAt :: Natural -> Natural -> Location
limiterAt from to = AtLines limiter (spanning (line from) (line to))

limiterHunks :: Hunks
limiterHunks = Map.fromList [(limiter, [Hunk 30 20]), (apiTest, [Hunk 1 40])]

resets :: Finding FindingId
resets =
    Finding
        { id = findingId "2.regressions.1"
        , location = atLine limiter (line 42)
        , severity = Major
        , title = text "The limit resets when the server restarts."
        , why =
            text
                "The counter lives in memory. After a deploy, every client gets a fresh quota."
        , fix = text "Keep the counter in Redis."
        }

nit :: Natural -> (Finding FindingId, Decision)
nit k =
    ( Finding
        { id = FindingId (round' 2) (LaneId HouseRulesLane) (no k)
        , location = atLine limiter (line k)
        , severity = Nit
        , title = text "A short name reads better spelled out."
        , why = text "The house rules ask for full words."
        , fix = text "Spell the name out."
        }
    , Kept Nit Other
    )

-- | Round 3: the earlier findings are fixed, the one new finding is dropped, and one verdict has no reason.
cleanView :: ReviewView
cleanView =
    (viewWith (round' 3) findings)
        { requirements =
            Map.fromList
                [ (rid "R1", (Met, Just (text "Each client gets its own limit.")))
                , (rid "R2", (Met, Nothing))
                ]
        }
  where
    findings =
        [ (resets, Dropped Fixed)
        , (testGap {id = findingId "2.tests.1"}, Dropped Fixed)
        ,
            ( Finding
                { id = findingId "3.blockers.1"
                , location = atLine limiter (line 18)
                , severity = Major
                , title = text "The key may hold a user name."
                , why = text "A user name in a cache key leaks to the logs."
                , fix = text "Hash the key."
                }
            , Dropped
                ( Discarded
                    (Discard (Disputed (text "the limit is per process by design")) Nothing)
                )
            )
        ]

-- | Round 2: a Major inline, a raised-again Minor and a Nit off the hunks.
changesNeededView :: ReviewView
changesNeededView =
    (viewWith (round' 2) findings)
        { shards = 3
        , reviewers = 14
        , assessment =
            Just
                ( text
                    "This PR adds rate limiting to the API. One problem: the limit resets when the server restarts."
                )
        , skipped =
            [ (path "package-lock.json", Filtered Generated)
            , (path "docs/guide.md", Deferred (text "prose only <!-- no code"))
            ]
        , requirements =
            Map.fromList
                [ (rid "R1", (Met, Just (text "Each client gets its own limit.")))
                , (rid "R2", (NotMet, Just (text "The limit resets on restart.")))
                ]
        }
  where
    findings =
        [ (resets, Kept Major Other)
        , (testGap, Kept Minor Other)
        ,
            ( Finding
                { id = findingId "2.house-rules.1"
                , location = atLine limiter (line 12)
                , severity = Nit
                , title = text "`cnt` reads better as `count`."
                , why = text "The house rules ask for full words."
                , fix = text "Rename `cnt` to `count`."
                }
            , Kept Nit Other
            )
        ,
            ( resets {id = findingId "2.blockers.1", severity = Blocker}
            , Dropped (Discarded (Discard (Duplicate (findingId "2.regressions.1")) Nothing))
            )
        , (resets {id = findingId "1.scream.1", location = InFile limiter}, Dropped Fixed)
        ,
            ( resets {id = findingId "1.data-model.1", location = InFile limiter}
            , Dropped Refuted
            )
        ]

{- | Round 1: no plan, a failed lane, an unsettled group and too few files
read, with a Major kept inline.
-}
incompleteView :: ReviewView
incompleteView =
    ( viewWith
        (round' 1)
        [(resets {id = findingId "1.regressions.1"}, Kept Major Other)]
    )
        { assessment =
            Just (text "The limiter resets on restart; the review read too little.")
        , filesRead = Coverage {read = 2, total = 5}
        , shortfalls =
            [ NoPlan
            , SlotFailed (LaneId BlockersLane)
            , SlotUnsettled (GroupId 1)
            , LowCoverage (Coverage {read = 2, total = 5})
            ]
        }

-- | Round 1: a Blocker inline, and seven findings off the hunks, two collapsed.
dontMergeView :: ReviewView
dontMergeView =
    (viewWith (round' 1) findings)
        { assessment =
            Just
                ( text
                    "This PR adds rate limiting to the API. The limiter lets every request through."
                )
        }
  where
    findings =
        ( Finding
            { id = findingId "1.blockers.1"
            , location = limiterAt 35 37
            , severity = Blocker
            , title = text "The check compares the count with the wrong limit."
            , why =
                text
                    "It reads the limit of the free plan for every client, so paid clients are cut off early."
            , fix = text "Read the limit from the client's plan."
            }
        , Kept Blocker Other
        )
            : [ ( resets
                    { id = FindingId (round' 1) (LaneId TestsLane) (no k)
                    , location = atLine limiter (line (60 + k))
                    , title = text t
                    }
                , Kept s Other
                )
              | (k, (s, t)) <-
                    zip
                        [1 ..]
                        [ (Minor, "No test covers the 429 reply.")
                        , (Major, "No test covers a restart.")
                        , (Nit, "The test name repeats the module name.")
                        , (Minor, "No test covers two clients at once.")
                        , (Nit, "A test reads the clock.")
                        , (Minor, "No test covers a zero limit.")
                        , (Nit, "A fixture is unused.")
                        ]
              ]

testGap :: Finding FindingId
testGap =
    Finding
        { id = findingId "1.tests.1"
        , location = InFile apiTest
        , severity = Minor
        , title = text "No test covers the 429 reply."
        , why = text "A client over the limit is the case this PR adds."
        , fix = text "Add a test that sends one request too many."
        }
