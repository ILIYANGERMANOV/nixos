-- | A reviewer's hand-back block: what it reads, what it refuses, and its round trip.
module State.Review.HandbackSpec (spec) where

import Data.Map.Strict qualified as Map
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as Text
import Hedgehog (Gen, evalEither, forAll, tripping, (===))
import Hedgehog.Gen qualified as Gen
import Hedgehog.Range qualified as Range
import State.Requirement.Id (RequirementId)
import State.Review.Finding (
    Finding (..),
    FindingNo,
    Location (..),
    Path,
    Severity (..),
    atLine,
    findingNoText,
    pathText,
    spanning,
 )
import State.Review.FindingGen (
    genFinding,
    genFindingNo,
    genLines,
    genPath,
    genReviewText,
 )
import State.Review.Fixtures (line, no, path, rid, text)
import State.Review.Handback (
    BlockError (..),
    ReviewBlock (..),
    Section (..),
    exampleBlock,
    parseBlock,
    renderBlock,
    renderBlockError,
 )
import State.Run.EventGen (genRequirementId)
import State.Step.Artifact (Judgement (..))
import Test.Hspec (Spec, describe, it, shouldBe)
import Test.Hspec.Hedgehog (hedgehog)

spec :: Spec
spec = describe "State.Review.Handback" $ do
    describe "parseBlock" $ do
        it "reads coverage, a finding and the listed requirements' verdicts" $
            parseBlock diff (ids ["R1", "R2"]) (handback (coverage <> finding <> verdicts))
                `shouldBe` Right
                    ReviewBlock
                        { coverage = [path "src/a.ts", path "src/b.ts"]
                        , findings = [blankName]
                        , dropped = []
                        , requirements =
                            Map.fromList
                                [ (rid "R1", (Met, text "The command prints the block."))
                                , (rid "R2", (NotMet, text "A blank name throws."))
                                ]
                        }

        it "reads a block wrapped in a code fence" $
            parseBlock
                diff
                none
                (Text.unlines (["READY", "```text"] <> coverage <> finding <> ["```"]))
                `shouldBe` Right (clean [blankName])

        it "reads none, or no line at all, under Findings as a clean review" $
            map
                ( parseBlock diff (ids ["R1"])
                    . handback
                    . (coverage <>)
                    . (<> ["## Requirements", "R1 Met Done."])
                )
                [["## Findings", "none"], ["## Findings", "None"], ["## Findings"]]
                `shouldBe` replicate
                    3
                    (Right (clean []) {requirements = Map.fromList [(rid "R1", (Met, text "Done."))]})

        it "reads the severity and the verdict in any case" $
            parseBlock
                diff
                (ids ["R1"])
                ( handback
                    ( coverage
                        <> [ "## Findings"
                           , "F1 src/a.ts:42 major A blank name throws"
                           , "   Why."
                           , "   fix: Fall back."
                           ]
                        <> ["## Requirements", "R1 not MET A blank name throws."]
                    )
                )
                `shouldBe` Right
                    ReviewBlock
                        { coverage = [path "src/a.ts", path "src/b.ts"]
                        , findings =
                            [ Finding
                                { id = no 1
                                , location = atLine (path "src/a.ts") (line 42)
                                , severity = Major
                                , title = text "A blank name throws"
                                , why = text "Why."
                                , fix = text "Fall back."
                                }
                            ]
                        , dropped = []
                        , requirements = Map.fromList [(rid "R1", (NotMet, text "A blank name throws."))]
                        }

        it "joins a why or a fix written over several lines" $
            parseBlock
                diff
                none
                ( handback
                    ( coverage
                        <> [ "## Findings"
                           , "F1 src/b.ts Minor Long"
                           , "   One"
                           , "   two."
                           , "   Fix: Three"
                           , "   four."
                           ]
                    )
                )
                `shouldBe` Right
                    ( clean
                        [ Finding
                            { id = no 1
                            , location = InFile (path "src/b.ts")
                            , severity = Minor
                            , title = text "Long"
                            , why = text "One two."
                            , fix = text "Three four."
                            }
                        ]
                    )

        it "stops at the trailers, which never join a finding" $
            parseBlock
                diff
                none
                ( handback
                    (coverage <> finding <> ["Gap: harness tool papercut slow", "   indented"])
                )
                `shouldBe` Right (clean [blankName])

        it "ignores the Requirements section when the slot lists none" $
            map
                (parseBlock diff none . handback . ((coverage <> finding) <>))
                [ ["## Requirements", "none"]
                , ["## Requirements"]
                , ["## Requirements", "R1 Met Invented.", "R2 Maybe malformed"]
                ]
                `shouldBe` replicate 3 (Right (clean [blankName]))

        it "refuses a requirement the slot does not list" $
            parseBlock diff (ids ["R1"]) (handback (coverage <> finding <> verdicts))
                `shouldBe` Left (UnlistedRequirement (rid "R2"))

        it "refuses a listed requirement left out, or a section missing" $
            map
                (parseBlock diff (ids ["R1", "R2", "R3"]) . handback)
                [coverage <> finding <> verdicts, coverage <> finding]
                `shouldBe` [ Left (MissingRequirements (ids ["R3"]))
                           , Left (MissingRequirements (ids ["R1", "R2", "R3"]))
                           ]

        it "refuses a requirement given twice" $
            parseBlock
                diff
                (ids ["R1", "R2"])
                (handback (coverage <> finding <> verdicts <> ["R1 Unverified Again."]))
                `shouldBe` Left (RepeatedRequirement (rid "R1"))

        it "refuses a verdict word it does not know" $
            parseBlock
                diff
                (ids ["R1"])
                (handback (coverage <> finding <> ["## Requirements", "R1 Partly met"]))
                `shouldBe` Left (MalformedLine Requirements "R1 Partly met")

        it "strips a dash or a colon a reviewer puts before a verdict's reason" $
            map
                ( parseBlock diff (ids ["R1"])
                    . handback
                    . ((coverage <> finding <> ["## Requirements"]) <>)
                    . pure
                )
                [ "R1 Met — The command prints the block."
                , "R1 Met - The command prints the block."
                , "R1 Met – The command prints the block."
                , "R1 Met: The command prints the block."
                ]
                `shouldBe` replicate
                    4
                    ( Right
                        (clean [blankName])
                            { requirements =
                                Map.fromList [(rid "R1", (Met, text "The command prints the block."))]
                            }
                    )

        it "keeps a finding in a file outside its coverage" $
            parseBlock
                diff
                none
                ( handback
                    (coverage <> ["## Findings", "F1 src/c.ts:3 Nit Typo", "   Why.", "   Fix: Fix."])
                )
                `shouldBe` Right
                    ( clean
                        [ Finding
                            { id = no 1
                            , location = atLine (path "src/c.ts") (line 3)
                            , severity = Nit
                            , title = text "Typo"
                            , why = text "Why."
                            , fix = text "Fix."
                            }
                        ]
                    )

        it "drops a bullet with no path, as written, and keeps the others" $
            parseBlock
                diff
                none
                ( handback
                    (coverage <> finding <> ["F2 :3 Major No path", "   Why.", "   Fix: Fix."])
                )
                `shouldBe` Right
                    (clean [blankName]) {dropped = ["F2 :3 Major No path\n   Why.\n   Fix: Fix."]}

        it "keeps a bullet with no severity word as Minor, the word starting its title" $
            parseBlock
                diff
                none
                (handback (coverage <> withHeader "F1 src/a.ts:42 Critical Bad"))
                `shouldBe` Right
                    (clean [blankName {severity = Minor, title = text "Critical Bad"}])

        it "reads a severity word written before the place" $
            map
                (parseBlock diff none . handback . (coverage <>) . withHeader)
                [ "F1 Major src/a.ts:42 A blank name no longer falls back"
                , "F1 **Major** src/a.ts:42 A blank name no longer falls back"
                ]
                `shouldBe` replicate 2 (Right (clean [blankName]))

        it "drops a bullet whose place is no path-like word, as written" $
            parseBlock
                diff
                none
                ( handback
                    (coverage <> ["## Findings", "F1 Typo in name", "   Why.", "   Fix: Fix."])
                )
                `shouldBe` Right ((clean []) {dropped = ["F1 Typo in name\n   Why.\n   Fix: Fix."]})

        it "takes a place with no dot or slash when it names a diff or Coverage file" $
            map
                ( \(diffFiles, files) ->
                    parseBlock
                        diffFiles
                        none
                        ( handback
                            (files <> ["## Findings", "F1 Justfile Nit Typo", "   Why.", "   Fix: Fix."])
                        )
                )
                [ (Set.insert (path "Justfile") diff, coverage)
                , (diff, coverage <> ["Justfile"])
                ]
                `shouldBe` [ Right (clean [typo {location = InFile (path "Justfile")}])
                           , Right
                                ( (clean [typo {location = InFile (path "Justfile")}])
                                    { coverage = [path "src/a.ts", path "src/b.ts", path "Justfile"]
                                    }
                                )
                           ]

        it "keeps a bullet with no title under its header as written" $
            parseBlock diff none (handback (coverage <> withHeader "F1 src/a.ts:42 Major"))
                `shouldBe` Right (clean [blankName {title = text "F1 src/a.ts:42 Major"}])

        it "keeps a bullet with no why or no Fix line, saying the reviewer gave none" $
            map
                (parseBlock diff none . handback . (coverage <>) . ("## Findings" :))
                [["F1 src/a.ts Nit Typo", "   Fix: Fix."], ["F1 src/a.ts Nit Typo", "   Why."]]
                `shouldBe` map
                    (Right . clean . pure)
                    [ typo {why = text "The reviewer gave no why."}
                    , typo {fix = text "The reviewer gave no fix."}
                    ]

        it "reads a finding cited as a line range, however the reviewer spells it" $
            map
                (parseBlock diff none . handback . (coverage <>) . withHeader)
                [ "F1 src/a.ts:42-44 Major A blank name no longer falls back"
                , "F1 src/a.ts:44-42 Major A blank name no longer falls back"
                , "F1 src/a.ts:42–44 Major A blank name no longer falls back"
                , "F1 src/a.ts#L42-L44 Major A blank name no longer falls back"
                , "F1 `src/a.ts:42-44` Major A blank name no longer falls back"
                ]
                `shouldBe` replicate
                    5
                    ( Right
                        ( clean
                            [ blankName {location = AtLines (path "src/a.ts") (spanning (line 42) (line 44))}
                            ]
                        )
                    )

        it "keeps a finding whose lines do not read, at its whole file" $
            parseBlock
                diff
                none
                ( handback
                    ( coverage
                        <> withHeader "F1 src/a.ts:42:7 Major A blank name no longer falls back"
                    )
                )
                `shouldBe` Right (clean [blankName {location = InFile (path "src/a.ts")}])

        it
            "keeps every bullet: one with a path-like place as a finding, the rest dropped as written"
            . hedgehog
            $ do
                block <- forAll genBlock
                junk <- forAll (Gen.list (Range.linear 0 3) genJunk)
                incomplete <- forAll (Gen.list (Range.linear 0 3) genIncomplete)
                bullets <- forAll (Gen.shuffle (junk <> incomplete))
                let (above, requirementLines) = break (== "## Requirements") (Text.lines (renderBlock block))
                    written = length block.findings
                read' <-
                    evalEither
                        (readBack block (Text.unlines (above <> concat bullets <> requirementLines)))
                read'.dropped === map (Text.intercalate "\n") (filter (`elem` junk) bullets)
                take written read'.findings === block.findings
                length read'.findings === written + length incomplete

        it "renumbers a finding number given again past the highest one" $
            parseBlock
                diff
                none
                ( handback
                    ( coverage
                        <> finding
                        <> drop 1 finding
                        <> drop 1 (withHeader "F3 src/b.ts Nit Other")
                    )
                )
                `shouldBe` Right
                    ( clean
                        [ blankName
                        , blankName {id = no 4}
                        , blankName
                            { id = no 3
                            , location = InFile (path "src/b.ts")
                            , severity = Nit
                            , title = text "Other"
                            }
                        ]
                    )

        it "strips git's a/ and b/ prefixes from paths that are not diff files" $
            parseBlock
                diff
                none
                ( handback
                    ( ["## Coverage", "a/src/a.ts", "b/src/b.ts"]
                        <> withHeader "F1 b/src/a.ts:42 Major A blank name no longer falls back"
                    )
                )
                `shouldBe` Right (clean [blankName])

        it "keeps an a/ path that is a diff file" $
            parseBlock
                (Set.fromList [path "a/b.ts"])
                none
                ( handback
                    [ "## Coverage"
                    , "a/b.ts"
                    , "## Findings"
                    , "F1 a/b.ts Nit Typo"
                    , "   Why."
                    , "   Fix: Fix."
                    ]
                )
                `shouldBe` Right
                    ReviewBlock
                        { coverage = [path "a/b.ts"]
                        , findings =
                            [ Finding
                                { id = no 1
                                , location = InFile (path "a/b.ts")
                                , severity = Nit
                                , title = text "Typo"
                                , why = text "Why."
                                , fix = text "Fix."
                                }
                            ]
                        , dropped = []
                        , requirements = Map.empty
                        }

        it "reads a finding header bulleted or in bold" $
            map
                (parseBlock diff none . handback . (coverage <>) . withHeader)
                [ "- F1 src/a.ts:42 Major A blank name no longer falls back"
                , "* F1 src/a.ts:42 Major A blank name no longer falls back"
                , "+ F1 src/a.ts:42 Major A blank name no longer falls back"
                , "**F1** src/a.ts:42 Major A blank name no longer falls back"
                ]
                `shouldBe` replicate 4 (Right (clean [blankName]))

        it "refuses a line that looks like a finding header, never dropping it" $
            map
                (parseBlock diff none . handback . (coverage <>) . withHeader)
                [ "1. F1 src/a.ts:42 Major A blank name no longer falls back"
                , "### F1 src/a.ts:42 Major A blank name no longer falls back"
                , "`F1` src/a.ts:42 Major A blank name no longer falls back"
                , "f1 src/a.ts:42 Major A blank name no longer falls back"
                ]
                `shouldBe` [ Left
                                ( MalformedLine
                                    Findings
                                    "1. F1 src/a.ts:42 Major A blank name no longer falls back"
                                )
                           , Left
                                ( MalformedLine
                                    Findings
                                    "### F1 src/a.ts:42 Major A blank name no longer falls back"
                                )
                           , Left
                                ( MalformedLine
                                    Findings
                                    "`F1` src/a.ts:42 Major A blank name no longer falls back"
                                )
                           , Left
                                (MalformedLine Findings "f1 src/a.ts:42 Major A blank name no longer falls back")
                           ]

        it "refuses a finding that a line of prose cut off from the list" $
            parseBlock
                diff
                none
                ( handback
                    ( coverage
                        <> finding
                        <> ["Some prose.", "F2 src/b.ts Nit Typo", "   Why.", "   Fix: Fix."]
                    )
                )
                `shouldBe` Left (MalformedLine Findings "F2 src/b.ts Nit Typo")

        it "reads the findings and verdicts around a code fence" $
            map
                ( \fence ->
                    parseBlock
                        diff
                        (ids ["R1", "R2"])
                        (handback (coverage <> finding <> [fence, ""] <> verdicts <> [fence]))
                )
                ["```", "~~~"]
                `shouldBe` replicate
                    2
                    ( Right
                        (clean [blankName])
                            { requirements =
                                Map.fromList
                                    [ (rid "R1", (Met, text "The command prints the block."))
                                    , (rid "R2", (NotMet, text "A blank name throws."))
                                    ]
                            }
                    )

        it "refuses a block with no Coverage or no Findings section" $
            map (parseBlock diff none . handback) [drop 1 finding, coverage]
                `shouldBe` [Left (MissingSection Coverage), Left (MissingSection Findings)]

    describe "renderBlock" $ do
        it "is read back as the block it renders" . hedgehog $ do
            block <- forAll genBlock
            tripping block renderBlock (readBack block)

        it "is read back when its paths carry git's a/ or b/ diff prefix" . hedgehog $ do
            block <- forAll genBlock
            prefixed <- forAll (prefixPaths (Set.fromList block.coverage) block)
            readBack block (renderBlock prefixed) === Right block

        it "renders an example the kernel reads back" $
            readBack exampleBlock (renderBlock exampleBlock) `shouldBe` Right exampleBlock

    describe "renderBlockError" $
        it "names what is wrong, then the shape to write" $
            map
                renderBlockError
                [ MalformedLine Findings "1. F1 src/a.ts Nit Typo"
                , MissingRequirements (ids ["R1", "R3"])
                ]
                `shouldBe` [ "This line under `## Findings` does not fit: \"1. F1 src/a.ts Nit Typo\". Under `## Findings`, write each finding as `F<k> <path>[:<line>[-<end>]] <Severity> <title>`, Severity one of Nit, Minor, Major, Blocker, then its why and its `Fix:` line indented. Write `none` for no finding. Keep every finding in that one list."
                           , "No verdict on R1, R3. Under `## Requirements`, write one line per listed requirement: `R<n> Met|Not met|Unverified <reason>`."
                           ]

-- | A hand-back: line 1, the block's lines, then a trailer.
handback :: [Text] -> Text
handback block = Text.unlines (["READY"] <> block <> ["Run: 0b1c"])

coverage :: [Text]
coverage = ["## Coverage", "src/a.ts", "src/b.ts"]

finding :: [Text]
finding =
    [ "## Findings"
    , "F1 src/a.ts:42 Major A blank name no longer falls back"
    , "   The new arm matches only a missing name."
    , "   Fix: Match a blank name again."
    ]

-- | 'finding' under another header line.
withHeader :: Text -> [Text]
withHeader header = "## Findings" : header : drop 2 finding

blankName :: Finding FindingNo
blankName =
    Finding
        { id = no 1
        , location = atLine (path "src/a.ts") (line 42)
        , severity = Major
        , title = text "A blank name no longer falls back"
        , why = text "The new arm matches only a missing name."
        , fix = text "Match a blank name again."
        }

-- | @F1 src/a.ts Nit Typo@, its why @Why.@ and its fix @Fix.@
typo :: Finding FindingNo
typo =
    Finding
        { id = no 1
        , location = InFile (path "src/a.ts")
        , severity = Nit
        , title = text "Typo"
        , why = text "Why."
        , fix = text "Fix."
        }

verdicts :: [Text]
verdicts =
    [ "## Requirements"
    , "R1 Met The command prints the block."
    , "R2 Not met A blank name throws."
    ]

clean :: [Finding FindingNo] -> ReviewBlock
clean findings =
    ReviewBlock
        { coverage = [path "src/a.ts", path "src/b.ts"]
        , findings
        , dropped = []
        , requirements = Map.empty
        }

none :: Set.Set RequirementId
none = Set.empty

-- | The diff's files, the ones 'coverage' lists.
diff :: Set.Set Path
diff = Set.fromList [path "src/a.ts", path "src/b.ts"]

-- | The block's text read with its own coverage as the diff's files.
readBack :: ReviewBlock -> Text -> Either BlockError ReviewBlock
readBack block =
    parseBlock (Set.fromList block.coverage) (Map.keysSet block.requirements)

{- | The block with @a/@ or @b/@ before some of its paths, never one that
makes another diff file: git's prefix on @x@ cannot be told from a diff
file @a/x@.
-}
prefixPaths :: Set.Set Path -> ReviewBlock -> Gen ReviewBlock
prefixPaths diffFiles block = do
    covered <- traverse prefixed block.coverage
    findings <-
        traverse
            (\f -> (\l -> f {location = l}) <$> relocated f.location)
            block.findings
    pure block {coverage = covered, findings}
  where
    relocated = \case
        InFile file -> InFile <$> prefixed file
        AtLines file lines' -> (`AtLines` lines') <$> prefixed file
    prefixed file =
        Gen.element
            [ written
            | prefix <- ["", "a/", "b/"]
            , let written = path (prefix <> pathText file)
            , Text.null prefix || Set.notMember written diffFiles
            ]

ids :: [Text] -> Set.Set RequirementId
ids = Set.fromList . map rid

{- | Blocks whose findings sit in covered files, each number once, with
verdicts on the requirements they list.
-}
genBlock :: Gen ReviewBlock
genBlock = do
    covered <- Gen.list (Range.linear 1 4) genPath
    numbers <- Set.toList <$> Gen.set (Range.linear 0 4) genFindingNo
    findings <-
        Gen.shuffle =<< traverse (\k -> genFinding (pure k) (placeIn covered)) numbers
    requirements <-
        Gen.map
            (Range.linear 0 4)
            ((,) <$> genRequirementId <*> ((,) <$> Gen.enumBounded <*> genReviewText))
    pure ReviewBlock {coverage = covered, findings, dropped = [], requirements}
  where
    placeIn covered =
        Gen.choice
            [InFile <$> Gen.element covered, AtLines <$> Gen.element covered <*> genLines]

-- | A finding bullet that reads as none: its header holds no path-like word.
genJunk :: Gen [Text]
genJunk = do
    header <- genHeader
    Gen.element
        [ [header <> " :3 Major No path", "   Why.", "   Fix: Fix."]
        , [header <> " #L3 Major No path", "   Why.", "   Fix: Fix."]
        , [header <> " Typo in name", "   Why.", "   Fix: Fix."]
        ]

{- | A finding bullet with a path-like place that lacks the rest, or has its
severity before the place: a severity word, a title, a why or a @Fix:@ line.
-}
genIncomplete :: Gen [Text]
genIncomplete = do
    header <- genHeader
    Gen.element
        [ [header <> " src/a.ts Critical Bad severity", "   Why.", "   Fix: Fix."]
        , [header <> " src/a.ts:3 Major", "   Why.", "   Fix: Fix."]
        , [header <> " src/a.ts:3 Major No why", "   Fix: Fix."]
        , [header <> " src/a.ts:3 Major No fix", "   Why."]
        , [header <> " Major src/a.ts:3 Severity first", "   Why.", "   Fix: Fix."]
        ]

genHeader :: Gen Text
genHeader = ("F" <>) . findingNoText <$> genFindingNo
