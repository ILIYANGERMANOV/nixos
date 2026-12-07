-- | The resume packet's index: costs, BIG, span tiers, items and the core budget.
module State.Cli.PacketSpec (spec) where

import Data.List (sort, sortOn)
import Data.Map.Strict (Map)
import Data.Map.Strict qualified as Map
import Data.Set qualified as Set
import Data.Text qualified as Text
import Data.Text.Encoding (encodeUtf8)
import Data.Time (UTCTime (..), fromGregorian)
import Hedgehog (Gen, forAll, (===))
import Hedgehog.Gen qualified as Gen
import Hedgehog.Range qualified as Range
import Numeric.Natural (Natural)
import State.Artifact (
    Artifact (..),
    FileArtifact (..),
    FileKind (..),
    FileRef (..),
    UrlKind (..),
    sha256Of,
    sizeOf,
 )
import State.Category.Flow (AgentRole (..))
import State.Cli.Packet
import State.Run.Event (
    Envelope (..),
    Event (..),
    RunLabel,
    Source (..),
    SpanId (..),
    runLabelText,
 )
import State.Run.EventGen (absolutePath, run, uri)
import State.Run.SelfResume (Tokens (..))
import State.Run.Tier (Tier (..))
import Test.Hspec (Spec, describe, it, shouldBe)
import Test.Hspec.Hedgehog (hedgehog)

spec :: Spec
spec = do
    describe "cost" $ do
        it "rounds bytes up to whole tokens of four bytes" $
            map cost [0, 1, 4, 5] `shouldBe` map Tokens [0, 1, 1, 2]

    describe "big" $ do
        it "marks only what is strictly over the cutoff" $
            map (big . Tokens) [10000, 10001] `shouldBe` [False, True]

    describe "tokensText" $ do
        it
            "prints tokens, tenths of a thousand below 10k, thousands from it, rounded down"
            $ map (tokensText . Tokens) [850, 1449, 9999, 10000, 18999]
                `shouldBe` ["~850", "~1.4k", "~9.9k", "~10k", "~18k"]

    describe "spanTier" $ do
        it "keeps every span useful with no handover" $
            spanTier Nothing (endedAt (Just 3)) `shouldBe` Useful
        it "archives a span that ended before the latest handover, or at it" $
            map (spanTier (Just 5) . endedAt . Just) [4, 5] `shouldBe` [Archive, Archive]
        it "keeps a span useful that ended after the latest handover, or still runs" $
            map (spanTier (Just 5) . endedAt) [Just 6, Nothing] `shouldBe` [Useful, Useful]

    describe "overBudget" $ do
        it "names the largest core items first, and stops once the rest fits" $
            map
                (itemSeq . (.ref))
                (overBudget (Tokens 2000) [note 1 Core 5000, note 2 Core 9000, note 3 Core 100])
                `shouldBe` [2]
        it "names no item while core fits" $
            overBudget (Tokens 2000) [note 1 Core 8000] `shouldBe` []
        it
            "names every sized core item when the kernel facts alone are over, never a useful or unsized one"
            $ map
                (itemSeq . (.ref))
                ( overBudget
                    (Tokens 12000)
                    [note 1 Core 300, note 2 Useful 900, note 3 Core 200, url 4 Core]
                )
                `shouldBe` [1, 3]

    describe "digestLabel" $ do
        it "is the word digest" $ runLabelText digestLabel `shouldBe` "digest"

    describe "index" $ do
        it "prices a note by its text, a file by its logged size, a URL not at all" $
            [ (itemSeq item.ref, item.cost)
            | item <-
                index (tiered [1, 2, 3] Useful) [noted 1 "12345", filed 2 "/w/a.md" 9, linked 3]
            ]
                `shouldBe` [(1, Sized (Tokens 2)), (2, Sized (Tokens 3)), (3, Unsized)]

        it
            "lists one item per path, its newest snapshot, however often it was snapshotted"
            $ hedgehog
            $ do
                paths <-
                    forAll
                        (Gen.list (Range.linear 1 20) (Gen.element ["/w/a.md", "/w/b.md", "/w/c.md"]))
                let lines' = zipWith (\n path -> filed n path 4) [1 ..] paths
                    files =
                        [ (path, n)
                        | Item {ref = FileItem n file} <- index (tiered [1 .. 20] Core) lines'
                        , let path = file.ref.path
                        ]
                Map.fromList files
                    === Map.fromListWith max [(absolutePath path, n) | (n, path) <- zip [1 ..] paths]
                length files === Set.size (Set.fromList paths)

        it "lists each item once, in its tier's place: by tier, then by seq" $
            hedgehog $ do
                (lines', tiers) <- forAll genLog
                let items = index tiers lines'
                map (itemSeq . (.ref)) items
                    === map fst (sortOn (\(n, t) -> (t, n)) (Map.toList tiers))
                [(itemSeq item.ref, item.tier) | item <- items]
                    === sortOn (\(n, t) -> (t, n)) (Map.toList tiers)

        it "moves only the retiered item's tier" $
            hedgehog $ do
                (lines', tiers) <- forAll genLog
                n <- forAll (Gen.element (Map.keys tiers))
                tier <- forAll Gen.enumBounded
                let before = index tiers lines'
                    after = index (Map.insert n tier tiers) lines'
                sortOn (itemSeq . (.ref)) [item {tier = Useful} | item <- after]
                    === sortOn (itemSeq . (.ref)) [item {tier = Useful} | item <- before]
                [item.tier | item <- after, itemSeq item.ref == n] === [tier]
    describe "index of digests" $ do
        it
            "lists a digest under its source's newest snapshot, fresh, and not on its own"
            $ digestsIn
                (index (tiered [1, 2] Useful) [filed 1 "/w/ci.md" 400, digested 2 "/w/d.md" 1])
                `shouldBe` [(1, [(2, Fresh)])]

        it "marks a digest stale once its source has a newer snapshot" $
            digestsIn
                ( index
                    (tiered [1, 2, 3] Useful)
                    [filed 1 "/w/ci.md" 400, digested 2 "/w/d.md" 1, filed 3 "/w/ci.md" 500]
                )
                `shouldBe` [(3, [(2, Stale)])]

        it "keeps a re-snapshotted digest fresh, listed by its newest snapshot" $
            digestsIn
                ( index
                    (tiered [1, 2, 3] Useful)
                    [filed 1 "/w/ci.md" 400, digested 2 "/w/d.md" 1, digested 3 "/w/d.md" 2]
                )
                `shouldBe` [(1, [(3, Fresh)])]

        it "lists a digest under its source whatever its own tier" $
            digestsIn
                ( index
                    (Map.fromList [(1, Archive), (2, Core)])
                    [filed 1 "/w/ci.md" 400, digested 2 "/w/d.md" 1]
                )
                `shouldBe` [(1, [(2, Fresh)])]

        it "lists a digest label with no --from as an item of its own" $
            digestsIn
                ( index
                    (tiered [1, 2] Useful)
                    [ filed 1 "/w/ci.md" 400
                    , derived 2 "/w/d.md" 4 Nothing (Set.singleton digestLabel)
                    ]
                )
                `shouldBe` [(1, []), (2, [])]

        it "lists a digest as an item of its own while its source is none" $
            digestsIn
                (index (tiered [2] Useful) [filed 1 "/w/ci.md" 400, digested 2 "/w/d.md" 1])
                `shouldBe` [(2, [])]

        it "lists a digest of a digest as an item of its own" $
            digestsIn
                ( index
                    (tiered [1, 2, 3] Useful)
                    [filed 1 "/w/ci.md" 400, digested 2 "/w/d.md" 1, digested 3 "/w/dd.md" 2]
                )
                `shouldBe` [(1, [(2, Fresh)]), (3, [])]

        it "lists each file path's newest snapshot once, as an item or a digest" $
            hedgehog $ do
                steps <-
                    forAll
                        ( Gen.list
                            (Range.linear 1 20)
                            ((,) <$> Gen.element ["/w/a.md", "/w/b.md", "/w/c.md"] <*> Gen.bool)
                        )
                froms <-
                    forAll
                        (Gen.list (Range.singleton (length steps)) (Gen.integral (Range.linear 1 20)))
                let lines' =
                        [ if digest && from < n then digested n path from else filed n path 4
                        | (n, (path, digest), from) <- zip3 [1 ..] steps froms
                        ]
                    listed =
                        concat
                            [ itemSeq item.ref : map (.seq) item.digests
                            | item <- index (tiered [1 .. 20] Useful) lines'
                            ]
                sort listed
                    === sort
                        ( Map.elems
                            (Map.fromListWith max [(path, n) | (n, (path, _)) <- zip [1 ..] steps])
                        )
  where
    digestsIn items =
        [(itemSeq item.ref, [(d.seq, d.freshness) | d <- item.digests]) | item <- items]
    endedAt ended = Span {spanId = SpanId 1, role = AgentRole "researcher", ended, bytes = 0}
    note n tier tokens = Item (NoteItem n (Note "t" "")) tier (Sized (Tokens tokens)) []
    url n tier =
        Item (UrlItem n Ticket (uri "https://github.com/o/r/issues/7")) tier Unsized []

{- | A log of notes, files at distinct paths and URLs, each with a tier: the
fold's tiers of what it logged.
-}
genLog :: Gen ([Envelope], Map Natural Tier)
genLog = do
    kinds <-
        Gen.list (Range.linear 1 15) (Gen.element [noteLine, fileLine, urlLine])
    tiers <- Gen.list (Range.singleton (length kinds)) Gen.enumBounded
    let lines' = zipWith ($) kinds [1 ..]
    pure (lines', Map.fromList (zip [1 ..] tiers))
  where
    noteLine n = noted n "a note"
    fileLine n = filed n ("/w/" <> show n <> ".md") 8
    urlLine = linked

tiered :: [Natural] -> Tier -> Map Natural Tier
tiered seqs tier = Map.fromList [(n, tier) | n <- seqs]

noted :: Natural -> Text.Text -> Envelope
noted n text = line n (Noted "traps" text mempty Useful)

-- | A file of this many bytes at this path.
filed :: Natural -> FilePath -> Int -> Envelope
filed n path size = derived n path size Nothing mempty

-- | A snapshot labelled 'digestLabel', of 4 bytes, @--from@ this seq.
digested :: Natural -> FilePath -> Natural -> Envelope
digested n path from = derived n path 4 (Just from) (Set.singleton digestLabel)

-- | A file of this many bytes at this path, @--from@ a seq, under labels.
derived ::
    Natural -> FilePath -> Int -> Maybe Natural -> Set.Set RunLabel -> Envelope
derived n path size from labels =
    line
        n
        ( ArtifactLogged
            ( File
                (FileArtifact Plan (FileRef (absolutePath path) (sha256Of bytes) (sizeOf bytes)))
            )
            from
            Nothing
            labels
            Useful
        )
  where
    bytes = encodeUtf8 (Text.replicate size "x")

linked :: Natural -> Envelope
linked n =
    line
        n
        ( ArtifactLogged
            (Url Issue (uri "https://github.com/o/r/issues/7"))
            Nothing
            Nothing
            mempty
            Useful
        )

line :: Natural -> Event -> Envelope
line n event =
    Envelope
        { source = Cli
        , seq = n
        , ts = UTCTime (fromGregorian 2026 12 1) 0
        , run
        , head = Nothing
        , session = Nothing
        , event
        }
