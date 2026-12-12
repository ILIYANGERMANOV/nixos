{- | The block a reviewer's hand-back carries between line 1 and its
trailers: the files it covered, its findings and its requirement verdicts.
'exampleBlock' shows the shape.
-}
module State.Review.Handback (
    ReviewBlock (..),
    BlockError (..),
    Section (..),
    Concern (..),
    concernItems,
    omission,
    parseBlock,
    findingBlocks,
    numberedHeader,
    renderBlockError,
    renderBlock,
    renderFinding,
    exampleBlock,
) where

import Control.Applicative ((<|>))
import Control.Monad (guard)
import Data.Char (isAlphaNum, isDigit, isSpace)
import Data.Either (partitionEithers)
import Data.List (find, partition)
import Data.List.NonEmpty (NonEmpty, nonEmpty)
import Data.Map.Strict (Map)
import Data.Map.Strict qualified as Map
import Data.Maybe (fromMaybe, isNothing, listToMaybe, mapMaybe)
import Data.Set (Set)
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as Text
import State.Requirement.Id (
    RequirementId,
    firstId,
    nextAfter,
    parseRequirementId,
    requirementIdText,
 )
import State.Review.Finding (
    Finding (..),
    FindingNo,
    Location (..),
    Path,
    Severity (..),
    atLine,
    findingNoFrom,
    findingNoText,
    findingNosPast,
    lineFrom,
    locationPath,
    locationText,
    parseFindingNo,
    parsePath,
    parseSeverity,
    pathText,
    readLocation,
    severityText,
 )
import State.Step.Artifact (
    Judgement (..),
    NonBlank,
    judgementLabel,
    knownNonBlank,
    nonBlankText,
    nonNone,
    parseNonBlank,
 )

{- | What one reviewer's hand-back says: the files it covered, its findings
keyed by their local @F<k>@, and a verdict with its reason on each
requirement its slot lists.
-}
data ReviewBlock = ReviewBlock
    { coverage :: [Path]
    , findings :: [Finding FindingNo]
    , requirements :: Map RequirementId (Judgement, NonBlank)
    }
    deriving stock (Eq, Show)

-- | What of a block does not read: each one the lead settles ('Concern').
data BlockError
    = MissingSection Section
    | -- | A line its section's grammar does not fit, kept as written.
      MalformedLine Section Text
    | -- | A line above every section, kept as written.
      StrayLine Text
    | {- | A finding header with no severity read, kept as written: its
      finding stays, Minor until the lead's triage sets its severity.
      -}
      UnratedFinding Text
    | RepeatedRequirement RequirementId
    | UnlistedRequirement RequirementId
    | MissingRequirements (Set RequirementId)
    deriving stock (Eq, Show)

data Section = Coverage | Findings | Requirements
    deriving stock (Eq, Show, Enum, Bounded)

{- | What a reviewer's hand-back says that the kernel did not read, one
item per error, for the lead to raise as findings or drop.
-}
newtype Concern = Concern (NonEmpty Text)
    deriving stock (Eq, Show)

concernItems :: Concern -> NonEmpty Text
concernItems (Concern items) = items

{- | The block in a reviewer's hand-back, below its line 1, given the diff's
files and the requirements the reviewer's slot lists, and each error in it.
Total: what does not read is an error beside the rest, never in place of
it, and every non-blank line but a heading or a code fence is read into the
block or kept, as written, in an error. It tolerates what reviewers write:

* A section heading, @## Coverage@, @## Findings@ or @## Requirements@,
  may come in any case and order, and once more to go on with its section.
* A code fence line, opening or closing, is skipped, and so are blank lines.
* A Coverage line may be a bulleted, backticked or cited path: @- src/a.ts@,
  @`src/a.ts`@, @src/a.ts:12@.
* A finding header may be a CommonMark bullet, @- F1@, @* F1@ or @+ F1@, or
  bold, @**F1**@.
* A finding's place reads leniently ('readLocation'): a line range, a
  GitHub anchor, backticks, or a path whose lines do not read.
* A finding bullet with no severity, title, why or @Fix:@ line is kept
  with a neutral stand-in for each ('findingOf'); with no severity, its
  header is an error too, so triage rates it. One with no path-like place
  is an error, kept as written.
* A finding in a file @## Coverage@ does not list is kept, and a number
  given again is taken anew past the highest ('renumbered').
* A verdict's reason loses a dash, colon, period, comma or semicolon before
  it: @R1 Met - why@, @R1 Met: why@.
* A path loses git's @a/@ or @b/@ diff prefix, unless the path as written
  is a diff file.
* @none@, or no line at all, under Findings is a clean review.
* With no requirement listed, verdicts and @none@ under Requirements are
  ignored. With some listed, each must have its verdict, and no other may:
  a verdict given again or on an unlisted one is an error, the first
  listed verdict standing.
-}
parseBlock ::
    Set Path -> Set RequirementId -> Text -> (ReviewBlock, [BlockError])
parseBlock diffFiles listed raw =
    ( ReviewBlock {coverage, findings, requirements}
    , map StrayLine (filter (not . Text.null) preamble)
        <> [ MissingSection section
           | section <- [Coverage, Findings]
           , all ((/= section) . fst) sections
           ]
        <> coverageErrors
        <> findingErrors
        <> requirementErrors
    )
  where
    (preamble, sections) =
        sectioned (filter (not . fence) (map Text.stripEnd (Text.lines raw)))
    lines' section = concat [body | (at, body) <- sections, at == section]
    (coverageErrors, coverage) =
        partitionEithers (map coveragePath (filter (not . Text.null) (lines' Coverage)))
    (findingErrors, written) =
        partitionEithers
            (findingsIn (Set.union diffFiles (Set.fromList coverage)) (lines' Findings))
    findings =
        renumbered
            (map (\f -> f {location = onPath (unprefixed diffFiles) f.location}) written)
    (requirements, requirementErrors) = requirementsIn listed (lines' Requirements)
    coveragePath line =
        maybe
            (Left (MalformedLine Coverage line))
            (Right . unprefixed diffFiles . locationPath)
            (readLocation (unbulleted (Text.stripStart line)))
    onPath f = \case
        InFile file -> InFile (f file)
        AtLines file lines'' -> AtLines (f file) lines''

{- | The finding blocks the lead raises from a concern, as a reviewer writes
them under @## Findings@, given the diff's files. Strict, unlike
'parseBlock': refused, saying why, unless every non-blank line but a code
fence reads into a finding with its severity, and one does at least.
-}
findingBlocks :: Set Path -> Text -> Either Text (NonEmpty (Finding FindingNo))
findingBlocks diffFiles raw =
    case partitionEithers
        (findingsIn diffFiles (filter (not . fence) (map Text.stripEnd (Text.lines raw)))) of
        ([], findings) ->
            maybe
                ( Left
                    "no finding block, F<k> <path>:<line> <Severity> <title>, with its why and Fix: lines indented"
                )
                Right
                (nonEmpty findings)
        (errors, _) -> Left (Text.intercalate " " (map renderBlockError errors))

{- | The lines above the first section heading, then each heading's section
with the lines under it, in order.
-}
sectioned :: [Text] -> ([Text], [(Section, [Text])])
sectioned = foldr step ([], [])
  where
    step line (below, sections) =
        case find (`heading` line) [minBound .. maxBound] of
            Just section -> ([], (section, below) : sections)
            Nothing -> (line : below, sections)

{- | The path without git's @a/@ or @b/@ diff prefix, unless the path as
written is a diff file. Two traps: a file under a real top-level @a/@ or
@b/@ directory that is not in the diff still loses its first directory, and
the prefixes git writes under @diff.mnemonicPrefix@ (@i/@, @w/@, @c/@, @o/@)
or a custom @diff.srcPrefix@ are kept. A @diff.noPrefix@ path needs no strip.
-}
unprefixed :: Set Path -> Path -> Path
unprefixed diffFiles written
    | Set.member written diffFiles = written
    | otherwise = fromMaybe written (listToMaybe (mapMaybe stripped ["a/", "b/"]))
  where
    stripped prefix = Text.stripPrefix prefix (pathText written) >>= parsePath

heading :: Section -> Text -> Bool
heading section line = Text.toLower line == Text.toLower (headingText section)

headingText :: Section -> Text
headingText = \case
    Coverage -> "## Coverage"
    Findings -> "## Findings"
    Requirements -> "## Requirements"

{- | The findings in order, each number a finding repeats taken anew from
past the highest written, so a slip in numbering loses no finding.
-}
renumbered :: [Finding FindingNo] -> [Finding FindingNo]
renumbered findings =
    [ maybe f (\no -> f {id = no}) (Map.lookup at fresh)
    | (at, f) <- zip [0 :: Int ..] findings
    ]
  where
    nos = map (.id) findings
    seenBefore = zipWith Set.member nos (scanl (flip Set.insert) Set.empty nos)
    repeats = [at | (at, True) <- zip [0 ..] seenBefore]
    fresh = Map.fromList (zip repeats (findingNosPast nos))

{- | The lines under Findings, each with the blank or indented lines below
it: a finding bullet read as a finding, and its header as written an error
too when no severity reads in it; or else an error keeping it as written.
-}
findingsIn :: Set Path -> [Text] -> [Either BlockError (Finding FindingNo)]
findingsIn known = \case
    [] -> []
    line : rest
        | Text.null line -> findingsIn known rest
        | Nothing <- nonNone line -> findingsIn known rest
        | otherwise ->
            let (body, after) = span (\l -> Text.null l || indented l) rest
                read' =
                    findingHeader line >>= \header ->
                        findingOf known header (filter (not . Text.null) (map Text.strip body))
             in ( case read' of
                    Nothing -> [Left (MalformedLine Findings (Text.stripEnd (Text.unlines (line : body))))]
                    Just (finding, Rated) -> [Right finding]
                    Just (finding, Unrated) -> [Right finding, Left (UnratedFinding line)]
                )
                    <> findingsIn known after

-- | Whether a finding's header named its severity, or it took Minor for none.
data Rating = Rated | Unrated

-- | The header as @F<k> ...@ ('numberedHeader').
findingHeader :: Text -> Maybe Text
findingHeader = numberedHeader 'F'

{- | The header as @<letter><n> ...@, from @F1@, a CommonMark bullet (@- F1@,
@* F1@, @+ F1@) or bold (@**F1**@). The id may close with a mark, @F1.@,
@F1:@ or @F1)@, kept in the header: a finding's id with one reads as no
number ('findingOf').
-}
numberedHeader :: Char -> Text -> Maybe Text
numberedHeader letter line = do
    let (k, afterK) = word (unbulleted line)
        header =
            maybe
                (unbulleted line)
                (<> afterK)
                (Text.stripPrefix "**" k >>= Text.stripSuffix "**")
    guard (numbered letter (idUnmarked header))
    pure header

-- | The line less the mark closing its first word: @C1. x@ reads as @C1 x@.
idUnmarked :: Text -> Text
idUnmarked line = case Text.breakOn " " line of
    (k, rest)
        | Just (front, mark) <- Text.unsnoc k
        , mark `elem` ['.', ':', ')'] ->
            front <> rest
    _ -> line

-- | The line less a CommonMark bullet before it: @- @, @* @ or @+ @.
unbulleted :: Text -> Text
unbulleted line =
    maybe
        line
        Text.stripStart
        (listToMaybe (mapMaybe (`Text.stripPrefix` line) ["- ", "* ", "+ "]))

{- | One finding from its header, @F<k> <place> <Severity> <title>@, and its
indented lines: the why, then the @Fix:@ line. A further line goes on with
the one above it. Only a header with no path-like word reads as no
finding: a part left out takes a neutral stand-in triage corrects, so no
finding is lost. The place is the first path-like word ('pathLike'). The
severity is the word after it, a name or a synonym ('severityAfterPlace'),
else a severity name before it, else Minor, 'Unrated'; the other words make
the title, and a missing title is the header as written; a missing why or
fix says so.
-}
findingOf :: Set Path -> Text -> [Text] -> Maybe (Finding FindingNo, Rating)
findingOf known header body = do
    let (k, afterK) = word header
    no <- Text.stripPrefix "F" k >>= parseFindingNo
    (before, location, after) <- splitAtFirst place (Text.words afterK)
    let ((severity, rating), titleWords) = case after of
            rated : rest | Just given <- severityAfterPlace rated -> ((given, Rated), before <> rest)
            _ -> case splitAtFirst severityWord before of
                Just (pre, given, post) -> ((given, Rated), pre <> post <> after)
                Nothing -> ((Minor, Unrated), before <> after)
    title <- parseNonBlank (Text.unwords titleWords) <|> parseNonBlank header
    pure
        ( Finding
            { id = no
            , location
            , severity
            , title
            , why = fromMaybe (knownNonBlank "The reviewer gave no why.") (joined whyLines)
            , fix =
                fromMaybe (knownNonBlank "The reviewer gave no fix.") $ case fixLines of
                    fixLine : more -> joined (Text.drop (Text.length "Fix:") fixLine : more)
                    [] -> Nothing
            }
        , rating
        )
  where
    (whyLines, fixLines) = break (Text.isPrefixOf "fix:" . Text.toLower) body
    joined = parseNonBlank . Text.strip . Text.unwords
    place written = do
        location <- readLocation written
        guard (pathLike known (locationPath location))
        pure location
    severityWord = parseSeverity . Text.dropAround (not . isAlphaNum)

{- | The severity a reviewer wrote right after a finding's place: its name in
any case, or a synonym from the scales scanners rate by. Only there, so a
title opening with @None@ or @High@ keeps its word.
-}
severityAfterPlace :: Text -> Maybe Severity
severityAfterPlace written =
    parseSeverity bare <|> lookup (Text.toLower bare) synonyms
  where
    bare = Text.dropAround (not . isAlphaNum) written
    synonyms =
        [ ("critical", Blocker)
        , ("high", Major)
        , ("medium", Minor)
        , ("low", Nit)
        , ("info", Nit)
        , ("none", Nit)
        ]

{- | A path a reviewer meant as one: it holds a @/@ or a @.@ before its last
character, or names a diff or Coverage file, such as @Justfile@. A word
such as @Major@ or @Typo@ is none, nor is a sentence's last word, and nor is
one with no letter or digit, such as a title's @...@.
-}
pathLike :: Set Path -> Path -> Bool
pathLike known file =
    Set.member file known
        || ( Text.any isAlphaNum written
                && (Text.any (== '/') written || Text.any (== '.') (Text.dropEnd 1 written))
           )
  where
    written = pathText file

-- | The items before the first that reads, what it reads as, and the items after it.
splitAtFirst :: (a -> Maybe b) -> [a] -> Maybe ([a], b, [a])
splitAtFirst readItem = go []
  where
    go seen = \case
        [] -> Nothing
        item : rest -> case readItem item of
            Just read' -> Just (reverse seen, read', rest)
            Nothing -> go (item : seen) rest

{- | The first verdict on each listed id under Requirements, and an error
for each other line: one that is no verdict, a verdict given again or on an
unlisted id, and the listed ids left unjudged. With none listed, a verdict
or @none@ there is ignored.
-}
requirementsIn ::
    Set RequirementId ->
    [Text] ->
    (Map RequirementId (Judgement, NonBlank), [BlockError])
requirementsIn listed lines' =
    ( Map.fromListWith (\_ first -> first) onListed
    , errors
        <> [RepeatedRequirement rid | (rid, n) <- Map.toList counts, n > (1 :: Int)]
        <> map (UnlistedRequirement . fst) others
        <> [MissingRequirements missing | not (Set.null missing)]
    )
  where
    (errors, verdicts) = partitionEithers (map verdictOf (filter read' lines'))
    read' line =
        not (Text.null line)
            && (not (Set.null listed) || not (numbered 'R' line || isNothing (nonNone line)))
    (onListed, others) = partition ((`Set.member` listed) . fst) verdicts
    counts = Map.fromListWith (+) [(rid, 1) | (rid, _) <- onListed]
    missing = Set.difference listed (Map.keysSet counts)

-- | @R<n> Met|Not met|Unverified <why>@, the verdict in any case.
verdictOf :: Text -> Either BlockError (RequirementId, (Judgement, NonBlank))
verdictOf line = maybe (Left (MalformedLine Requirements line)) Right $ do
    requirement <- parseRequirementId rid
    (judgement, why) <-
        listToMaybe
            [ (judgement, why)
            | judgement <- [minBound .. maxBound]
            , Just why <- [afterLabel (judgementLabel judgement)]
            ]
    reason <-
        parseNonBlank (Text.dropWhile (\c -> isSpace c || c `elem` separators) why)
    pure (requirement, (judgement, reason))
  where
    (rid, afterId) = word line
    -- What reviewers put between the label and the reason: @Met - why@, @Met: why@, @Met. why@.
    separators = ['-', '–', '—', ':', '.', ',', ';'] :: [Char]
    -- The label in any case, then a space or a separator: @Met@ never reads as @Metric@.
    afterLabel label = case Text.splitAt (Text.length label) (Text.stripStart afterId) of
        (front, rest)
            | Text.toLower front == Text.toLower label
            , Just (next, _) <- Text.uncons rest
            , next == ' ' || next `elem` separators ->
                Just rest
        _ -> Nothing

-- | The first word, and the rest from the space after it.
word :: Text -> (Text, Text)
word = Text.breakOn " " . Text.stripStart

-- | An unindented line whose first word is the letter and a number: @F2@, @R10@.
numbered :: Char -> Text -> Bool
numbered letter line = case Text.uncons (fst (word line)) of
    Just (first, digits) ->
        not (indented line)
            && first == letter
            && not (Text.null digits)
            && Text.all isDigit digits
    Nothing -> False

indented :: Text -> Bool
indented = maybe False (isSpace . fst) . Text.uncons

-- | A CommonMark code fence line, opening or closing: three backticks or tildes.
fence :: Text -> Bool
fence line = any (`Text.isPrefixOf` line) ["```", "~~~"]

-- | A part the block left out, as opposed to text it wrote that does not read.
omission :: BlockError -> Bool
omission = \case
    MissingSection _ -> True
    MissingRequirements _ -> True
    MalformedLine _ _ -> False
    StrayLine _ -> False
    UnratedFinding _ -> False
    RepeatedRequirement _ -> False
    UnlistedRequirement _ -> False

-- | One item of a 'Concern': what does not read, with the line as written.
renderBlockError :: BlockError -> Text
renderBlockError = \case
    MissingSection section -> "No " <> code (headingText section) <> " section."
    MalformedLine section line -> "Unread under " <> code (headingText section) <> ": " <> line
    StrayLine line -> "Unread above every section: " <> line
    UnratedFinding header ->
        "No severity read, the finding kept as Minor for triage to rate: " <> header
    RepeatedRequirement rid ->
        requirementIdText rid <> " has more than one verdict: the first counts."
    UnlistedRequirement rid ->
        "A verdict on " <> requirementIdText rid <> ", which the slot does not list."
    MissingRequirements missing ->
        "No verdict on "
            <> Text.intercalate ", " (map requirementIdText (Set.toList missing))
            <> "."
  where
    code text = "`" <> text <> "`"

{- | The block as 'parseBlock' reads it back, with no error. A clean review writes @none@; the Requirements section is left out when it
holds no verdict.
-}
renderBlock :: ReviewBlock -> Text
renderBlock block =
    Text.unlines
        ( headingText Coverage
            : map pathText block.coverage
                <> [headingText Findings]
                <> findingLines
                <> requirementLines
        )
  where
    findingLines = case block.findings of
        [] -> ["none"]
        findings -> concatMap (renderFinding localId) findings
    requirementLines
        | Map.null block.requirements = []
        | otherwise =
            headingText Requirements : map renderVerdict (Map.toList block.requirements)
    renderVerdict (rid, (judgement, why)) =
        Text.unwords [requirementIdText rid, judgementLabel judgement, nonBlankText why]

-- | A finding's number as its hand-back spells it: @F2@.
localId :: FindingNo -> Text
localId = ("F" <>) . findingNoText

{- | The header, its id as the given renderer spells it, then the why and
the fix indented three spaces.
-}
renderFinding :: (i -> Text) -> Finding i -> [Text]
renderFinding idText finding =
    [ Text.unwords
        [ idText finding.id
        , locationText finding.location
        , severityText finding.severity
        , nonBlankText finding.title
        ]
    , "   " <> nonBlankText finding.why
    , "   Fix: " <> nonBlankText finding.fix
    ]

-- | A filled-in block, for the bar to paste as the shape a reviewer writes.
exampleBlock :: ReviewBlock
exampleBlock =
    ReviewBlock
        { coverage = [checked, other]
        , findings =
            [ Finding
                { id = known (findingNoFrom 1)
                , location = atLine checked (known (lineFrom 42))
                , severity = Major
                , title = text "A blank name no longer falls back to the default"
                , why =
                    text
                        "Confirmed: the new arm matches only a missing name, so a blank one reaches the last arm and throws."
                , fix = text "Match a blank name in the fallback arm again."
                }
            ]
        , requirements =
            Map.fromList
                [ (firstId, (Met, text "The command prints the new block."))
                ,
                    ( nextAfter firstId
                    , (NotMet, text "A blank name throws, where it should fall back.")
                    )
                ]
        }
  where
    checked = known (parsePath "src/name.ts")
    other = known (parsePath "src/name.test.ts")
    text = knownNonBlank
    known :: Maybe a -> a
    known = fromMaybe (error "the example block's parts parse")
