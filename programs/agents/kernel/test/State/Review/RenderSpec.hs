-- | The posted review: where each finding goes, what reviewer text cannot do, how a body fits, and the shapes.
module State.Review.RenderSpec (spec) where

import Data.Char (isAlpha, isAlphaNum, isAscii, isDigit, isHexDigit)
import Data.Foldable (for_)
import Data.List (isPrefixOf, sort)
import Data.List qualified as List
import Data.List.NonEmpty (NonEmpty (..))
import Data.Map.Strict qualified as Map
import Data.Maybe (mapMaybe)
import Data.Ord (Down (..))
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as Text
import Hedgehog (Gen, annotate, assert, cover, failure, forAll, (===))
import Hedgehog.Gen qualified as Gen
import Hedgehog.Range qualified as Range
import Numeric (readDec, readHex)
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
    categoryConfidence,
    enoughCoverage,
    lineNumber,
    linesEnd,
    linesStart,
    linesText,
    oneLine,
    parseMarker,
    parsePath,
    pathText,
    roundNumber,
    spanning,
 )
import State.Review.FindingGen (
    genCategory,
    genDecision,
    genDiscard,
    genFinding,
    genFindingUpTo,
    genReviewText,
    genReviewTextUpTo,
    genReviewerId,
    genRound,
    genSeverity,
    genShortfall,
 )
import State.Review.Fixtures (
    findingId,
    line,
    no,
    path,
    prUrl,
    rid,
    round',
    text,
 )
import State.Review.Handback (Concern (..))
import State.Review.Render (
    Fold (..),
    Hunk (..),
    Hunks,
    InlineComment (..),
    Markdown,
    Part (..),
    PostedBullet (PostedBullet),
    RenderedReview (..),
    ReviewView (..),
    RunFacts (..),
    Tokens (..),
    bodyBytes,
    bodyLimit,
    fitParts,
    markdownText,
    parseBullets,
    parseHeader,
    parseInline,
    partsText,
    render,
 )
import State.Review.Render qualified as Posted (PostedBullet (..))
import State.Review.Reviewer (Lane (..), ReviewerId (..), reviewerIdText)
import State.Review.Skip (Filter (..), Skip (..))
import State.Step.Artifact (Judgement (..), nonBlankText)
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
        it
            "posts a finding of this round on a line inside a hunk inline, and bullets it"
            $ do
                let review = render limiterHunks (viewOf [(resets, Kept Major Other)])
                map (\c -> (c.path, c.lines)) review.inline
                    `shouldBe` [(limiter, oneLine (line 42))]
                [fid | FindingMarker fid _ <- markersIn review.summary] `shouldBe` [resets.id]

        it "lists a finding on a line outside every hunk in the summary alone" $ do
            let review =
                    render
                        limiterHunks
                        (viewOf [(resets {location = atLine limiter (line 12)}, Kept Major Other)])
            review.inline `shouldBe` []
            summaryOf review
                `shouldSatisfy` Text.isInfixOf "<!-- review-location: src/limiter.ts:12 -->"

        it "posts a range inside one hunk as one comment over its lines" $ do
            let review =
                    render
                        limiterHunks
                        (viewOf [(resets {location = limiterAt 40 44}, Kept Major Other)])
            map (\c -> (c.path, c.lines)) review.inline
                `shouldBe` [(limiter, spanning (line 40) (line 44))]
            map (markdownText . (.body)) review.inline
                `shouldSatisfy` all (Text.isInfixOf "<!-- review-location: src/limiter.ts:40-44 -->")

        it "posts a range across two hunks on its last line, the range in its marker" $ do
            let hunks = Map.fromList [(limiter, [Hunk 30 5, Hunk 40 10])]
                review =
                    render hunks (viewOf [(resets {location = limiterAt 32 44}, Kept Major Other)])
            map (\c -> (c.path, c.lines)) review.inline
                `shouldBe` [(limiter, oneLine (line 44))]
            map (markdownText . (.body)) review.inline
                `shouldSatisfy` all (Text.isInfixOf "<!-- review-location: src/limiter.ts:32-44 -->")

        it "lists a range whose last line is outside every hunk in the summary" $ do
            let review =
                    render
                        limiterHunks
                        (viewOf [(resets {location = limiterAt 44 52}, Kept Major Other)])
            review.inline `shouldBe` []
            summaryOf review
                `shouldSatisfy` Text.isInfixOf "<!-- review-location: src/limiter.ts:44-52 -->"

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
            summaryOf review
                `shouldSatisfy` Text.isInfixOf "<!-- review-location: src/limiter.ts -->"

        it "lists an earlier finding raised again in the summary alone, as still open" $ do
            let review =
                    render
                        limiterHunks
                        (viewOf [(resets {id = findingId "1.regressions.1"}, Kept Major Other)])
            review.inline `shouldBe` []
            summaryOf review `shouldSatisfy` Text.isInfixOf ") · Still open\n"

        it "lists a discarded finding with its reason, and no marker to read back" $ do
            let disputed = Disputed (text "the limit is per process by design")
                review =
                    render
                        limiterHunks
                        (viewOf [(resets, Dropped (Discarded (Discard disputed Nothing)))])
            review.inline `shouldBe` []
            markersIn review.summary `shouldBe` [SummaryMarker (round' 2)]
            summaryOf review
                `shouldSatisfy` Text.isInfixOf
                    "<details><summary>Outside the diff · Discarded (1)</summary>\n\n- **Disputed**: The limit resets when the server restarts. `src/limiter.ts:42`: the limit is per process by design\n\n</details>"

        it "shows five findings worst first and collapses the rest" $ do
            let review =
                    render
                        Map.empty
                        (viewOf ((resets, Kept Major Other) : map (minorAt . (60 +)) [1 .. 6]))
                visible = Text.lines (fst (Text.breakOn "<details>" (summaryOf review)))
            filter (Text.isPrefixOf "- ") visible `shouldSatisfy` ((== 5) . length)
            take 1 (filter (Text.isPrefixOf "- ") visible)
                `shouldBe` ["- 🟠 Major · 💬 Other"]
            summaryOf review
                `shouldSatisfy` Text.isInfixOf "<summary>2 more findings</summary>"

        it "lists a nit in the collapsed Nits alone, and still posts it inline" $ do
            let review = render limiterHunks (viewOf [nit 42])
                visible = fst (Text.breakOn "<details>" (summaryOf review))
            length review.inline `shouldBe` 1
            visible `shouldNotSatisfy` Text.isInfixOf "review:F"
            visible
                `shouldSatisfy` Text.isInfixOf "**0 findings** · 1 nit · read 2 of 2 files"
            summaryOf review `shouldSatisfy` Text.isInfixOf "<summary>Nits (1)</summary>"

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

        it "lists the files no reviewer read, those out of the plan with why" $ do
            let view =
                    (viewOf [])
                        { uncovered = Map.singleton (LaneId BlockersLane) (Set.fromList [limiter, docs])
                        , toCover = Set.fromList [limiter, docs]
                        , checked = Map.singleton (LaneId TestsLane) (Set.singleton limiter)
                        , skipped = [(path "package-lock.json", Filtered Generated)]
                        }
            summaryOf (render Map.empty view)
                `shouldSatisfy` Text.isInfixOf
                    "<details><summary>Files not read (2)</summary>\n\n- `docs/guide.md`\n\n- `package-lock.json` (generated)\n\n</details>"

        it "lists each file the counts leave unread, though no reviewer was assigned it" $ do
            let view =
                    (viewOf [])
                        { filesRead = Coverage {read = 2, total = 4}
                        , toCover = Set.fromList [limiter, apiTest, docs, path "src/store.ts"]
                        , uncovered = Map.empty
                        }
            summaryOf (render Map.empty view)
                `shouldSatisfy` Text.isInfixOf
                    "<details><summary>Files not read (2)</summary>\n\n- `docs/guide.md`\n\n- `src/store.ts`\n\n</details>"

    describe "summary" $ do
        it "opens with the verdict, one impact sentence and the counts" $
            Text.unlines
                (take 5 (Text.lines (summaryOf (render limiterHunks changesNeededView))))
                `shouldBe` "## 🟠 Changes needed\n\n1 major finding should be fixed before merge, and 1 requirement is not met.\n\n**2 findings** · 1 nit · read 9 of 10 files\n"

        it "needs changes for a requirement Not met, with only a Minor kept" $ do
            let view =
                    (viewOf [(resets, Kept Minor Other)])
                        { requirements =
                            Map.fromList [(rid "R1", (NotMet, Just (text "The limit resets.")))]
                        }
            summaryOf (render Map.empty view)
                `shouldSatisfy` Text.isPrefixOf "## 🟠 Changes needed\n\n1 requirement is not met.\n\n"

        it "says a review that falls short is incomplete, never that it found nothing" $ do
            let summary = summaryOf (render Map.empty (viewOf []) {shortfalls = [NoPlan]})
            ( Text.isPrefixOf "## ❓ Review incomplete" summary
                , Text.isInfixOf "Nothing to change" summary
                )
                `shouldBe` (True, False)

        it "never reads Mergeable while the review falls short" $ hedgehog $ do
            (current, hunks, findings) <- forAll genReview
            missed <-
                forAll ((:) <$> genShortfall <*> Gen.list (Range.linear 0 3) genShortfall)
            let summary =
                    markdownText
                        (render hunks (viewWith current findings) {shortfalls = missed}).summary
            assert (Text.isPrefixOf "## ❓ Review incomplete\n" summary)
            assert (not (Text.isInfixOf "Mergeable" summary))

        it "reads Mergeable with a few files unread, and lists them" $ do
            let view =
                    (viewOf [])
                        { filesRead = Coverage {read = 47, total = 50}
                        , uncovered =
                            Map.singleton (LaneId TestsLane) (Set.fromList [docs, apiTest, limiter])
                        , toCover = Set.fromList [docs, apiTest, limiter]
                        , checked = Map.empty
                        }
                summary = summaryOf (render Map.empty view)
            summary `shouldSatisfy` Text.isPrefixOf "## ✅ Mergeable\n"
            summary `shouldSatisfy` Text.isInfixOf "read 47 of 50 files"
            summary `shouldSatisfy` Text.isInfixOf "<summary>Files not read (3)</summary>"

        it "omits every section with nothing to show" $ do
            let summary = summaryOf (render Map.empty (viewWith (round' 1) []) {assessment = Nothing})
            map
                (`Text.isInfixOf` summary)
                [ "more finding"
                , "What this PR does"
                , "Files not read"
                , "Discarded"
                , "Nits"
                , "Since last review"
                ]
                `shouldBe` replicate 6 False

        it
            "tells how the review ran: round, fuel, wall time, reviewers by model and their tokens"
            $ summaryOf (render Map.empty (viewOf []))
                `shouldSatisfy` Text.isInfixOf
                    "<details><summary>How this review ran</summary>\n\nRound 2 · Fuel Max · 12m 34s\n\n4 reviewers: 2 on claude-opus-4-5 · 1 on claude-sonnet-4-5 · 1 on the default model\n\nReviewer tokens: 182400 in (150000 cached) · 9310 out\n\n</details>"

        it "states the wall time in whole seconds, from the first unit not zero" $
            for_ [(0, "0s"), (59.9, "59s"), (3600, "1h 0m 0s"), (3725, "1h 2m 5s")] $ \(time, spelled) ->
                summaryOf (render Map.empty (ranWith (\facts -> facts {wallTime = time})))
                    `shouldSatisfy` Text.isInfixOf ("Fuel Max · " <> spelled <> "\n")

        it "omits the reviewers' tokens when they are not known" $
            summaryOf
                (render Map.empty (ranWith (\facts -> facts {reviewerTokens = Nothing})))
                `shouldNotSatisfy` Text.isInfixOf "tokens"

        it "omits the cached part of the reviewers' input when it is not known" $
            summaryOf
                ( render
                    Map.empty
                    (ranWith (\facts -> facts {reviewerTokens = Just (Tokens 182400 Nothing 9310)}))
                )
                `shouldSatisfy` Text.isInfixOf "Reviewer tokens: 182400 in · 9310 out\n"

        it
            "tells new, still open, fixed and refuted findings apart since the last review"
            $ summaryOf (render limiterHunks changesNeededView)
                `shouldSatisfy` Text.isInfixOf
                    "<details><summary>Since last review</summary>\n\n- New: 2\n\n- Still open: 1\n\n- Fixed: 1\n\n- Refuted: 1\n\n</details>"

        it "shows no lane, group, shard nor run id outside its markers" $
            for_ [changesNeededView, incompleteView, dontMergeView] $ \view -> do
                let review = render limiterHunks view
                    visible = map (visibleText . markdownText) (review.summary : map (.body) review.inline)
                    ids =
                        map reviewerIdText ([LaneId l | l <- [minBound .. maxBound]] <> [GroupId 1])
                            <> ["8f3c2a1e", "shard"]
                filter (\body -> any (`Text.isInfixOf` body) ids) visible `shouldBe` []

        it
            "lists the concerns the lead discarded, each note collapsed, each item in a fence no backtick run inside closes"
            $ do
                let concern = Concern ("Unread: a ````` b" :| ["two\nlines"])
                    review =
                        render
                            Map.empty
                            (viewOf []) {discardedConcerns = [(concern, Discard OutsideDiff Nothing)]}
                summaryOf review
                    `shouldSatisfy` Text.isInfixOf
                        "- **Outside the diff**: a reviewer's note the review could not read\n\n  <details><summary>The note</summary>\n\n  ``````\n  Unread: a ````` b\n  ``````\n\n  ```\n  two\n  lines\n  ```\n\n  </details>"

        it
            "ends a concern's line at a lone CR or a CRLF, as Markdown does, inside its fence"
            $ do
                let concern = Concern ("a\rb" :| ["c\r\nd"])
                    review =
                        render
                            Map.empty
                            (viewOf []) {discardedConcerns = [(concern, Discard OutsideDiff Nothing)]}
                summaryOf review
                    `shouldSatisfy` Text.isInfixOf "\n  ```\n  a\n  b\n  ```\n\n  ```\n  c\n  d\n  ```"

    describe "the header" $ do
        it "shows the severity, the category and its confidence" $
            map
                (Text.takeWhile (/= '\n') . markdownText . (.body))
                (render limiterHunks (viewOf [(resets, Kept Major (Bug Confirmed))])).inline
                `shouldBe` ["🟠 Major · 🐛 Bug · Confirmed"]

        it "shows no confidence for a category that has none" $
            parseHeader "⚪ Nit · 📐 Design"
                `shouldBe` Just (Nit, categoryCase Design, Nothing)

        it "reads back the severity, category and confidence each comment shows" $ hedgehog $ do
            (current, hunks, findings) <- forAll genReview
            let review = render hunks (viewWith current findings)
                kept = Map.fromList [(f.id, (s, c)) | (f, Kept s c) <- findings]
            for_ review.inline $ \c -> do
                let body = markdownText c.body
                case (parseMarker body, parseHeader (Text.takeWhile (/= '\n') body)) of
                    (Just (FindingMarker fid _), Just read') ->
                        Just read'
                            === fmap
                                (\(s, cat) -> (s, categoryCase cat, categoryConfidence cat))
                                (Map.lookup fid kept)
                    _ -> failure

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

        it "pings no one it names, in a title or a why" $ do
            let named = resets {title = text "Ask @alice first.", why = text "As @bob said."}
                review = render limiterHunks (viewOf [(named, Kept Major Other)])
                bodies = markdownText review.summary : map (markdownText . (.body)) review.inline
            filter (\body -> any (`Text.isInfixOf` body) ["@alice", "@bob"]) bodies
                `shouldBe` []
            filter (Text.isInfixOf "@\x200B\&alice") bodies
                `shouldSatisfy` ((== 2) . length)

        it "pings no one after a backslash, as a character reference or fullwidth" $
            inlineWhy "Ask \\@alice, &#64;bob, &commat;carol and ＠dave."
                `shouldSatisfy` elem
                    "Ask \\@\x200B\&alice, &\x200B\&#64;bob, &\x200B\&commat;carol and ＠\x200B\&dave."

        it "pings no one a model's name holds, nor opens a comment" $ do
            let summary =
                    summaryOf
                        ( render
                            Map.empty
                            ( ranWith $ \ran ->
                                ran
                                    { reviewers =
                                        Map.singleton (LaneId BlockersLane) (Set.singleton (text "@alice <!-- x"))
                                    }
                            )
                        )
            summary `shouldSatisfy` Text.isInfixOf "1 on @\x200B\&alice &lt;!-- x"

        it
            "reads back text that starts with an escaped block opener, or holds an escape's result"
            $ do
                let escaped =
                        resets
                            { title = text "&lt;details> --&gt; @\x200B\&u &amp;"
                            , why = text "\\<div> opens. \\```ts too."
                            , fix = text "\\\\~~~ and &#64;u."
                            }
                fmap fst (parseInline (inlineBodyOf escaped)) `shouldBe` Just escaped

        it "spaces a mention in a code span too, where the space shows not" $
            inlineWhy "Call `@alice` now." `shouldSatisfy` elem "Call `@\x200B\&alice` now."

        it "pings no one in a URL, which GitHub may not link" $
            inlineWhy "See http://@octocat and https://x.io/@bob now."
                `shouldSatisfy` elem "See http://@\x200B\&octocat and https://x.io/@\x200B\&bob now."

        it "keeps a bracket in a title inside its link, and reads it back" $ do
            let bracketed = resets {id = findingId "1.regressions.1", title = text "Index a[0] first."}
                summary =
                    markdownText (render Map.empty (viewOf [(bracketed, Kept Major Other)])).summary
            summary
                `shouldSatisfy` Text.isInfixOf
                    "  [Index a\\[0\\] first.](https://github.com/o/r/pull/1/files#diff-"
            map (fmap (.title)) (parseBullets summary)
                `shouldBe` [Right (text "Index a[0] first.")]

        it "percent-encodes a path whose --> would close its location marker" $ do
            let arrow = path "src/a-->b.ts"
                review =
                    render
                        Map.empty
                        (viewOf [(resets {location = atLine arrow (line 3)}, Kept Major Other)])
            summaryOf review
                `shouldSatisfy` Text.isInfixOf "<!-- review-location: src/a--%3Eb.ts:3 -->"
            map (fmap (.location)) (parseBullets (markdownText review.summary))
                `shouldBe` [Right (atLine arrow (line 3))]

        it "law: no rendered body holds a live mention, whatever a model wrote where" $
            hedgehog $ do
                (hunks, view) <- forAll genHostileView
                let review = render hunks view
                for_ (review.summary : review.fallback : map (.body) review.inline) $ \body -> do
                    annotate (Text.unpack (markdownText body))
                    liveMentions (markdownText body) === []

    describe "fitting" $ do
        it "fits an oversized review within the limit, dropping whole bullets" $ do
            let many =
                    [ ( resets
                            { id = FindingId (round' 2) (LaneId TestsLane) (no k)
                            , title = text (Text.replicate 50 "The limit resets. ")
                            }
                      , Kept Minor Other
                      )
                    | k <- [1 .. 200]
                    ]
                summary = markdownText (render Map.empty (viewOf many)).summary
            bodyBytes summary `shouldSatisfy` (<= bodyLimit)
            summary `shouldSatisfy` Text.isInfixOf "more not shown."
            balanced summary `shouldBe` True
            parseMarker summary `shouldBe` Just (SummaryMarker (round' 2))

        it "never posts an inline comment over the limit, and bullets its finding" $ do
            let long = resets {why = text (Text.replicate 7000 "The counter lives in memory. ")}
                review = render limiterHunks (viewOf [(long, Kept Major Other)])
            review.inline `shouldBe` []
            [fid | FindingMarker fid _ <- markersIn review.summary] `shouldBe` [resets.id]

        it "law: every body fits and leaves no block, comment nor fence open" $ hedgehog $ do
            view <- forAll genBigView
            let review = render limiterHunks view
                summary = markdownText review.summary
            cover 20 "the summary dropped items" (Text.isInfixOf "more not shown." summary)
            for_ (summary : map markdownText (review.fallback : map (.body) review.inline)) $ \body -> do
                assert (bodyBytes body <= bodyLimit)
                assert (balanced body)
            parseMarker summary === Just (SummaryMarker view.round)
            parseMarker (markdownText review.fallback) === Just (SummaryMarker view.round)

        it "law: parts within the limit come back unchanged" $ hedgehog $ do
            parts <- forAll genParts
            fitParts (bodyBytes (partsText parts)) parts === parts

        it "law: fitting twice is fitting once" $ hedgehog $ do
            (limit, parts) <- forAll ((,) <$> genLimit <*> genParts)
            fitParts limit (fitParts limit parts) === fitParts limit parts

        it "law: fitting drops only last items, counts them, and keeps every fixed part" $ hedgehog $ do
            (limit, parts) <- forAll ((,) <$> genLimit <*> genParts)
            let fitted = fitParts limit parts
            length fitted === length parts
            for_ (zip parts fitted) $ \case
                (Stays a, Stays b) -> a === b
                (Section fold items hidden, Section fold' kept hidden') -> do
                    fold' === fold
                    assert (kept `isPrefixOf` items)
                    hidden' === hidden + fromIntegral (length items - length kept)
                _ -> failure

        it "law: fitted parts are within the limit, or hold no item left to drop" $ hedgehog $ do
            (limit, parts) <- forAll ((,) <$> genLimit <*> genParts)
            let fitted = fitParts limit parts
            assert
                ( bodyBytes (partsText fitted) <= limit
                    || all null [items | Section _ items _ <- fitted]
                )

    describe "properties" $ do
        it
            "bullets each kept finding once, and posts it inline only when this round's line is in a hunk"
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
                Set.fromList summaryIds === Set.fromList [f.id | f <- kept]
                length summaryIds === length kept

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

        it "law: reads each inline comment back into its finding at the kept severity" $
            hedgehog $ do
                (current, hunks, findings) <- forAll genReview
                let review = render hunks (viewWith current findings)
                for_ review.inline $ \c -> do
                    annotate (Text.unpack (markdownText c.body))
                    case parseInline (markdownText c.body) of
                        Just (finding, posted) -> do
                            posted === current
                            Just finding === Map.lookup finding.id (keptAt findings)
                        Nothing -> failure

        it
            "law: reads each bullet of the summary and the fallback back into what it shows of its finding"
            $ hedgehog
            $ do
                (current, hunks, findings) <- forAll genReview
                let review = render hunks (viewWith current findings)
                for_ [review.summary, review.fallback] $ \body -> do
                    let bullets = parseBullets (markdownText body)
                    annotate (Text.unpack (markdownText body))
                    length bullets === length [() | FindingMarker _ _ <- markersIn body]
                    length bullets === length (keptAt findings)
                    for_ bullets $ \case
                        Right posted ->
                            Just posted
                                === (shown current <$> Map.lookup posted.id (keptAt findings))
                        Left raw -> do
                            annotate (Text.unpack raw)
                            failure

        it "reads a bullet an older renderer posted as not read" $
            parseBullets
                "- **Minor** - No test covers the 429 reply. `src/api.test.ts`\n  <!-- review:F1.tests.1 round:1 -->"
                `shouldBe` [ Left
                                "- **Minor** - No test covers the 429 reply. `src/api.test.ts`\n  <!-- review:F1.tests.1 round:1 -->"
                           ]

    describe "golden" $ do
        it "renders a clean review" $
            goldenReview "review/clean.md" Map.empty cleanView
        it "renders a review whose verdict is Changes needed" $
            goldenReview "review/changes-needed.md" limiterHunks changesNeededView
        it "renders a review whose verdict is Don't merge" $
            goldenReview "review/dont-merge.md" limiterHunks dontMergeView
        it "renders a review that falls short of a verdict" $
            goldenReview "review/incomplete.md" limiterHunks incompleteView
        it
            "pins only views the log builds: LowCoverage exactly when too few files were read"
            $ for_ [cleanView, changesNeededView, dontMergeView, incompleteView]
            $ \view ->
                [coverage | LowCoverage coverage <- view.shortfalls]
                    `shouldBe` [view.filesRead | not (enoughCoverage view.filesRead)]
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
inlineWhy why = Text.lines (inlineBodyOf resets {why = text why})

-- | The inline comment's body a Major on the limiter's hunk posts, or none.
inlineBodyOf :: Finding FindingId -> Text
inlineBodyOf finding = case (render limiterHunks (viewOf [(finding, Kept Major Other)])).inline of
    [comment] -> markdownText comment.body
    _ -> ""

-- * Markdown, as GitHub reads it

-- | The text GitHub shows: no HTML comment.
visibleText :: Text -> Text
visibleText body = case Text.breakOn "<!--" body of
    (before, "") -> before
    (before, opened) -> before <> visibleText (Text.drop 3 (snd (Text.breakOn "-->" opened)))

{- | Each line outside a code fence, or none when a fence is left open
(CommonMark 0.31.2 §4.5: a closing fence is at least as long as its opening).
-}
outsideFences :: Text -> Maybe [Text]
outsideFences = go Nothing . Text.lines
  where
    go open = \case
        [] -> maybe (Just []) (const Nothing) open
        l : rest -> case (open, fenceOf (Text.strip l)) of
            (Nothing, Just n) -> go (Just n) rest
            (Nothing, Nothing) -> (l :) <$> go Nothing rest
            (Just n, Just m) | m >= n -> go Nothing rest
            (Just n, _) -> go (Just n) rest
    fenceOf l
        | Text.length l >= 3 && Text.all (== '`') l = Just (Text.length l)
        | otherwise = Nothing

-- | A line without its code spans and backslash escapes (CommonMark 0.31.2 §2.4, §6.1).
withoutCode :: Text -> Text
withoutCode = Text.pack . go . Text.unpack
  where
    go = \case
        [] -> []
        '\\' : c : rest | c `elem` ("!\"#$%&'()*+,-./:;<=>?@[\\]^_`{|}~" :: String) -> ' ' : go rest
        chars@('`' : _) ->
            let (ticks, rest) = span (== '`') chars
             in maybe (ticks <> go rest) go (closing (length ticks) rest)
        c : rest -> c : go rest
    closing n chars = case break (== '`') chars of
        (_, []) -> Nothing
        (_, rest) ->
            let (ticks, after) = span (== '`') rest
             in if length ticks == n then Just after else closing n after

{- | Each at sign GitHub may link as a mention, with what follows it. It knows
nothing of how the render escapes, and errs towards live: it exempts no code
span, fence nor URL; it decodes every character reference once, as Markdown
does (CommonMark 0.31.2 §2.5); and it skips, after the at sign, whatever may
vanish as GitHub renders: a backslash, emphasis, a bracket or a whole tag. A
name character then makes the mention live.
-}
liveMentions :: Text -> [Text]
liveMentions body =
    [ Text.pack (take 12 at)
    | at@(sign : after) <- List.tails (references (Text.unpack (visibleText body)))
    , sign `elem` ['@', '＠', '﹫']
    , namedAfter after
    ]
  where
    namedAfter = \case
        c : _ | isAscii c && isAlphaNum c -> True
        '<' : rest -> namedAfter rest || namedAfter (drop 1 (dropWhile (/= '>') rest))
        c : rest | c `elem` ("\\*_~`[]()>!/" :: String) -> namedAfter rest
        _ -> False

-- | Each character reference decoded, numeric or named, its @;@ optional.
references :: String -> String
references = \case
    [] -> []
    '&' : '#' : x : rest
        | x `elem` ['x', 'X']
        , (digits@(_ : _), after) <- span isHexDigit rest
        , [(n, "")] <- readHex digits ->
            codePoint n : references (semi after)
    '&' : '#' : rest
        | (digits@(_ : _), after) <- span isDigit rest
        , [(n, "")] <- readDec digits ->
            codePoint n : references (semi after)
    '&' : rest
        | (name@(_ : _), after) <- span isAlpha rest
        , Just c <- lookup name named ->
            c : references (semi after)
    c : rest -> c : references rest
  where
    semi = \case
        ';' : after -> after
        after -> after
    named = [("commat", '@'), ("amp", '&'), ("lt", '<'), ("gt", '>'), ("quot", '"')]
    codePoint :: Integer -> Char
    codePoint n = toEnum (fromInteger (min 0x10FFFF n))

-- | Every fence closed, and every collapsed block and comment outside code closed in order.
balanced :: Text -> Bool
balanced body = case outsideFences body of
    Nothing -> False
    Just lines' -> nests (concatMap (tokens . withoutCode) lines')
  where
    tokens l = case mapMaybe (\t -> (,t) <$> firstAt t l) ["<details>", "</details>", "<!--", "-->"] of
        [] -> []
        found -> let (at, t) = minimum found in t : tokens (Text.drop (at + Text.length t) l)
    firstAt t l = case Text.breakOn t l of
        (_, "") -> Nothing
        (before, _) -> Just (Text.length before)
    nests = go (0 :: Int) False
      where
        go depth inComment = \case
            [] -> depth == 0 && not inComment
            "<!--" : rest -> not inComment && go depth True rest
            "-->" : rest -> inComment && go depth False rest
            _ : rest | inComment -> go depth inComment rest
            "<details>" : rest -> go (depth + 1) False rest
            "</details>" : rest -> depth > 0 && go (depth - 1) False rest
            _ : rest -> go depth inComment rest

-- * Generators

{- | A round, its hunks over a few files, and findings on lines near them, so
some land inside a hunk and some beside one. Each finding has its own id,
and text and paths that try to break out of where they are posted.
-}
genReview :: Gen (Round, Hunks, [(Finding FindingId, Decision)])
genReview = do
    current <- genRound
    paths <- Gen.list (Range.linear 1 3) genHostilePath
    hunks <-
        Map.fromList
            <$> traverse (\p -> (p,) <$> Gen.list (Range.linear 0 3) genHunk) paths
    raw <-
        Gen.list
            (Range.linear 0 10)
            ((,) <$> genFinding (pure placeholderId) (genNear paths) <*> genDecision)
    findings <- traverse (identify current) (zip [1 ..] raw)
    pure (current, hunks, findings)
  where
    placeholderId = findingId "1.blockers.1"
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
        pure (finding {id = FindingId raised reviewer (no k)}, decision)

{- | 'genReview' as a view, with hostile model-written text in every other
place a body shows it: the assessment, a requirement's why, a discard's note
and reason, a concern, a deferral's why and a model's name.
-}
genHostileView :: Gen (Hunks, ReviewView)
genHostileView = do
    (current, hunks, findings) <- genReview
    assessment <- Gen.maybe genReviewText
    why <- Gen.maybe genReviewText
    concerns <- Gen.list (Range.linear 0 3) ((,) <$> genConcern <*> genDiscard)
    deferral <- genReviewText
    models <- Gen.set (Range.linear 0 3) genReviewText
    let base = viewWith current findings
    pure
        ( hunks
        , base
            { assessment
            , requirements = Map.singleton (rid "R1") (NotMet, why)
            , discardedConcerns = concerns
            , skipped = [(docs, Deferred deferral)]
            , ran = base.ran {reviewers = Map.singleton (LaneId BlockersLane) models}
            }
        )
  where
    genConcern =
        Concern
            <$> ( (:|)
                    <$> item
                    <*> Gen.list (Range.linear 0 2) item
                )
    item =
        Text.intercalate "\n" . map nonBlankText
            <$> Gen.list (Range.linear 1 3) genReviewText

-- | A path a reviewer may cite: some parts end a comment, encode a byte or look like an anchor.
genHostilePath :: Gen Path
genHostilePath = do
    parts <-
        Gen.list
            (Range.linear 1 3)
            ( Gen.choice
                [ Gen.text (Range.linear 1 8) Gen.alphaNum
                , Gen.element ["a-->b", "%20", "ü.ts", "x#L1", "@team", "[1]"]
                ]
            )
    maybe
        (error "a hostile path holds no space, colon, backtick nor <")
        pure
        (parsePath (Text.intercalate "/" parts))

-- | A review big enough, often, to cross the body limit.
genBigView :: Gen ReviewView
genBigView = do
    raw <-
        Gen.list
            (Range.constant 0 400)
            ( (,)
                <$> genFindingUpTo
                    80
                    (pure (findingId "1.blockers.1"))
                    (Gen.element [atLine limiter (line 42), InFile apiTest])
                <*> genDecision
            )
    concerns <- Gen.list (Range.linear 0 20) ((,) <$> genConcern <*> genDiscard)
    assessment <- Gen.maybe (genReviewTextUpTo 200)
    pure
        ( viewOf
            [ (f {id = FindingId (round' 2) (LaneId TestsLane) (no k)}, d)
            | (k, (f, d)) <- zip [1 ..] raw
            ]
        )
            { assessment
            , discardedConcerns = concerns
            }
  where
    genConcern =
        fmap Concern $
            (:|)
                <$> concernItem
                <*> Gen.list (Range.linear 0 3) concernItem
    concernItem =
        Text.intercalate "\n"
            <$> Gen.list
                (Range.linear 1 4)
                ( Gen.choice
                    [ Gen.text (Range.linear 0 80) Gen.unicode
                    , Gen.element ["```", "`````", "</details>", "<!--", "-->"]
                    ]
                )

genLimit :: Gen Int
genLimit = Gen.int (Range.linear 0 400)

genParts :: Gen [Part]
genParts =
    Gen.list
        (Range.linear 0 6)
        ( Gen.choice
            [ Stays <$> genItem
            , Section
                <$> Gen.choice [pure Open, Collapsed <$> genItem]
                <*> Gen.list (Range.linear 0 8) genItem
                <*> Gen.integral (Range.linear 0 3)
            ]
        )
  where
    genItem = Gen.text (Range.linear 1 40) Gen.unicode

-- * Fixtures

viewOf :: [(Finding FindingId, Decision)] -> ReviewView
viewOf = viewWith (round' 2)

-- | A view of no finding whose run's facts are changed so.
ranWith :: (RunFacts -> RunFacts) -> ReviewView
ranWith change = (viewOf []) {ran = change (viewOf []).ran}

viewWith :: Round -> [(Finding FindingId, Decision)] -> ReviewView
viewWith current findings =
    ReviewView
        { round = current
        , pr = prUrl
        , fuel = Max
        , ran =
            RunFacts
                { reviewers =
                    Map.fromList
                        [ (LaneId BlockersLane, Set.singleton (text "claude-opus-4-5"))
                        , (LaneId TestsLane, Set.singleton (text "claude-sonnet-4-5"))
                        , (GroupId 1, Set.singleton (text "claude-opus-4-5"))
                        , (GroupId 2, Set.empty)
                        ]
                , wallTime = 754
                , reviewerTokens =
                    Just Tokens {input = 182400, cached = Just 150000, output = 9310}
                }
        , assessment = Just (text "This PR adds rate limiting to the API.")
        , findings
        , discardedConcerns = []
        , requirements = Map.empty
        , checked =
            Map.fromList
                [ (LaneId lane', Set.fromList [limiter, apiTest])
                | lane' <- [minBound .. maxBound]
                ]
        , uncovered = Map.empty
        , toCover = Set.fromList [limiter, apiTest]
        , skipped = []
        , filesRead = Coverage {read = 2, total = 2}
        , shortfalls = []
        }

limiter, apiTest, docs :: Path
limiter = path "src/limiter.ts"
apiTest = path "src/api.test.ts"
docs = path "docs/guide.md"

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

-- | A Minor of this round on the line given.
minorAt :: Natural -> (Finding FindingId, Decision)
minorAt k =
    ( resets
        { id = FindingId (round' 2) (LaneId TestsLane) (no k)
        , location = atLine limiter (line k)
        , severity = Minor
        }
    , Kept Minor Tests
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

{- | Round 2: a Major bug inline, a still open Minor and a Nit off the hunks,
two files out of the plan and a concern discarded.
-}
changesNeededView :: ReviewView
changesNeededView =
    (viewWith (round' 2) findings)
        { assessment =
            Just
                ( text
                    "This PR adds rate limiting to the API. One problem: the limit resets when the server restarts."
                )
        , checked =
            Map.fromList
                [ (LaneId lane', Set.fromList (limiter : apiTest : routes))
                | lane' <- [minBound .. maxBound]
                ]
        , -- A deferred file is out of the plan, not of the files to cover
          -- ('toCover'). Nine of ten read is enough for a verdict.
          toCover = Set.fromList (limiter : apiTest : docs : routes)
        , filesRead = Coverage {read = 9, total = 10}
        , skipped =
            [ (path "package-lock.json", Filtered Generated)
            , (docs, Deferred (text "prose only <!-- no code"))
            ]
        , requirements =
            Map.fromList
                [ (rid "R1", (Met, Just (text "Each client gets its own limit.")))
                , (rid "R2", (NotMet, Just (text "The limit resets on restart.")))
                ]
        , discardedConcerns =
            [
                ( Concern ("Unread under `## Findings`: the limiter is `fine`" :| [])
                , Discard OutsideDiff (Just (text "about the old limiter"))
                )
            ]
        }
  where
    routes = [path ("src/routes/" <> Text.pack (show n) <> ".ts") | n <- [1 .. 7 :: Int]]
    findings =
        [ (resets, Kept Major (Bug Confirmed))
        , (testGap, Kept Minor Tests)
        ,
            ( Finding
                { id = findingId "2.house-rules.1"
                , location = atLine limiter (line 12)
                , severity = Nit
                , title = text "`cnt` reads better as `count`."
                , why = text "The house rules ask for full words."
                , fix = text "Rename `cnt` to `count`."
                }
            , Kept Nit Design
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
        , uncovered =
            Map.singleton
                (LaneId BlockersLane)
                (Set.fromList [docs, path "src/store.ts", path "src/server.ts"])
        , toCover =
            Set.fromList [limiter, apiTest, docs, path "src/store.ts", path "src/server.ts"]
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
        , Kept Blocker (Bug Confirmed)
        )
            : [ ( resets
                    { id = FindingId (round' 1) (LaneId TestsLane) (no k)
                    , location = atLine limiter (line (60 + k))
                    , title = text t
                    }
                , Kept s Tests
                )
              | (k, (s, t)) <-
                    zip
                        [1 ..]
                        [ (Minor, "No test covers the 429 reply.")
                        , (Major, "No test covers a restart.")
                        , (Nit, "The test name repeats the module name.")
                        , (Minor, "No test covers two clients at once.")
                        , (Minor, "No test covers a zero limit.")
                        , (Minor, "No test covers a burst.")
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
