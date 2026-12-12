-- | A reviewer's hand-back block: what it reads, what it refuses, and its round trip.
module State.Review.HandbackSpec (spec) where

import Data.List (sortOn)
import Data.Map.Strict qualified as Map
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as Text
import Hedgehog (Gen, forAll, tripping, (/==), (===))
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
import State.Step.Artifact (
    Judgement (..),
    NonBlank,
    knownNonBlank,
    nonBlankText,
 )
import Test.Hspec (Spec, describe, it, shouldBe)
import Test.Hspec.Hedgehog (hedgehog)

spec :: Spec
spec = describe "State.Review.Handback" $ do
    describe "parseBlock" $ do
        it "reads coverage, a finding and the listed requirements' verdicts" $
            parseBlock diff (ids ["R1", "R2"]) (handback (coverage <> finding <> verdicts))
                `shouldBe` ok
                    ReviewBlock
                        { coverage = [path "src/a.ts", path "src/b.ts"]
                        , findings = [blankName]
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
                (Text.unlines (["```text"] <> coverage <> finding <> ["```"]))
                `shouldBe` ok (clean [blankName])

        it "reads none, or no line at all, under Findings as a clean review" $
            map
                ( parseBlock diff (ids ["R1"])
                    . handback
                    . (coverage <>)
                    . (<> ["## Requirements", "R1 Met Done."])
                )
                [ ["## Findings", "none"]
                , ["## Findings", "None"]
                , ["## Findings", "None."]
                , ["## Findings"]
                ]
                `shouldBe` replicate
                    4
                    (ok (clean []) {requirements = Map.fromList [(rid "R1", (Met, text "Done."))]})

        it "keeps a line under Findings that only starts with none as an error" $
            parseBlock
                diff
                none
                (handback (coverage <> ["## Findings", "None of the tests run."]))
                `shouldBe` (clean [], [MalformedLine Findings "None of the tests run."])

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
                `shouldBe` ok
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
                `shouldBe` ok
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

        it "keeps prose after the findings as an error, with its indented lines" $
            parseBlock
                diff
                none
                (handback (coverage <> finding <> ["", "Overall fine.", "   Ship it."]))
                `shouldBe` ( clean [blankName]
                           , [MalformedLine Findings "Overall fine.\n   Ship it."]
                           )

        it "keeps prose above every section as an error" $
            parseBlock
                diff
                none
                (handback (["Reviewed the auth change.", ""] <> coverage <> finding))
                `shouldBe` (clean [blankName], [StrayLine "Reviewed the auth change."])

        it
            "reads the sections in any order, a heading given again going on with its section"
            $ parseBlock
                diff
                (ids ["R1"])
                ( handback
                    ( finding
                        <> ["## Requirements", "R1 Met Done."]
                        <> ["## Coverage", "src/a.ts", "## coverage", "src/b.ts"]
                    )
                )
                `shouldBe` ok
                    (clean [blankName])
                        { requirements = Map.fromList [(rid "R1", (Met, text "Done."))]
                        }

        it "ignores the Requirements section when the slot lists none" $
            map
                (parseBlock diff none . handback . ((coverage <> finding) <>))
                [ ["## Requirements", "none"]
                , ["## Requirements"]
                , ["## Requirements", "R1 Met Invented.", "R2 Maybe malformed"]
                ]
                `shouldBe` replicate 3 (ok (clean [blankName]))

        it "keeps the listed verdicts, a verdict on an unlisted one an error" $
            parseBlock diff (ids ["R1"]) (handback (coverage <> finding <> verdicts))
                `shouldBe` ( (clean [blankName]) {requirements = Map.fromList [metR1]}
                           , [UnlistedRequirement (rid "R2")]
                           )

        it "names the listed requirements left out, or all of them with no section" $
            map
                (parseBlock diff (ids ["R1", "R2", "R3"]) . handback)
                [coverage <> finding <> verdicts, coverage <> finding]
                `shouldBe` [
                               ( (clean [blankName]) {requirements = Map.fromList [metR1, notMetR2]}
                               , [MissingRequirements (ids ["R3"])]
                               )
                           , (clean [blankName], [MissingRequirements (ids ["R1", "R2", "R3"])])
                           ]

        it "keeps the first of a requirement's verdicts, the next an error" $
            parseBlock
                diff
                (ids ["R1", "R2"])
                (handback (coverage <> finding <> verdicts <> ["R1 Unverified Again."]))
                `shouldBe` ( (clean [blankName]) {requirements = Map.fromList [metR1, notMetR2]}
                           , [RepeatedRequirement (rid "R1")]
                           )

        it "keeps a verdict word it does not know as an error, its requirement unjudged" $
            parseBlock
                diff
                (ids ["R1"])
                (handback (coverage <> finding <> ["## Requirements", "R1 Partly met"]))
                `shouldBe` ( clean [blankName]
                           , [MalformedLine Requirements "R1 Partly met", MissingRequirements (ids ["R1"])]
                           )

        it "strips the punctuation a reviewer puts after a verdict word" $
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
                , "R1 Met:The command prints the block."
                , "R1 Met. The command prints the block."
                , "R1 Met, The command prints the block."
                , "R1 Met; The command prints the block."
                , "R1 Met—The command prints the block."
                ]
                `shouldBe` replicate
                    9
                    (ok (clean [blankName]) {requirements = Map.fromList [metR1]})

        it "reads no verdict in a word the verdict word only begins" $
            parseBlock
                diff
                (ids ["R1"])
                (handback (coverage <> finding <> ["## Requirements", "R1 Metric holds."]))
                `shouldBe` ( clean [blankName]
                           ,
                               [ MalformedLine Requirements "R1 Metric holds."
                               , MissingRequirements (ids ["R1"])
                               ]
                           )

        it "keeps a finding in a file outside its coverage" $
            parseBlock
                diff
                none
                ( handback
                    (coverage <> ["## Findings", "F1 src/c.ts:3 Nit Typo", "   Why.", "   Fix: Fix."])
                )
                `shouldBe` ok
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

        it "keeps a bullet with no path as an error, as written, and the others" $
            parseBlock
                diff
                none
                ( handback
                    (coverage <> finding <> ["F2 :3 Major No path", "   Why.", "   Fix: Fix."])
                )
                `shouldBe` ( clean [blankName]
                           , [MalformedLine Findings "F2 :3 Major No path\n   Why.\n   Fix: Fix."]
                           )

        it "reads Critical after the place as Blocker" $
            parseBlock
                diff
                none
                (handback (coverage <> withHeader "F1 src/a.ts:42 Critical Bad"))
                `shouldBe` ok (clean [blankName {severity = Blocker, title = text "Bad"}])

        it "reads a scanner's severity after the place, in any case, as its nearest" $
            map
                (severities . parseBlock diff none . handback . (coverage <>) . withHeader)
                [ "F1 src/a.ts:42 HIGH Bad"
                , "F1 src/a.ts:42 Medium Bad"
                , "F1 src/a.ts:42 low Bad"
                , "F1 src/a.ts:42 Info Bad"
                , "F1 src/a.ts:42 None Bad"
                ]
                `shouldBe` map (\severity -> ([severity], [])) [Major, Minor, Nit, Nit, Nit]

        it "reads a synonym only right after the place, so a title keeps its word" $
            map
                (parseBlock diff none . handback . (coverage <>) . withHeader)
                ["F1 Critical src/a.ts:42 Bad", "F1 src/a.ts:42 Major High load"]
                `shouldBe` [
                               ( clean [blankName {severity = Minor, title = text "Critical Bad"}]
                               , [UnratedFinding "F1 Critical src/a.ts:42 Bad"]
                               )
                           , ok (clean [blankName {title = text "High load"}])
                           ]

        it
            "keeps a bullet with a severity it does not know as Minor, the word starting its title, and the header an error"
            $ parseBlock
                diff
                none
                (handback (coverage <> withHeader "F1 src/a.ts:42 Severe Bad"))
                `shouldBe` ( clean [blankName {severity = Minor, title = text "Severe Bad"}]
                           , [UnratedFinding "F1 src/a.ts:42 Severe Bad"]
                           )

        it "keeps every finding past a stray indented line, the line an error" $
            parseBlock
                diff
                none
                (handback (coverage <> ["## Findings", "   stray"] <> drop 1 finding))
                `shouldBe` (clean [blankName], [MalformedLine Findings "   stray"])

        it "reads a Coverage line bulleted, backticked or cited at a line" $
            parseBlock
                diff
                none
                ( handback
                    (["## Coverage", "- src/a.ts", "* `src/b.ts`", "src/c.ts:12-14"] <> finding)
                )
                `shouldBe` ok
                    (clean [blankName])
                        { coverage = [path "src/a.ts", path "src/b.ts", path "src/c.ts"]
                        }

        it "keeps a Coverage line that names no path as an error" $
            parseBlock diff none (handback (coverage <> ["I read them all"] <> finding))
                `shouldBe` (clean [blankName], [MalformedLine Coverage "I read them all"])

        it "reads a severity word written before the place" $
            map
                (parseBlock diff none . handback . (coverage <>) . withHeader)
                [ "F1 Major src/a.ts:42 A blank name no longer falls back"
                , "F1 **Major** src/a.ts:42 A blank name no longer falls back"
                ]
                `shouldBe` replicate 2 (ok (clean [blankName]))

        it "keeps a bullet whose place is no path-like word as an error, as written" $
            parseBlock
                diff
                none
                ( handback
                    (coverage <> ["## Findings", "F1 Typo in name", "   Why.", "   Fix: Fix."])
                )
                `shouldBe` (clean [], [MalformedLine Findings "F1 Typo in name\n   Why.\n   Fix: Fix."])

        it "never takes an ellipsis in the title for the place" $
            parseBlock
                diff
                none
                ( handback
                    ( coverage
                        <> ["## Findings", "F1 64cd076d Major A \"Draft: ... (plan only)\" commit"]
                    )
                )
                `shouldBe` ( clean []
                           , [MalformedLine Findings "F1 64cd076d Major A \"Draft: ... (plan only)\" commit"]
                           )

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
                `shouldBe` [ ok (clean [typo {location = InFile (path "Justfile")}])
                           , ok
                                ( (clean [typo {location = InFile (path "Justfile")}])
                                    { coverage = [path "src/a.ts", path "src/b.ts", path "Justfile"]
                                    }
                                )
                           ]

        it "keeps a bullet with no title under its header as written" $
            parseBlock diff none (handback (coverage <> withHeader "F1 src/a.ts:42 Major"))
                `shouldBe` ok (clean [blankName {title = text "F1 src/a.ts:42 Major"}])

        it "keeps a bullet with no why or no Fix line, saying the reviewer gave none" $
            map
                (parseBlock diff none . handback . (coverage <>) . ("## Findings" :))
                [["F1 src/a.ts Nit Typo", "   Fix: Fix."], ["F1 src/a.ts Nit Typo", "   Why."]]
                `shouldBe` map
                    (ok . clean . pure)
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
                    ( ok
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
                `shouldBe` ok (clean [blankName {location = InFile (path "src/a.ts")}])

        it
            "keeps every bullet: one with a path-like place as a finding, the rest an error as written"
            . hedgehog
            $ do
                block <- forAll genBlock
                junk <- forAll (Gen.list (Range.linear 0 3) genJunk)
                incomplete <- forAll (Gen.list (Range.linear 0 3) genIncomplete)
                bullets <- forAll (Gen.shuffle (junk <> incomplete))
                let (above, requirementLines) = break (== "## Requirements") (Text.lines (renderBlock block))
                    written = length block.findings
                    (read', errors) =
                        parseWith block (Text.unlines (above <> concat bullets <> requirementLines))
                errors
                    === map
                        (MalformedLine Findings . Text.intercalate "\n")
                        (filter (`elem` junk) bullets)
                take written read'.findings === block.findings
                length read'.findings === written + length incomplete

        it
            "is lossless: each line of prose between items is an error as written, the block read whole"
            . hedgehog
            $ do
                block <- forAll genBlock
                let rendered = Text.lines (renderBlock block)
                    -- Prose never goes between a finding header and its indented lines.
                    boundaries =
                        [ at
                        | at <- [0 .. length rendered]
                        , not (any (Text.isPrefixOf " ") (take 1 (drop at rendered)))
                        ]
                prose <-
                    forAll
                        (Gen.list (Range.linear 0 4) ((,) <$> Gen.element boundaries <*> genProse))
                let written =
                        concat
                            [ [line' | (before, line') <- prose, before == at] <> take 1 (drop at rendered)
                            | at <- [0 .. length rendered]
                            ]
                    (read', errors) = parseWith block (Text.unlines written)
                read' === block
                map unreadLine errors === map (Just . snd) (sortOn fst prose)

        it "is total: any text reads as a block and its errors" . hedgehog $ do
            lines' <- forAll (Gen.list (Range.linear 0 12) genAnyLine)
            listed <- forAll (Gen.set (Range.linear 0 2) genRequirementId)
            let (read', errors) = parseBlock diff listed (Text.unlines lines')
            -- Forcing both shows no line throws.
            length (show read') + length (show errors) /== 0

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
                `shouldBe` ok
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
                `shouldBe` ok (clean [blankName])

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
                `shouldBe` ok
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
                `shouldBe` replicate 4 (ok (clean [blankName]))

        it
            "keeps a line that looks like a finding header as an error, with its indented lines"
            $ let headers =
                    [ "1. F1 src/a.ts:42 Major A blank name no longer falls back"
                    , "### F1 src/a.ts:42 Major A blank name no longer falls back"
                    , "`F1` src/a.ts:42 Major A blank name no longer falls back"
                    , "f1 src/a.ts:42 Major A blank name no longer falls back"
                    ]
               in map (parseBlock diff none . handback . (coverage <>) . withHeader) headers
                    `shouldBe` map
                        ( \header ->
                            ( clean []
                            , [MalformedLine Findings (Text.intercalate "\n" (header : drop 2 finding))]
                            )
                        )
                        headers

        it "reads a finding past a line of prose, the prose an error" $
            parseBlock
                diff
                none
                ( handback
                    ( coverage
                        <> finding
                        <> ["Some prose.", "F2 src/b.ts Nit Typo", "   Why.", "   Fix: Fix."]
                    )
                )
                `shouldBe` ( clean [blankName, typo {id = no 2, location = InFile (path "src/b.ts")}]
                           , [MalformedLine Findings "Some prose."]
                           )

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
                    (ok (clean [blankName]) {requirements = Map.fromList [metR1, notMetR2]})

        it "names a Coverage or Findings section missing, a line above them an error" $
            map (parseBlock diff none . handback) [drop 1 finding, coverage]
                `shouldBe` [
                               ( ReviewBlock {coverage = [], findings = [], requirements = Map.empty}
                               , map StrayLine (drop 1 finding)
                                    <> [MissingSection Coverage, MissingSection Findings]
                               )
                           , (clean [], [MissingSection Findings])
                           ]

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
        it "names what does not read, with the line as written" $
            map
                renderBlockError
                [ MalformedLine Findings "1. F1 src/a.ts Nit Typo"
                , StrayLine "Looks good."
                , UnratedFinding "F1 src/a.ts Typo"
                , MissingSection Coverage
                , MissingRequirements (ids ["R1", "R3"])
                ]
                `shouldBe` [ "Unread under `## Findings`: 1. F1 src/a.ts Nit Typo"
                           , "Unread above every section: Looks good."
                           , "No severity read, the finding kept as Minor for triage to rate: F1 src/a.ts Typo"
                           , "No `## Coverage` section."
                           , "No verdict on R1, R3."
                           ]

-- | A hand-back's prose below line 1, its trailers left out: the block's lines.
handback :: [Text] -> Text
handback = Text.unlines

-- | A block read with no error.
ok :: ReviewBlock -> (ReviewBlock, [BlockError])
ok = (,[])

-- | The findings' severities, beside the errors.
severities :: (ReviewBlock, [BlockError]) -> ([Severity], [BlockError])
severities (block, errors) = (map (.severity) block.findings, errors)

-- | The line an error keeps as written, if it keeps one.
unreadLine :: BlockError -> Maybe Text
unreadLine = \case
    MalformedLine _ line' -> Just line'
    StrayLine line' -> Just line'
    UnratedFinding header -> Just header
    MissingSection _ -> Nothing
    RepeatedRequirement _ -> Nothing
    UnlistedRequirement _ -> Nothing
    MissingRequirements _ -> Nothing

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
        , requirements = Map.empty
        }

none :: Set.Set RequirementId
none = Set.empty

-- | The diff's files, the ones 'coverage' lists.
diff :: Set.Set Path
diff = Set.fromList [path "src/a.ts", path "src/b.ts"]

-- | The block's text read with its own coverage as the diff's files, and its own requirements listed.
parseWith :: ReviewBlock -> Text -> (ReviewBlock, [BlockError])
parseWith block =
    parseBlock (Set.fromList block.coverage) (Map.keysSet block.requirements)

-- | 'parseWith', the block only when it reads with no error.
readBack :: ReviewBlock -> Text -> Either [BlockError] ReviewBlock
readBack block text' = case parseWith block text' of
    (read', []) -> Right read'
    (_, errors) -> Left errors

metR1 :: (RequirementId, (Judgement, NonBlank))
metR1 = (rid "R1", (Met, text "The command prints the block."))

notMetR2 :: (RequirementId, (Judgement, NonBlank))
notMetR2 = (rid "R2", (NotMet, text "A blank name throws."))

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
            ((,) <$> genRequirementId <*> ((,) <$> Gen.enumBounded <*> genReason))
    pure ReviewBlock {coverage = covered, findings, requirements}
  where
    -- A word first: the lenient parser drops a separator leading the reason (@Met - why@).
    genReason = knownNonBlank . ("why " <>) . nonBlankText <$> genReviewText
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

-- | A line of prose: words with no colon, so never a path, a heading, @none@ or an item.
genProse :: Gen Text
genProse =
    Text.unwords
        <$> Gen.list (Range.linear 2 5) (Gen.text (Range.linear 1 6) Gen.lower)

-- | Any line a hand-back may hold: block lines, prose and markup, in pieces.
genAnyLine :: Gen Text
genAnyLine =
    Text.concat
        <$> Gen.list
            (Range.linear 0 4)
            ( Gen.element
                [ "## Coverage"
                , "## Findings"
                , "## Requirements"
                , "F1 "
                , "R1 "
                , "Met "
                , "src/a.ts"
                , ":3"
                , "#L2-L4"
                , " Major "
                , "Critical "
                , "   "
                , "Fix: "
                , "- "
                , "**"
                , "`"
                , "```"
                , "none"
                , "word "
                ]
            )
