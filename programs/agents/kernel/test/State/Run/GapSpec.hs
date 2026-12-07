-- | A gap's hand-back line, and its status as Appendix B's gap table moves it.
module State.Run.GapSpec (spec) where

import Data.List.NonEmpty (NonEmpty (..))
import Data.List.NonEmpty qualified as NonEmpty
import Data.Maybe (isJust, isNothing, listToMaybe)
import Data.Text qualified as Text
import Hedgehog (Gen, cover, forAll, (===))
import Hedgehog.Gen qualified as Gen
import Hedgehog.Range qualified as Range
import Numeric.Natural (Natural)
import State.Artifact (Uri)
import State.Category.Flow (AgentRole (..))
import State.Run.Event (Event (..), Stop (..), StopReason (..))
import State.Run.EventGen (
    bareGap,
    gapText,
    genGap,
    genGapLine,
    line,
    logOf,
    oneLine,
    run,
    started,
    uri,
 )
import State.Run.Fold (Append (..), Refusal (..), RunState (..), append, replay)
import State.Run.Gap
import State.Run.Id (EventRef (..))
import State.Run.RunGen (g)
import Test.Hspec (Spec, describe, it, shouldBe)
import Test.Hspec.Hedgehog (hedgehog)

spec :: Spec
spec = describe "State.Run.Gap" $ do
    describe "a hand-back's Gap: line" $ do
        it "reads a source, a kind, a severity and the text" $
            parseGapLine "Gap: code kernel blocker the fold drops a line"
                `shouldBe` Just (WellFormed Code Kernel Blocker (gapText "the fold drops a line"))

        it "reads a line with no source as the harness's" $
            parseGapLine "Gap: kernel blocker the fold drops a line"
                `shouldBe` Just (WellFormed Harness Kernel Blocker (gapText "the fold drops a line"))

        it "keeps a line whose words after a source are no kind and severity whole" $
            parseGapLine "Gap: code is broken"
                `shouldBe` Just (Malformed (gapText "code is broken"))

        it "keeps a line with a source, kind and severity but no text whole" $
            parseGapLine "Gap: setup ci blocker"
                `shouldBe` Just (Malformed (gapText "setup ci blocker"))

        it "reads back every line it writes" . hedgehog $ do
            gapLine <- forAll genGapLine
            cover 30 "well-formed" (isWellFormed gapLine)
            cover 10 "malformed" (not (isWellFormed gapLine))
            parseGapLine ("Gap: " <> gapLineText gapLine) === Just gapLine

        it "reads any line in the old form, no source, as the harness's" . hedgehog $ do
            kind <- forAll Gen.enumBounded
            severity <- forAll Gen.enumBounded
            text <-
                forAll
                    ( gapText . Text.unwords
                        <$> Gen.list (Range.linear 1 4) (Gen.element ["slow", "grep", "code", "x"])
                    )
            parseGapLine
                (Text.unwords ["Gap:", gapKindText kind, severityText severity, gapTextText text])
                === Just (WellFormed Harness kind severity text)

        it "keeps a line whose words are no kind and severity whole" $
            parseGapLine "Gap: core blocker a slip"
                `shouldBe` Just (Malformed (gapText "core blocker a slip"))

        it "keeps a line with a kind and severity but no text whole" $
            parseGapLine "Gap:kernel blocker"
                `shouldBe` Just (Malformed (gapText "kernel blocker"))

        it "reads a blank line as no gap" $
            parseGapLine "Gap:  " `shouldBe` Nothing

        it "reads a Gap: line indented, or as a - or * list item" $
            map
                parseGapLine
                [ "  Gap: tool papercut slow grep"
                , "- Gap: tool papercut slow grep"
                , "  *  Gap: tool papercut slow grep"
                ]
                `shouldBe` replicate 3 (Just (WellFormed Harness Tool Papercut (gapText "slow grep")))

        it "reads no gap from a line that only mentions Gap: or has another marker" $
            map
                parseGapLine
                [ "see Gap: tool papercut slow grep"
                , "+ Gap: tool papercut slow grep"
                , "-Gap: x"
                ]
                `shouldBe` [Nothing, Nothing, Nothing]

        it
            "logs a malformed line as the harness's, other and slowdown, its whole text kept"
            $ lineGap
                (GapArea (oneLine "fix"))
                fixer
                (Malformed (gapText "core blocker a slip"))
                `shouldBe` Gap
                    Harness
                    Other
                    Slowdown
                    (GapArea (oneLine "fix"))
                    (gapText "core blocker a slip")
                    fixer
                    []

        it
            "logs a well-formed line with its source, kind and severity, met where the hand-back closes"
            $ lineGap
                (GapArea (oneLine "fix"))
                fixer
                (WellFormed Setup Tool Papercut (gapText "slow grep"))
                `shouldBe` Gap Setup Tool Papercut (GapArea (oneLine "fix")) (gapText "slow grep") fixer []

    describe "the gap table" $ do
        it "moves an open gap along every edge" $
            map (transition Open) [Propose pr1, Close (Fixed pr1), Close wontFix]
                `shouldBe` [To (FixProposed pr1), To (Closed (Fixed pr1)), To (Closed wontFix)]

        it
            "moves a proposed gap to a new PR or closed, and takes the same PR again as a no-op"
            $ map
                (transition (FixProposed pr1))
                [Propose pr2, Propose pr1, Close (Fixed pr2), Close wontFix]
                `shouldBe` [To (FixProposed pr2), Again, To (Closed (Fixed pr2)), To (Closed wontFix)]

        it "refuses every move on a fixed or won't-fix gap" $
            [ transition (Closed closure) move
            | closure <- [Fixed pr1, wontFix]
            , move <- moves
            ]
                `shouldBe` [Shut closure | closure <- [Fixed pr1, wontFix], _ <- moves]

    describe "the fold" $ do
        it "keeps a closed gap closed, refusing any later move gap_closed" . hedgehog $ do
            closure <- forAll genClosure
            move <- forAll genMove
            cover 20 "fixed" (isFixed closure)
            cover 20 "won't fix" (not (isFixed closure))
            cover 20 "then proposed" (isPropose move)
            cover 20 "then closed" (not (isPropose move))
            replayed [GapMoved 1 (Close closure), GapMoved 1 move]
                === Left (GapClosed (EventRef run 1) Harness closure)

        it "gives a gap the status its last accepted event set" . hedgehog $ do
            proposals <- forAll (Gen.list (Range.linear 0 5) (Gen.element [pr1, pr2]))
            closing <- forAll (Gen.frequency [(1, pure Nothing), (1, Just <$> genClosure)])
            cover 20 "proposed again with the same PR" (repeats proposals)
            cover 20 "closed last" (isJust closing)
            cover 3 "still open" (null proposals && isNothing closing)
            let events =
                    map (GapMoved 1 . Propose) proposals
                        <> [GapMoved 1 (Close c) | Just c <- [closing]]
                expected = case closing of
                    Just c -> Closed c
                    Nothing -> maybe Open FixProposed (lastOf proposals)
            (fmap (.status) . lookup 1 . (.gaps) <$> replayed events)
                === Right (Just expected)

        it "logs the PR proposed again no more: a retry appends no line" $
            ( (\state -> append g state (line 3 (GapMoved 1 (Propose pr1))))
                <$> replayed [GapMoved 1 (Propose pr1)]
            )
                `shouldBe` Right (Right AlreadyLogged)

        it "refuses a move on a seq that is no gap unknown_gap" . hedgehog $ do
            -- Seq 1 is the gap: every other seq is the started line or no line.
            n <- forAll (Gen.filter (/= 1) (Gen.integral (Range.linear 0 (20 :: Natural))))
            move <- forAll genMove
            cover 5 "the started line" (n == 0)
            cover 50 "no line at all" (n > 1)
            replayed [GapMoved n move] === Left (UnknownGap n (Moves move) [EventRef run 1])

        it
            "gives a gap the source its last source event names, else the one it was logged with"
            . hedgehog
            $ do
                logged <- forAll genGap
                sources <- forAll (Gen.list (Range.linear 0 4) Gen.enumBounded)
                closing <- forAll (Gen.maybe genClosure)
                cover 10 "never resourced" (null sources)
                cover 30 "resourced" (not (null sources))
                cover 20 "resourced after it closed" (isJust closing && not (null sources))
                let events =
                        [GapMoved 1 (Close c) | Just c <- [closing]] <> map (GapSourced 1) sources
                ( fmap (\tracked -> tracked.gap.source) . lookup 1 . (.gaps)
                        <$> replay g (logOf (started :| Gapped logged : events))
                    )
                    === Right (Just (maybe logged.source NonEmpty.last (NonEmpty.nonEmpty sources)))

        it "refuses a source on a seq that is no gap unknown_gap" $
            replayed [GapSourced 2 Code]
                `shouldBe` Left (UnknownGap 2 (Sources Code) [EventRef run 1])

        it "takes a move on a run that stopped" $
            fmap
                (fmap (.status) . lookup 1 . (.gaps))
                ( replay
                    g
                    ( logOf
                        ( started
                            :| [Gapped gap, Stopped (Stop Blocked "no access"), GapMoved 1 (Close (Fixed pr1))]
                        )
                    )
                )
                `shouldBe` Right (Just (Closed (Fixed pr1)))
  where
    fixer = AgentRole "fixer"
    gap = bareGap "the hook drops a line"
    -- A run with a gap at seq 1, then these events.
    replayed events = replay g (logOf (started :| Gapped gap : events))
    moves = [Propose pr1, Close (Fixed pr2), Close wontFix]
    repeats proposals = or (zipWith (==) proposals (drop 1 proposals))
    lastOf = listToMaybe . reverse
    isFixed = \case
        Fixed _ -> True
        WontFix _ -> False
    isWellFormed = \case
        WellFormed {} -> True
        Malformed _ -> False
    isPropose = \case
        Propose _ -> True
        Close _ -> False

pr1, pr2 :: Uri
pr1 = uri "https://github.com/o/r/pull/1"
pr2 = uri "https://github.com/o/r/pull/2"

wontFix :: Closure
wontFix = WontFix (oneLine "out of scope")

genClosure :: Gen Closure
genClosure = Gen.choice [Fixed <$> Gen.element [pr1, pr2], pure wontFix]

genMove :: Gen GapMove
genMove = Gen.choice [Propose <$> Gen.element [pr1, pr2], Close <$> genClosure]
