{-# LANGUAGE TypeData #-}

{- | The steps that propose a plan: write it, refine it, present it, confirm
it, and take the user's adjustment.
-}
module State.Step.Plan (
    PlanStep (..),
    Sing (..),
    Outcome (..),
    Correction,
    parseCorrection,
    correctionText,
    refineName,
) where

import Data.Aeson ((.:), (.=))
import Data.Aeson.Types (Object, Parser)
import Data.Text (Text)
import State.Category.Effect (OpOf (Confirms))
import State.Category.Flow (Name)
import State.Category.Meter (Meter (..), Spend (..))
import State.Category.Step
import State.Category.Ty (TyOf (..))
import State.Step.Artifact (NonBlank, nonBlankText, parseNonBlank)

type data PlanStep
    = PlanS
    | SimplifyP
    | GeneralizeP
    | StandardsP
    | AlignP
    | Present
    | Confirm
    | Adjust
    | Adopt

instance StepSet PlanStep where
    type Raises PlanS = '[]
    type Raises SimplifyP = '[]
    type Raises GeneralizeP = '[]
    type Raises StandardsP = '[]
    type Raises AlignP = '[]
    type Raises Present = '[]
    type Raises Confirm = '[ 'Confirms "the presented plan"]
    type Raises Adjust = '[]
    type Raises Adopt = '[]

    type Sig PlanS = '( 'Ctx, 'Nothing, 'Plan)
    type Sig SimplifyP = '( 'Plan, 'Nothing, 'Plan)
    type Sig GeneralizeP = '( 'Plan, 'Nothing, 'Plan)
    type Sig StandardsP = '( 'Plan, 'Nothing, 'Plan)
    type Sig AlignP = '( 'Plan, 'Nothing, 'Plan)
    type Sig Present = '( 'Plan, 'Nothing, 'Plan)

    -- A confirmed plan exits the agree block; an adjusted one exits to 'Adjust'.
    type
        Sig Confirm =
            '( 'Plan, 'Just ('Sum '[ '("confirmed", 'Plan), '("adjusted", 'Ctx)]), 'Plan)
    type Sig Adjust = '( 'Ctx, 'Nothing, 'Ctx)
    type Sig Adopt = '( 'Plan, 'Nothing, 'Ctx)

    data Sing s where
        PlanS :: Sing PlanS
        SimplifyP :: Sing SimplifyP
        GeneralizeP :: Sing GeneralizeP
        StandardsP :: Sing StandardsP
        AlignP :: Sing AlignP
        Present :: Sing Present
        Confirm :: Sing Confirm
        Adjust :: Sing Adjust
        Adopt :: Sing Adopt

    data Outcome s l where
        -- \| The plan file.
        PlanDone :: FilePath -> Outcome PlanS 'Continued
        SimplifyPlanDone :: Outcome SimplifyP 'Continued
        GeneralizePlanDone :: Outcome GeneralizeP 'Continued
        StandardsPlanDone :: Outcome StandardsP 'Continued
        AlignPlanDone :: Outcome AlignP 'Continued
        PresentDone :: Outcome Present 'Continued
        ConfirmConfirmed :: Outcome Confirm ('ExitedAs "confirmed")
        ConfirmAdjusted :: Outcome Confirm ('ExitedAs "adjusted")
        -- \| The user asks about the plan: it is presented again, with the answers.
        ConfirmQuestions :: Outcome Confirm 'Continued
        -- \| The user's correction, which the next plan round is for.
        AdjustDone :: Correction -> Outcome Adjust 'Continued
        AdoptDone :: Outcome Adopt 'Continued

    layerSteps =
        [ SomeStep PlanS
        , SomeStep SimplifyP
        , SomeStep GeneralizeP
        , SomeStep StandardsP
        , SomeStep AlignP
        , SomeStep Present
        , SomeStep Confirm
        , SomeStep Adjust
        , SomeStep Adopt
        ]
      where
        _listsEvery :: Sing (s :: PlanStep) -> ()
        _listsEvery = \case
            PlanS -> ()
            SimplifyP -> ()
            GeneralizeP -> ()
            StandardsP -> ()
            AlignP -> ()
            Present -> ()
            Confirm -> ()
            Adjust -> ()
            Adopt -> ()

    stepName =
        StateName . \case
            PlanS -> "plan"
            SimplifyP -> "simplify_plan"
            GeneralizeP -> "generalize_plan"
            StandardsP -> "standards_plan"
            AlignP -> "align_plan"
            Present -> "present"
            Confirm -> "confirm"
            Adjust -> "adjust"
            Adopt -> "adopt"

    outcomes = \case
        PlanS -> Continues (OutcomeName "done")
        SimplifyP -> Continues (OutcomeName "done")
        GeneralizeP -> Continues (OutcomeName "done")
        StandardsP -> Continues (OutcomeName "done")
        AlignP -> Continues (OutcomeName "done")
        Present -> Continues (OutcomeName "done")
        Confirm -> ExitsOneOf (OutcomeName "questions")
        Adjust -> Continues (OutcomeName "done")
        Adopt -> Continues (OutcomeName "done")

    pack = \case
        o@(PlanDone _) -> packed PlanS o
        o@SimplifyPlanDone -> packed SimplifyP o
        o@GeneralizePlanDone -> packed GeneralizeP o
        o@StandardsPlanDone -> packed StandardsP o
        o@AlignPlanDone -> packed AlignP o
        o@PresentDone -> packed Present o
        o@ConfirmConfirmed -> packed Confirm o
        o@ConfirmAdjusted -> packed Confirm o
        o@ConfirmQuestions -> packed Confirm o
        o@(AdjustDone _) -> packed Adjust o
        o@AdoptDone -> packed Adopt o

    encodeOutcome = \case
        PlanDone path -> "path" .= path
        SimplifyPlanDone -> mempty
        GeneralizePlanDone -> mempty
        StandardsPlanDone -> mempty
        AlignPlanDone -> mempty
        PresentDone -> mempty
        ConfirmConfirmed -> mempty
        ConfirmAdjusted -> mempty
        ConfirmQuestions -> mempty
        AdjustDone correction -> "correction" .= correctionText correction
        AdoptDone -> mempty

    decoders =
        [ Decoder PlanS (\obj -> PlanDone <$> obj .: "path")
        , Decoder SimplifyP (const (pure SimplifyPlanDone))
        , Decoder GeneralizeP (const (pure GeneralizePlanDone))
        , Decoder StandardsP (const (pure StandardsPlanDone))
        , Decoder AlignP (const (pure AlignPlanDone))
        , Decoder Present (const (pure PresentDone))
        , Decoder Confirm (const (pure ConfirmConfirmed))
        , Decoder Confirm (const (pure ConfirmAdjusted))
        , Decoder Confirm (const (pure ConfirmQuestions))
        , Decoder Adjust (fmap AdjustDone . correctionOf)
        , Decoder Adopt (const (pure AdoptDone))
        ]

{- | The block of passes that refine a plan, its skip @skip_refine@. Named
here, as the fold still takes an old @skip_refine.skip@ of a plan settled
without the user ('State.Run.Fold.skipRefused'), which it matches by this name.
-}
refineName :: Name
refineName = "refine"

deriving stock instance Show (Sing (s :: PlanStep))
deriving stock instance Show (Outcome (s :: PlanStep) l)
deriving stock instance Eq (Outcome (s :: PlanStep) l)

{- | What the user wants changed in the plan, in one line: the next round of
gathering and planning is for it. Built by 'parseCorrection' alone.
-}
newtype Correction = Correction NonBlank
    deriving stock (Eq, Show)

parseCorrection :: Text -> Maybe Correction
parseCorrection = fmap Correction . parseNonBlank

correctionText :: Correction -> Text
correctionText (Correction text) = nonBlankText text

correctionOf :: Object -> Parser Correction
correctionOf obj =
    obj .: "correction"
        >>= maybe (fail "the correction is blank or not one line") pure . parseCorrection

-- | Each round of questions about the presented plan, before it is confirmed or adjusted.
instance Meter Confirm where
    meterName Confirm = "Questions"
    spends Confirm = \case
        Ends _ ConfirmQuestions -> 1
        Ends _ ConfirmConfirmed -> 0
        Ends _ ConfirmAdjusted -> 0
        Asks -> 0

-- | Each adjusted plan: another round of gathering and proposing.
instance Meter Adjust where
    meterName Adjust = "Plan rounds"
    spends Adjust = \case
        Ends _ (AdjustDone _) -> 1
        Asks -> 0
