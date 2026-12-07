{- | The architect flow: a talk with the user about a design, at the level
each answer needs. One discussion, the agent's choice each round: explain,
ask a design question, spawn a researcher on a fact gap or a review-lead on
code, finalize the talk's design, or brief one child engineer, which starts
once the user confirms the brief. Finalize derisks, plans, refines and
settles the design as the engineer's plan, adopts it back into the talk,
then delivers it as an issue, a repo doc or notes only. @enough@ waits for
every researcher and merges their notes; the run then waits for every
review-lead and the child engineer, and its end names the notes, the issue's
url and the child's PR, each if there is one.
-}
module State.Flow.Role.Architect (architect, ArchitectS) where

import State.Category.Effect (Eff (PickE), Handler (PickHandler))
import State.Category.Flow (
    Branch (..),
    Branches (..),
    CapTarget (..),
    Flow (..),
    Group (..),
    Runner (..),
    Shape (..),
 )
import State.Category.Meter (AtCap (..))
import State.Category.Ty (TyOf (..))
import State.Flow.Block (
    DeriskS,
    DiscussS,
    ProposeS,
    delegates,
    derisk,
    discuss,
    propose,
 )
import State.Flow.Combinator (ChoiceS, choice, upTo, upToByFuel)
import State.Flow.Role.Engineer (EngineerS, engineer)
import State.Step.Fan qualified as Fan
import State.Step.Fuel (FuelStep (Fuel), Sing (Fuel))
import State.Step.Plan (PlanStep (Adopt), Sing (Adopt))
import State.Step.Ticket (Sing (..), TicketStep (..))

{- | One child engineer per run: the cap counts confirmed briefs, as a
'Fork' of a whole flow takes no cap. Another needs the user's yes. Each
fork sits in a scope with its 'Await', as a group is named in its scope.
-}
architect :: Flow (HandleS PickE ArchitectS) 'Ctx 'Nothing ('List 'PR)
architect =
    Handle PickHandler $
        Do Fuel
            :> discuss
                "architect"
                ( #explain
                    :-> Do Explain
                    :& #review
                    :-> Scope "review" (Capped reviewerLimit Extend (ForkOf reviewers ReviewCode))
                    :& #finalize
                    :-> Loop "finalize" (derisk :> propose)
                    :> Do Adopt
                    :> choice
                        "deliver"
                        (#issue :-> Do WriteTicket :& #doc :-> Do Doc :& #notes :-> Id :& End)
                    :& #engineer
                    :-> upTo 1 Extend (Step Brief)
                    :> Case (#confirmed :-> Fork delegates engineer :& #adjusted :-> Id :& End)
                    :& End
                )
            :> Scope "review" (Await reviewers)
            :> Await delegates
  where
    -- The review-leads a talk spawns, by Fuel.
    reviewerLimit = upToByFuel 2 10 30
    -- Run by @flows/steps.nix@'s runner of @review_code@, which "State.Table" checks.
    reviewers :: Group 'Ctx
    reviewers = Group "reviewers" (Agents Fan.reviewLead)

type ArchitectS =
    DoS Fuel
        :>> DiscussS
                '[ '("explain", 'Ctx)
                 , '("review", 'Ctx)
                 , '("finalize", 'Ctx)
                 , '("engineer", 'Ctx)
                 ]
                '[ DoS Explain
                 , ScopeS (CappedS (ForkS (DoS ReviewCode)))
                 , LoopS (DeriskS :>> ProposeS)
                    :>> DoS Adopt
                    :>> ChoiceS
                            'Ctx
                            '[ '("issue", 'Ctx), '("doc", 'Ctx), '("notes", 'Ctx)]
                            '[DoS WriteTicket, DoS Doc, IdS]
                 , CappedS (DoS Brief) :>> CaseS '[ForkS (HandleS PickE EngineerS), IdS]
                 ]
        :>> ScopeS AwaitS
        :>> AwaitS
