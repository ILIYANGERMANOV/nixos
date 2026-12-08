{-# LANGUAGE TypeData #-}

{- | The architect's talk actions, each reached from its discussion any
number of times: explain at a level, review code by a review-lead, write or
edit the issue or a doc that delivers a finalized design, or write a prompt
for an engineer or a 10x, which the agent prints for the user or hands to a
child engineer it spawns.
-}
module State.Step.Ticket (
    TicketStep (..),
    Sing (..),
    Outcome (..),
) where

import Data.Aeson ((.:), (.=))
import State.Category.Meter (Meter (..), Spend (..))
import State.Category.Step
import State.Category.Ty (TyOf (..))
import State.Step.Artifact (Url, urlData, urlOf)

type data TicketStep = WriteTicket | Explain | Doc | Brief | ReviewCode

instance StepSet TicketStep where
    type Raises WriteTicket = '[]
    type Raises Explain = '[]
    type Raises Doc = '[]
    type Raises Brief = '[]
    type Raises ReviewCode = '[]

    type Sig WriteTicket = '( 'Ctx, 'Nothing, 'Ctx)
    type Sig Explain = '( 'Ctx, 'Nothing, 'Ctx)
    type Sig Doc = '( 'Ctx, 'Nothing, 'Ctx)
    type Sig Brief = '( 'Ctx, 'Nothing, 'Ctx)
    type Sig ReviewCode = '( 'Ctx, 'Nothing, 'Ctx)

    data Sing s where
        WriteTicket :: Sing WriteTicket
        Explain :: Sing Explain
        Doc :: Sing Doc
        Brief :: Sing Brief
        ReviewCode :: Sing ReviewCode

    data Outcome s l where
        -- \| The ticket's url, written or edited: the latest is what the run names at its end.
        TicketWritten :: Url -> Outcome WriteTicket 'Continued
        ExplainDone :: Outcome Explain 'Continued
        -- \| The doc's path, written or edited.
        DocWritten :: FilePath -> Outcome Doc 'Continued
        -- \| The prompt's path: printed for the user, or a spawned child's brief.
        BriefWritten :: FilePath -> Outcome Brief 'Continued
        -- \| A review-lead is spawned.
        ReviewCodeSpawned :: Outcome ReviewCode 'Opened
        -- \| A review-lead handed back its findings.
        ReviewCodeHandedBack :: Outcome ReviewCode 'Closed

    layerSteps =
        [ SomeStep WriteTicket
        , SomeStep Explain
        , SomeStep Doc
        , SomeStep Brief
        , SomeStep ReviewCode
        ]
      where
        _listsEvery :: Sing (s :: TicketStep) -> ()
        _listsEvery = \case
            WriteTicket -> ()
            Explain -> ()
            Doc -> ()
            Brief -> ()
            ReviewCode -> ()

    -- The engineer's own @review@ holds that name: a step's name is its row's.
    stepName =
        StateName . \case
            WriteTicket -> "ticket"
            Explain -> "explain"
            Doc -> "doc"
            Brief -> "brief"
            ReviewCode -> "review_code"

    outcomes = \case
        WriteTicket -> Continues (OutcomeName "written")
        Explain -> Continues (OutcomeName "done")
        Doc -> Continues (OutcomeName "written")
        Brief -> Continues (OutcomeName "written")
        ReviewCode -> OpensChildren

    pack = \case
        o@(TicketWritten _) -> packed WriteTicket o
        o@ExplainDone -> packed Explain o
        o@(DocWritten _) -> packed Doc o
        o@(BriefWritten _) -> packed Brief o
        o@ReviewCodeSpawned -> packed ReviewCode o
        o@ReviewCodeHandedBack -> packed ReviewCode o

    encodeOutcome = \case
        TicketWritten url -> urlData url
        ExplainDone -> mempty
        DocWritten path -> "path" .= path
        BriefWritten path -> "path" .= path
        ReviewCodeSpawned -> mempty
        ReviewCodeHandedBack -> mempty

    decoders =
        [ Decoder WriteTicket (fmap TicketWritten . urlOf)
        , Decoder Explain (const (pure ExplainDone))
        , Decoder Doc (fmap DocWritten . (.: "path"))
        , Decoder Brief (fmap BriefWritten . (.: "path"))
        , Decoder ReviewCode (const (pure ReviewCodeSpawned))
        , Decoder ReviewCode (const (pure ReviewCodeHandedBack))
        ]

deriving stock instance Show (Sing (s :: TicketStep))
deriving stock instance Show (Outcome (s :: TicketStep) l)
deriving stock instance Eq (Outcome (s :: TicketStep) l)

{- | Each prompt written for a child engineer the architect spawns. One per
run; another needs the user's yes. A given prompt is not capped.
-}
instance Meter Brief where
    meterName Brief = "Spawned engineers"
    spends Brief = \case
        Ends _ (BriefWritten _) -> 1
        Asks -> 0

{- | Each review-lead spawned by the 'State.Category.Flow.Fork' of this
step; each must hand back before the run ends.
-}
instance Meter ReviewCode where
    type Owes ReviewCode = 'True
    meterName ReviewCode = "Reviewers"
    spends ReviewCode = \case
        Ends _ ReviewCodeSpawned -> 1
        Ends _ ReviewCodeHandedBack -> 0
        Asks -> 0
