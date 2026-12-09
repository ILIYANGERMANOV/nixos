{- | The block a reviewer's hand-back carries between line 1 and its
trailers: the files it covered, its findings and its requirement verdicts.
'exampleBlock' shows the shape.
-}
module State.Review.Handback (
    ReviewBlock (..),
    BlockError (..),
    Section (..),
    parseBlock,
    renderBlockError,
    renderBlock,
    renderFinding,
    exampleBlock,
) where

import Control.Applicative ((<|>))
import Control.Monad (guard)
import Data.Char (isAlphaNum, isDigit, isLetter, isSpace)
import Data.Either (partitionEithers)
import Data.List (find)
import Data.Map.Strict (Map)
import Data.Map.Strict qualified as Map
import Data.Maybe (fromMaybe, listToMaybe, mapMaybe)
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
    parseNonBlank,
 )

{- | What one reviewer's hand-back says: the files it covered, its findings
keyed by their local @F<k>@, the finding bullets it could not read, and a
verdict with its reason on each requirement its slot lists.
-}
data ReviewBlock = ReviewBlock
    { coverage :: [Path]
    , findings :: [Finding FindingNo]
    , dropped :: [Text]
    -- ^ Each bullet under Findings that reads as no finding, its lines as written.
    , requirements :: Map RequirementId (Judgement, NonBlank)
    }
    deriving stock (Eq, Show)

-- | Why a block does not parse: each one the reviewer fixes on its retry.
data BlockError
    = MissingSection Section
    | -- | A line its section's grammar does not fit, kept as written.
      MalformedLine Section Text
    | RepeatedRequirement RequirementId
    | UnlistedRequirement RequirementId
    | MissingRequirements (Set RequirementId)
    deriving stock (Eq, Show)

data Section = Coverage | Findings | Requirements
    deriving stock (Eq, Show, Enum, Bounded)

{- | The block in a hand-back, given the diff's files and the requirements
the reviewer's slot lists. It tolerates what reviewers write around it:

* Lines before @## Coverage@, line 1 and an opening code fence among them,
  are skipped, and so are blank lines.
* A code fence line under Findings is skipped, so @## Requirements@ after
  a closing fence still reads.
* A finding header may be a CommonMark bullet, @- F1@, @* F1@ or @+ F1@, or
  bold, @**F1**@.
* A finding's place reads leniently ('readLocation'): a line range, a
  GitHub anchor, backticks, or a path whose lines do not read.
* A finding bullet with no severity, title, why or @Fix:@ line is kept
  with a neutral stand-in for each ('findingOf'). One with no path-like
  place reads as no finding: it is dropped and kept as written, so the
  others stand.
* A finding in a file @## Coverage@ does not list is kept, and a number
  given again is taken anew past the highest ('renumbered').
* A verdict's reason loses a dash or a colon before it: @R1 Met - why@.
* A path loses git's @a/@ or @b/@ diff prefix, unless the path as written
  is a diff file.
* Under Findings or Requirements, an unindented line that opens with no
  @F<k>@ or @R<n>@ ends the block: the trailers, which so never join a
  finding. A line after it that still looks like a finding header,
  @1. F2@ or @### F2@, is refused, so no finding drops silently.
* @none@, or no line at all, under Findings is a clean review.
* With no requirement listed, the Requirements section is ignored, present
  or not. With some listed, each must have its verdict, and no other may.
-}
parseBlock ::
    Set Path -> Set RequirementId -> Text -> Either BlockError ReviewBlock
parseBlock diffFiles listed raw = do
    afterCoverage <- under Coverage (map Text.stripEnd (Text.lines raw))
    let (coverageLines, atFindings) = break (heading Findings) afterCoverage
    afterFindings <- under Findings atFindings
    coverage <- traverse coveragePath (filter (not . Text.null) coverageLines)
    (bullets, afterList) <-
        findingsIn (Set.union diffFiles (Set.fromList coverage)) afterFindings
    maybe
        (Right ())
        (Left . MalformedLine Findings)
        (find looksLikeFinding afterList)
    let (dropped, written) = partitionEithers bullets
        findings =
            renumbered
                (map (\f -> f {location = onPath (unprefixed diffFiles) f.location}) written)
    requirements <- requirementsIn listed afterList
    pure ReviewBlock {coverage, findings, dropped, requirements}
  where
    coveragePath line =
        maybe
            (Left (MalformedLine Coverage line))
            (Right . unprefixed diffFiles)
            (parsePath line)
    onPath f = \case
        InFile file -> InFile (f file)
        AtLines file lines' -> AtLines (f file) lines'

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

-- | The lines after a section's first heading.
under :: Section -> [Text] -> Either BlockError [Text]
under section lines' = case break (heading section) lines' of
    (_, _ : after) -> Right after
    (_, []) -> Left (MissingSection section)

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

{- | The finding bullets up to the first line that is not one, each read as
a finding or kept as written, and the lines after them.
-}
findingsIn ::
    Set Path ->
    [Text] ->
    Either BlockError ([Either Text (Finding FindingNo)], [Text])
findingsIn known = \case
    [] -> Right ([], [])
    line : rest
        | Text.null line || isNone line || fence line -> findingsIn known rest
        | indented line -> Left (MalformedLine Findings line)
        | Just header <- findingHeader line -> do
            let (body, after) = span (\l -> Text.null l || indented l) rest
                bullet =
                    maybe
                        (Left (Text.stripEnd (Text.unlines (line : body))))
                        Right
                        (findingOf known header (filter (not . Text.null) (map Text.strip body)))
            (others, left) <- findingsIn known after
            pure (bullet : others, left)
        | otherwise -> Right ([], line : rest)

{- | The header as @F<k> ...@, from @F1@, a CommonMark bullet (@- F1@,
@* F1@, @+ F1@) or bold (@**F1**@).
-}
findingHeader :: Text -> Maybe Text
findingHeader line = do
    let unbulleted =
            maybe
                line
                Text.stripStart
                (listToMaybe (mapMaybe (`Text.stripPrefix` line) ["- ", "* ", "+ "]))
        (k, afterK) = word unbulleted
        header =
            maybe unbulleted (<> afterK) (Text.stripPrefix "**" k >>= Text.stripSuffix "**")
    guard (numbered 'F' header)
    pure header

{- | A line a reviewer meant as a finding header: its first word with a
letter, markup around it trimmed, is @F<k>@ in any case. @1. F1@, @### F1@,
@`F1`@ and @f1@ all are.
-}
looksLikeFinding :: Text -> Bool
looksLikeFinding line = case filter (Text.any isLetter) (Text.words line) of
    first : _ -> numbered 'F' (Text.toUpper (Text.dropAround (not . isAlphaNum) first))
    [] -> False

{- | One finding from its header, @F<k> <place> <Severity> <title>@, and its
indented lines: the why, then the @Fix:@ line. A further line goes on with
the one above it. Only a header with no path-like word reads as no
finding: a part left out takes a neutral stand-in triage corrects, so no
finding is lost. The place is the first path-like word ('pathLike'). The
severity is the word after it, else a severity word before it, else Minor;
the other words make the title, and a missing title is the header as
written; a missing why or fix says so.
-}
findingOf :: Set Path -> Text -> [Text] -> Maybe (Finding FindingNo)
findingOf known header body = do
    let (k, afterK) = word header
    no <- Text.stripPrefix "F" k >>= parseFindingNo
    (before, location, after) <- splitAtFirst place (Text.words afterK)
    let (severity, titleWords) = case after of
            rated : rest | Just given <- severityWord rated -> (given, before <> rest)
            _ -> case splitAtFirst severityWord before of
                Just (pre, given, post) -> (given, pre <> post <> after)
                Nothing -> (Minor, before <> after)
    title <- parseNonBlank (Text.unwords titleWords) <|> parseNonBlank header
    pure
        Finding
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
  where
    (whyLines, fixLines) = break (Text.isPrefixOf "fix:" . Text.toLower) body
    joined = parseNonBlank . Text.strip . Text.unwords
    place written = do
        location <- readLocation written
        guard (pathLike known (locationPath location))
        pure location
    locationPath = \case
        InFile file -> file
        AtLines file _ -> file
    severityWord = parseSeverity . Text.dropAround (not . isAlphaNum)

{- | A path a reviewer meant as one: it holds a @/@ or a @.@ before its last
character, or names a diff or Coverage file, such as @Justfile@. A word
such as @Major@ or @Typo@ is none, and nor is a sentence's last word.
-}
pathLike :: Set Path -> Path -> Bool
pathLike known file =
    Set.member file known
        || Text.any (== '/') written
        || Text.any (== '.') (Text.dropEnd 1 written)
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

-- | The verdicts, checked against the listed ids.
requirementsIn ::
    Set RequirementId ->
    [Text] ->
    Either BlockError (Map RequirementId (Judgement, NonBlank))
requirementsIn listed lines'
    | Set.null listed = Right Map.empty
    | otherwise = do
        verdicts <- case lines' of
            first : rest | heading Requirements first -> verdictsIn rest
            _ -> Right []
        let byId = Map.fromList verdicts
            missing = Set.difference listed (Map.keysSet byId)
        maybe (Right ()) (Left . RepeatedRequirement) (firstRepeated (map fst verdicts))
        case Set.lookupMin (Set.difference (Map.keysSet byId) listed) of
            Just unlisted -> Left (UnlistedRequirement unlisted)
            Nothing
                | Set.null missing -> Right byId
                | otherwise -> Left (MissingRequirements missing)

-- | The verdicts up to the first line that is not one.
verdictsIn ::
    [Text] -> Either BlockError [(RequirementId, (Judgement, NonBlank))]
verdictsIn = \case
    [] -> Right []
    line : rest
        | Text.null line -> verdictsIn rest
        | numbered 'R' line -> (:) <$> verdictOf line <*> verdictsIn rest
        | otherwise -> Right []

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
    -- What reviewers put between the label and the reason: @Met - why@, @Met: why@.
    separators = ['-', '–', '—', ':'] :: [Char]
    -- The label in any case, then a space or a colon: @Met@ never reads as @Metric@.
    afterLabel label = case Text.splitAt (Text.length label) (Text.stripStart afterId) of
        (front, rest)
            | Text.toLower front == Text.toLower label
            , Just (next, why) <- Text.uncons rest
            , next == ' ' || next == ':' ->
                Just why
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

isNone :: Text -> Bool
isNone line = Text.toLower line == "none"

firstRepeated :: (Ord a) => [a] -> Maybe a
firstRepeated = go Set.empty
  where
    go seen = \case
        [] -> Nothing
        x : rest
            | Set.member x seen -> Just x
            | otherwise -> go (Set.insert x seen) rest

-- | What a reviewer reads on its retry: what is wrong, then the shape to write.
renderBlockError :: BlockError -> Text
renderBlockError = \case
    MissingSection section ->
        "The block has no " <> code (headingText section) <> " line. " <> shape section
    MalformedLine section line ->
        "This line under "
            <> code (headingText section)
            <> " does not fit: \""
            <> line
            <> "\". "
            <> shape section
    RepeatedRequirement rid ->
        requirementIdText rid <> " has two verdicts. Give each listed requirement one."
    UnlistedRequirement rid ->
        requirementIdText rid
            <> " is not a requirement your slot lists. Judge only the listed ones."
    MissingRequirements missing ->
        "No verdict on "
            <> Text.intercalate ", " (map requirementIdText (Set.toList missing))
            <> ". "
            <> shape Requirements
  where
    code text = "`" <> text <> "`"
    shape = \case
        Coverage ->
            "Under `## Coverage`, write each file you read as its repo path, one per line, with no bullet or backticks."
        Findings ->
            "Under `## Findings`, write each finding as `F<k> <path>[:<line>[-<end>]] <Severity> <title>`, Severity one of "
                <> Text.intercalate ", " (map severityText [minBound .. maxBound])
                <> ", then its why and its `Fix:` line indented. Write `none` for no finding. Keep every finding in that one list."
        Requirements ->
            "Under `## Requirements`, write one line per listed requirement: `R<n> "
                <> Text.intercalate "|" (map judgementLabel [minBound .. maxBound])
                <> " <reason>`."

{- | The block as 'parseBlock' reads it back, its dropped bullets left out. A
clean review writes @none@; the Requirements section is left out when it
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
                        "The new arm matches only a missing name, so a blank one reaches the last arm and throws."
                , fix = text "Match a blank name in the fallback arm again."
                }
            ]
        , dropped = []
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
