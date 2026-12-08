-- | A reviewer's hand-back block: what it reads, what it refuses, and its round trip.
module State.Review.HandbackSpec (spec) where

import Data.Map.Strict qualified as Map
import Data.Maybe (fromMaybe)
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as Text
import Hedgehog (Gen, forAll, tripping)
import Hedgehog.Gen qualified as Gen
import Hedgehog.Range qualified as Range
import Numeric.Natural (Natural)
import State.Requirement.Id (RequirementId, parseRequirementId)
import State.Review.Finding (
    Finding (..),
    FindingNo,
    Line,
    Location (..),
    Path,
    Severity (..),
    findingNoFrom,
    lineFrom,
    parsePath,
 )
import State.Review.FindingGen (
    genFinding,
    genFindingNo,
    genLine,
    genPath,
    genReviewText,
 )
import State.Review.Handback (
    BlockError (..),
    ReviewBlock (..),
    Section (..),
    blockErrorText,
    exampleBlock,
    parseBlock,
    renderBlock,
 )
import State.Run.EventGen (genRequirementId)
import State.Step.Artifact (Judgement (..), NonBlank, parseNonBlank)
import Test.Hspec (Spec, describe, it, shouldBe)
import Test.Hspec.Hedgehog (hedgehog)

spec :: Spec
spec = describe "State.Review.Handback" $ do
    describe "parseBlock" $ do
        it "reads coverage, a finding and the listed requirements' verdicts" $
            parseBlock (ids ["R1", "R2"]) (handback (coverage <> finding <> verdicts))
                `shouldBe` Right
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
                none
                (Text.unlines (["READY", "```text"] <> coverage <> finding <> ["```"]))
                `shouldBe` Right (clean [blankName])

        it "reads none, or no line at all, under Findings as a clean review" $
            map
                ( parseBlock (ids ["R1"])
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
                                , location = AtLine (path "src/a.ts") (line 42)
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
                none
                ( handback
                    (coverage <> finding <> ["Gap: harness tool papercut slow", "   indented"])
                )
                `shouldBe` Right (clean [blankName])

        it "ignores the Requirements section when the slot lists none" $
            map
                (parseBlock none . handback . ((coverage <> finding) <>))
                [ ["## Requirements", "none"]
                , ["## Requirements"]
                , ["## Requirements", "R1 Met Invented.", "R2 Maybe malformed"]
                ]
                `shouldBe` replicate 3 (Right (clean [blankName]))

        it "refuses a requirement the slot does not list" $
            parseBlock (ids ["R1"]) (handback (coverage <> finding <> verdicts))
                `shouldBe` Left (UnlistedRequirement (rid "R2"))

        it "refuses a listed requirement left out, or a section missing" $
            map
                (parseBlock (ids ["R1", "R2", "R3"]) . handback)
                [coverage <> finding <> verdicts, coverage <> finding]
                `shouldBe` [ Left (MissingRequirements (ids ["R3"]))
                           , Left (MissingRequirements (ids ["R1", "R2", "R3"]))
                           ]

        it "refuses a requirement given twice" $
            parseBlock
                (ids ["R1", "R2"])
                (handback (coverage <> finding <> verdicts <> ["R1 Unverified Again."]))
                `shouldBe` Left (RepeatedRequirement (rid "R1"))

        it "refuses a verdict word it does not know" $
            parseBlock
                (ids ["R1"])
                (handback (coverage <> finding <> ["## Requirements", "R1 Partly met"]))
                `shouldBe` Left (MalformedLine Requirements "R1 Partly met")

        it "refuses a finding in a file outside its coverage" $
            parseBlock
                none
                ( handback
                    (coverage <> ["## Findings", "F1 src/c.ts:3 Nit Typo", "   Why.", "   Fix: Fix."])
                )
                `shouldBe` Left (OutsideCoverage (no 1) (path "src/c.ts"))

        it "refuses a severity that is not one of the four words" $
            parseBlock
                none
                (handback (coverage <> ["## Findings", "F1 src/a.ts:3 Critical Bad"]))
                `shouldBe` Left (MalformedLine Findings "F1 src/a.ts:3 Critical Bad")

        it "refuses a finding with no why or no Fix line" $
            map
                (parseBlock none . handback . (coverage <>) . ("## Findings" :))
                [["F1 src/a.ts Nit Typo", "   Fix: Fix."], ["F2 src/a.ts Nit Typo", "   Why."]]
                `shouldBe` [Left (IncompleteFinding (no 1)), Left (IncompleteFinding (no 2))]

        it "refuses a finding number given twice" $
            parseBlock none (handback (coverage <> finding <> drop 1 finding))
                `shouldBe` Left (RepeatedFinding (no 1))

        it "refuses a block with no Coverage or no Findings section" $
            map (parseBlock none . handback) [drop 1 finding, coverage]
                `shouldBe` [Left (MissingSection Coverage), Left (MissingSection Findings)]

    describe "renderBlock" $ do
        it "is read back as the block it renders" . hedgehog $ do
            block <- forAll genBlock
            tripping block renderBlock (parseBlock (Map.keysSet block.requirements))

        it "renders an example the kernel reads back" $
            parseBlock (Map.keysSet exampleBlock.requirements) (renderBlock exampleBlock)
                `shouldBe` Right exampleBlock

    describe "blockErrorText" $
        it "says each error in one plain sentence" $
            map
                blockErrorText
                [ MissingSection Requirements
                , MalformedLine Coverage "src/a b.ts"
                , IncompleteFinding (no 2)
                , RepeatedFinding (no 1)
                , OutsideCoverage (no 3) (path "src/c.ts")
                , RepeatedRequirement (rid "R1")
                , UnlistedRequirement (rid "R4")
                , MissingRequirements (ids ["R1", "R2"])
                ]
                `shouldBe` [ "The block has no ## Requirements heading."
                           , "This line under ## Coverage does not fit its form: src/a b.ts"
                           , "Finding F2 needs a why and a Fix: line."
                           , "Finding F1 appears twice."
                           , "Finding F3 is in src/c.ts, which Coverage does not list."
                           , "Requirement R1 has two verdicts."
                           , "Requirement R4 is not one your slot lists."
                           , "These requirements need a verdict: R1 R2."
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

blankName :: Finding FindingNo
blankName =
    Finding
        { id = no 1
        , location = AtLine (path "src/a.ts") (line 42)
        , severity = Major
        , title = text "A blank name no longer falls back"
        , why = text "The new arm matches only a missing name."
        , fix = text "Match a blank name again."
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
    pure ReviewBlock {coverage = covered, findings, requirements}
  where
    placeIn covered =
        Gen.choice
            [InFile <$> Gen.element covered, AtLine <$> Gen.element covered <*> genLine]

path :: Text -> Path
path = known . parsePath

rid :: Text -> RequirementId
rid = known . parseRequirementId

no :: Natural -> FindingNo
no = known . findingNoFrom

line :: Natural -> Line
line = known . lineFrom

text :: Text -> NonBlank
text = known . parseNonBlank

known :: Maybe a -> a
known = fromMaybe (error "a test's literal parses")
