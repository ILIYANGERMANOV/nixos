{- | The block a reviewer's hand-back carries between line 1 and its
trailers: the files it covered, its findings and its requirement verdicts.
'exampleBlock' shows the shape.
-}
module State.Review.Handback (
    ReviewBlock (..),
    BlockError (..),
    blockErrorText,
    Section (..),
    parseBlock,
    renderBlock,
    exampleBlock,
) where

import Data.Char (isDigit, isSpace)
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
    findingNoFrom,
    findingNoText,
    lineFrom,
    locationText,
    parseFindingNo,
    parseLocation,
    parsePath,
    parseSeverity,
    pathText,
    severityText,
 )
import State.Step.Artifact (
    Judgement (..),
    NonBlank,
    judgementLabel,
    nonBlankText,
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

-- | Why a block does not parse: each one the reviewer fixes on its retry.
data BlockError
    = MissingSection Section
    | -- | A line its section's grammar does not fit, kept as written.
      MalformedLine Section Text
    | -- | A finding with no why, or no @Fix:@ line.
      IncompleteFinding FindingNo
    | RepeatedFinding FindingNo
    | OutsideCoverage FindingNo Path
    | RepeatedRequirement RequirementId
    | UnlistedRequirement RequirementId
    | MissingRequirements (Set RequirementId)
    deriving stock (Eq, Show)

data Section = Coverage | Findings | Requirements
    deriving stock (Eq, Show, Enum, Bounded)

-- | One plain sentence a reviewer reads to fix its block.
blockErrorText :: BlockError -> Text
blockErrorText = \case
    MissingSection section -> "The block has no " <> headingText section <> " heading."
    MalformedLine section line ->
        "This line under " <> headingText section <> " does not fit its form: " <> line
    IncompleteFinding no -> "Finding " <> local no <> " needs a why and a Fix: line."
    RepeatedFinding no -> "Finding " <> local no <> " appears twice."
    OutsideCoverage no path ->
        "Finding "
            <> local no
            <> " is in "
            <> pathText path
            <> ", which Coverage does not list."
    RepeatedRequirement rid -> "Requirement " <> requirementIdText rid <> " has two verdicts."
    UnlistedRequirement rid ->
        "Requirement " <> requirementIdText rid <> " is not one your slot lists."
    MissingRequirements missing ->
        "These requirements need a verdict: "
            <> Text.unwords (map requirementIdText (Set.toList missing))
            <> "."
  where
    local no = "F" <> findingNoText no

{- | The block in a hand-back, given the requirements the reviewer's slot
lists. It tolerates what reviewers write around it:

* Lines before @## Coverage@, line 1 and an opening code fence among them,
  are skipped, and so are blank lines.
* Under Findings or Requirements, an unindented line that opens with no
  @F<k>@ or @R<n>@ ends the block: a closing code fence, or the trailers,
  which so never join a finding.
* @none@, or no line at all, under Findings is a clean review.
* With no requirement listed, the Requirements section is ignored, present
  or not. With some listed, each must have its verdict, and no other may.
-}
parseBlock :: Set RequirementId -> Text -> Either BlockError ReviewBlock
parseBlock listed raw = do
    afterCoverage <- under Coverage (map Text.stripEnd (Text.lines raw))
    let (coverageLines, atFindings) = break (heading Findings) afterCoverage
    afterFindings <- under Findings atFindings
    coverage <- traverse coveragePath (filter (not . Text.null) coverageLines)
    (findings, afterList) <- findingsIn afterFindings
    maybe (Right ()) (Left . RepeatedFinding) (firstRepeated (map (.id) findings))
    maybe (Right ()) Left (listToMaybe (mapMaybe (outside coverage) findings))
    requirements <- requirementsIn listed afterList
    pure ReviewBlock {coverage, findings, requirements}
  where
    coveragePath line = maybe (Left (MalformedLine Coverage line)) Right (parsePath line)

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

-- | A finding whose file the reviewer did not list as covered.
outside :: [Path] -> Finding FindingNo -> Maybe BlockError
outside coverage finding
    | path `elem` coverage = Nothing
    | otherwise = Just (OutsideCoverage finding.id path)
  where
    path = case finding.location of
        InFile file -> file
        AtLine file _ -> file

-- | The findings up to the first line that is not one, and the lines after them.
findingsIn :: [Text] -> Either BlockError ([Finding FindingNo], [Text])
findingsIn = \case
    [] -> Right ([], [])
    line : rest
        | Text.null line || isNone line -> findingsIn rest
        | indented line -> Left (MalformedLine Findings line)
        | numbered 'F' line -> do
            let (body, after) = span (\l -> Text.null l || indented l) rest
            finding <- findingOf line (filter (not . Text.null) (map Text.strip body))
            (others, left) <- findingsIn after
            pure (finding : others, left)
        | otherwise -> Right ([], line : rest)

{- | One finding from its header, @F<k> <place> <Severity> <title>@, and its
indented lines: the why, then the @Fix:@ line. A further line goes on with
the one above it.
-}
findingOf :: Text -> [Text] -> Either BlockError (Finding FindingNo)
findingOf header body = case headerOf of
    Nothing -> Left (MalformedLine Findings header)
    Just (no, location, severity, title) -> maybe (Left (IncompleteFinding no)) Right $ do
        why <- joined whyLines
        fix <- case fixLines of
            fixLine : more -> joined (Text.drop (Text.length "Fix:") fixLine : more)
            [] -> Nothing
        pure Finding {id = no, location, severity, title, why, fix}
  where
    headerOf = do
        let (k, afterK) = word header
            (place, afterPlace) = word afterK
            (rated, title) = word afterPlace
        (,,,)
            <$> (Text.stripPrefix "F" k >>= parseFindingNo)
            <*> parseLocation place
            <*> parseSeverity rated
            <*> parseNonBlank (Text.strip title)
    (whyLines, fixLines) = break (Text.isPrefixOf "fix:" . Text.toLower) body
    joined = parseNonBlank . Text.strip . Text.unwords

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
    reason <- parseNonBlank (Text.strip why)
    pure (requirement, (judgement, reason))
  where
    (rid, afterId) = word line
    -- The label in any case, then a space: @Met@ never reads as @Metric@.
    afterLabel label = case Text.splitAt (Text.length label) (Text.stripStart afterId) of
        (front, rest)
            | Text.toLower front == Text.toLower label
            , Just (' ', why) <- Text.uncons rest ->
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

{- | The block as 'parseBlock' reads it back. A clean review writes @none@;
the Requirements section is left out when it holds no verdict.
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
        findings -> concatMap renderFinding findings
    requirementLines
        | Map.null block.requirements = []
        | otherwise =
            headingText Requirements : map renderVerdict (Map.toList block.requirements)
    renderVerdict (rid, (judgement, why)) =
        Text.unwords [requirementIdText rid, judgementLabel judgement, nonBlankText why]

-- | The header, then the why and the fix indented three spaces.
renderFinding :: Finding FindingNo -> [Text]
renderFinding finding =
    [ Text.unwords
        [ "F" <> findingNoText finding.id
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
                , location = AtLine checked (known (lineFrom 42))
                , severity = Major
                , title = text "A blank name no longer falls back to the default"
                , why =
                    text
                        "The new arm matches only a missing name, so a blank one reaches the last arm and throws."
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
    text = known . parseNonBlank
    known :: Maybe a -> a
    known = fromMaybe (error "the example block's parts parse")
