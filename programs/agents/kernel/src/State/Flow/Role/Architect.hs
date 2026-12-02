{- | The architect flow: a talk with the user about a design, at the level
each answer needs. One discussion, the agent's choice each round: explain,
ask a design question, spawn a researcher on a fact gap or a review-lead on
code, both in the background, write the issue or a doc, or brief one child
engineer, which starts once the user confirms the brief. @enough@ waits for
every researcher and merges their notes; the run then waits for every
review-lead and the child engineer, and its end names the notes, the issue's
url and the child's PR, each if there is one.
-}
module State.Flow.Role.Architect (architect, ArchitectS) where

import State.Category.Effect (Eff (PickE), Handler (PickHandler))
import State.Category.Flow (
    AgentRole (..),
    Branch (..),
    Branches (..),
    CapTarget (..),
    Flow (..),
    Group (..),
    Shape (..),
 )
import State.Category.Fuel (PerFuel (..))
import State.Category.Meter (AtCap (..), Limit (..))
import State.Category.Ty (TyOf (..))
import State.Flow.Block (DiscussS, delegates, discuss)
import State.Flow.Combinator (upTo)
import State.Flow.Role.Engineer (EngineerS, engineer)
import State.Step.Fuel (FuelStep (Fuel), Sing (Fuel))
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
                    :& #issue
                    :-> Do WriteTicket
                    :& #doc
                    :-> Do Doc
                    :& #engineer
                    :-> upTo 1 Extend (Step Brief)
                    :> Case (#confirmed :-> Fork delegates engineer :& #adjusted :-> Id :& End)
                    :& End
                )
            :> Scope "review" (Await reviewers)
            :> Await delegates
  where
    -- The review-leads a talk spawns, by Fuel.
    reviewerLimit = UpTo <$> PerFuel 2 10 30
    -- Run by @flows/steps.nix@'s runner of @review_code@, which "State.Table" checks.
    reviewers :: Group 'Ctx
    reviewers = Group "reviewers" (AgentRole "review-lead")

type ArchitectS =
    DoS Fuel
        :>> DiscussS
                '[ '("explain", 'Ctx)
                 , '("review", 'Ctx)
                 , '("issue", 'Ctx)
                 , '("doc", 'Ctx)
                 , '("engineer", 'Ctx)
                 ]
                '[ DoS Explain
                 , ScopeS (CappedS (ForkS (DoS ReviewCode)))
                 , DoS WriteTicket
                 , DoS Doc
                 , CappedS (DoS Brief) :>> CaseS '[ForkS (HandleS PickE EngineerS), IdS]
                 ]
        :>> ScopeS AwaitS
        :>> AwaitS
