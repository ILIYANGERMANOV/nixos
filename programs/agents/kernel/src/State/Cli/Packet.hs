{- | The resume packet's index (#651): every note, file, URL and span a run
holds, each with its tier and its estimated cost in tokens, and the rules
that read them: what is BIG, which span is still useful, and which core
items push core over its soft budget. Pure, so the same log gives the same
index; "State.Cli.Resume" prints it.
-}
module State.Cli.Packet (
    Item (..),
    ItemRef (..),
    Note (..),
    Span (..),
    Cost (..),
    Digest (..),
    Freshness (..),
    itemSeq,
    cost,
    textCost,
    fileCost,
    utf8Bytes,
    costTokens,
    bigCutoff,
    coreBudget,
    big,
    tokensText,
    spanTier,
    index,
    coreTokens,
    overBudget,
    digestLabel,
    lastMaybe,
) where

import Data.ByteString qualified as ByteString
import Data.List (sortOn)
import Data.Map.Strict (Map)
import Data.Map.Strict qualified as Map
import Data.Maybe (fromMaybe, listToMaybe)
import Data.Ord (Down (..))
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text.Encoding (encodeUtf8)
import Numeric.Natural (Natural)
import State.Artifact (
    AbsPath,
    Artifact (..),
    FileArtifact (..),
    FileRef (..),
    Size (..),
    Uri,
    UrlKind,
    newest,
 )
import State.Category.Flow (AgentRole)
import State.Run.Event (
    Envelope (..),
    Event (..),
    RunLabel,
    SpanEnding (..),
    SpanId (..),
    SpanStart (..),
    artifactsOf,
    parseRunLabel,
    spansOf,
 )
import State.Run.SelfResume (Tokens (..))
import State.Run.Tier (Tier (..))
import State.Show (tshow)

-- | One thing a fresh agent may load: its tier, its cost and its digests.
data Item = Item
    { ref :: ItemRef
    , tier :: Tier
    , cost :: Cost
    , digests :: [Digest]
    -- ^ The digests listed under it, newest first.
    }
    deriving stock (Eq, Show)

{- | An item, by the line that names it, with what the packet prints of it.
A file is one item per path: its newest snapshot, so a re-snapshot never
adds a second.
-}
data ItemRef
    = NoteItem Natural Note
    | FileItem Natural FileArtifact
    | UrlItem Natural UrlKind Uri
    | SpanItem Span
    deriving stock (Eq, Show)

data Note = Note {topic :: Text, text :: Text}
    deriving stock (Eq, Show)

-- | A subagent's span: its role, the seq of the last line that ended it, and its brief and hand-back bytes.
data Span = Span
    {spanId :: SpanId, role :: AgentRole, ended :: Maybe Natural, bytes :: Natural}
    deriving stock (Eq, Show)

-- | What an item costs to load: a URL has no bytes the run kept.
data Cost = Sized Tokens | Unsized
    deriving stock (Eq, Show)

-- | A digest of an item: its newest snapshot, by seq, and whether its source moved on.
data Digest = Digest {seq :: Natural, file :: FileArtifact, freshness :: Freshness}
    deriving stock (Eq, Show)

-- | 'Stale': the source's path has a snapshot newer than the one the digest derives from.
data Freshness = Fresh | Stale
    deriving stock (Eq, Show)

-- | The line an item is named by: a span's start.
itemSeq :: ItemRef -> Natural
itemSeq = \case
    NoteItem n _ -> n
    FileItem n _ -> n
    UrlItem n _ _ -> n
    SpanItem s -> s.spanId.spanSeq

{- | Every item of the run's kept lines (voided ones out), by tier, then by
seq. A note's and an artifact's tier is the fold's ('State.Run.Fold.tiers'
holds every live one); a span's is 'spanTier''s. A digest lists under its
source, whatever its own tier, and not again on its own ('digestsOf').
-}
index :: Map Natural Tier -> [Envelope] -> [Item]
index tiers kept =
    sortOn
        (\item -> (item.tier, itemSeq item.ref))
        (notes <> files <> urls <> spans)
  where
    tiered n = Map.lookup n tiers
    notes =
        [ Item (NoteItem line.seq (Note topic text)) tier (Sized (textCost text)) []
        | line <- kept
        , Noted topic text _ _ <- [line.event]
        , Just tier <- [tiered line.seq]
        ]
    digested = digestsOf tiers kept
    files =
        [ Item
            (FileItem n file)
            tier
            (Sized (fileCost file))
            (sortOn (Down . (.seq)) [d | (source, d) <- Map.elems digested, source == path])
        | (path, (n, file)) <- Map.toList (newest (artifactsOf kept))
        , Map.notMember path digested
        , Just tier <- [tiered n]
        ]
    urls =
        [ Item (UrlItem n kind uri) tier Unsized []
        | (n, Url kind uri) <- artifactsOf kept
        , Just tier <- [tiered n]
        ]
    spans =
        [ Item (SpanItem s) (spanTier handedOver s) (Sized (cost s.bytes)) []
        | s <- spansIn kept
        ]
    handedOver = lastMaybe [line.seq | line <- kept, HandedOver _ <- [line.event]]

{- | A span's tier, from the seq of the run's latest handover: useful if it
ended after it, else archive. With no handover yet every span is useful,
and so is one still running.
-}
spanTier :: Maybe Natural -> Span -> Tier
spanTier handedOver s = case (handedOver, s.ended) of
    (Nothing, _) -> Useful
    (Just _, Nothing) -> Useful
    (Just n, Just ended)
        | ended > n -> Useful
        | otherwise -> Archive

{- | Each digest path, with its source's path and the digest it lists as.

In PROV-O terms a snapshot @--from@ the same path is a revision of it
(@prov:wasRevisionOf@): a re-snapshot, which keeps the labels. One @--from@
a different path derives from it (@prov:wasDerivedFrom@). So a path is a
digest when a snapshot of it carries 'digestLabel' and derives from a
different path; the latest such snapshot names the source seq. It is
'Stale' when the source path has a newer snapshot than that seq.

It lists under its source only while the source is an item of its own: a
file the fold tiers and no digest itself, so a digest of a digest, or a
cycle, lists on its own and every item stays in exactly one place.
-}
digestsOf :: Map Natural Tier -> [Envelope] -> Map AbsPath (AbsPath, Digest)
digestsOf tiers kept =
    Map.fromList
        [ (path, (source, Digest n file freshness))
        | (path, (from, source)) <- Map.toList derived
        , Map.notMember source derived
        , Just (sourceNewest, _) <- [Map.lookup source latest]
        , Map.member sourceNewest tiers
        , let freshness = if sourceNewest > from then Stale else Fresh
        , Just (n, file) <- [Map.lookup path latest]
        ]
  where
    latest = newest (artifactsOf kept)
    pathAt = Map.fromList [(n, file.ref.path) | (n, File file) <- artifactsOf kept]
    derived =
        Map.fromList
            [ (file.ref.path, (from, source))
            | line <- kept
            , ArtifactLogged (File file) (Just from) _ labels _ <- [line.event]
            , Set.member digestLabel labels
            , Just source <- [Map.lookup from pathAt]
            , source /= file.ref.path
            ]

-- | Each span these lines start, ended by the last line that names it, if any.
spansIn :: [Envelope] -> [Span]
spansIn kept =
    [ Span
        { spanId
        , role = started.role
        , ended = fst <$> end
        , bytes = utf8Bytes started.brief + maybe 0 (utf8Bytes . handedBack . snd) end
        }
    | (spanId, started) <- spansOf kept
    , let end =
            lastMaybe
                [ (line.seq, ending)
                | line <- kept
                , SpanEnded s ending _ _ <- [line.event]
                , s == spanId
                ]
    ]
  where
    handedBack = \case
        WithHandback _ text -> text
        NoHandback message -> fromMaybe "" message

{- | The core notes and files to demote to bring core, these kernel facts'
tokens and every core item, under 'coreBudget': largest first, until the
rest fits. Kernel facts are never named, and an unsized item frees nothing.
-}
overBudget :: Tokens -> [Item] -> [Item]
overBudget facts items = demote (coreTokens facts items).tokenCount largestFirst
  where
    largestFirst =
        sortOn
            (Down . tokensOf)
            [item | item <- items, item.tier == Core, Sized _ <- [item.cost]]
    tokensOf item = costTokens item.cost
    demote total = \case
        item : rest
            | total > coreBudget.tokenCount -> item : demote (total - tokensOf item) rest
        _ -> []

-- | What core costs to load: these kernel facts' tokens and every core item.
coreTokens :: Tokens -> [Item] -> Tokens
coreTokens facts items =
    Tokens
        ( facts.tokenCount
            + sum [costTokens item.cost | item <- items, item.tier == Core]
        )

{- | About 4 bytes per token for English across modern tokenizers: the
ratio @programs/claude-code/budget/budget-compare.sh@ counts with too. It
undercounts code by about 1.5x, accepted as a first ratio (#651).
-}
bytesPerToken :: Natural
bytesPerToken = 4

-- | Tokens of these many bytes, rounded up.
cost :: Natural -> Tokens
cost bytes = Tokens ((bytes + bytesPerToken - 1) `div` bytesPerToken)

-- | Tokens of a text's UTF-8 bytes.
textCost :: Text -> Tokens
textCost = cost . utf8Bytes

-- | Tokens of a file's logged size.
fileCost :: FileArtifact -> Tokens
fileCost file = cost file.ref.size.bytes

-- | An item's tokens, none for an unsized one.
costTokens :: Cost -> Natural
costTokens = \case
    Sized tokens -> tokens.tokenCount
    Unsized -> 0

{- | Over this an item is BIG: a fixed cutoff, never the room left, so the
same log prints the same packet. A first guess, to tune after a real resume.
-}
bigCutoff :: Tokens
bigCutoff = Tokens 10000

{- | Core's soft budget: past it the packet still prints all of core, then
names what to demote. A first guess, like 'bigCutoff'.
-}
coreBudget :: Tokens
coreBudget = Tokens 10000

big :: Tokens -> Bool
big tokens = tokens > bigCutoff

-- | Tokens as the packet prints them: @~850@, @~1.4k@ below 10k, @~18k@ from it, rounded down.
tokensText :: Tokens -> Text
tokensText (Tokens n)
    | n < 1000 = "~" <> tshow n
    | n < 10000 =
        "~" <> tshow (n `div` 1000) <> "." <> tshow ((n `div` 100) `mod` 10) <> "k"
    | otherwise = "~" <> tshow (n `div` 1000) <> "k"

{- | The label that marks an artifact a digest of the one it is @--from@: a
summary (@prov:wasDerivedFrom@ a different path, see 'digestsOf'), never a hash.
-}
digestLabel :: RunLabel
digestLabel = case parseRunLabel "digest" of
    Just label -> label
    Nothing -> error "digest is a valid label"

utf8Bytes :: Text -> Natural
utf8Bytes = fromIntegral . ByteString.length . encodeUtf8

lastMaybe :: [a] -> Maybe a
lastMaybe = listToMaybe . reverse
