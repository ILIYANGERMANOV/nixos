{- | The architect flow: a talk with the user about a design, at the level
each answer needs. One discussion, the agent's choice each round: explain,
ask a design question, spawn a researcher on a fact gap or a review-lead on
code, finalize the talk's design, or write a prompt. Finalize derisks,
plans, refines and settles the design as the engineer's plan, adopts it
back into the talk, then delivers it as an issue, a repo doc or notes only.
A prompt is for an engineer or a 10x: the agent gives it to the user, or
spawns a child engineer on an engineer's prompt, with no second confirm.
@enough@ waits for every researcher and merges their notes; the run then
waits for every review-lead and child engineer, and its end names the
notes, the issue's url and the children's PRs, each if there is one.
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

{- | One spawned engineer per run: the cap counts the spawn arm's 'Brief',
as a 'Fork' of a whole flow takes no cap. Another needs the user's yes.
Given prompts, an engineer's or a 10x's, take no cap, so one run yields many.
So the agent picks give or spawn before it writes the prompt. Each fork sits
in a scope with its 'Await', as a group is named in its scope; the spawn
arm's and the 10x's 'Brief' each sit in a scope, as one step drawn twice in
a scope is one state. The architect forks no 10x.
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
                    :& #prompt
                    :-> choice
                        "prompt_kind"
                        ( #engineer
                            :-> choice
                                "prompt_how"
                                ( #give
                                    :-> Do Brief
                                    :& #spawn
                                    :-> Scope "spawn" (upTo 1 Extend (Step Brief))
                                    :> Fork delegates engineer
                                    :& End
                                )
                            :& #10x
                            :-> Scope "10x" (Do Brief)
                            :& End
                        )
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
                 , '("prompt", 'Ctx)
                 ]
                '[ DoS Explain
                 , ScopeS (CappedS (ForkS (DoS ReviewCode)))
                 , LoopS (DeriskS :>> ProposeS)
                    :>> DoS Adopt
                    :>> ChoiceS
                            'Ctx
                            '[ '("issue", 'Ctx), '("doc", 'Ctx), '("notes", 'Ctx)]
                            '[DoS WriteTicket, DoS Doc, IdS]
                 , ChoiceS
                    'Ctx
                    '[ '("engineer", 'Ctx), '("10x", 'Ctx)]
                    '[ ChoiceS
                        'Ctx
                        '[ '("give", 'Ctx), '("spawn", 'Ctx)]
                        '[ DoS Brief
                         , ScopeS (CappedS (DoS Brief))
                            :>> ForkS (HandleS PickE EngineerS)
                         ]
                     , ScopeS (DoS Brief)
                     ]
                 ]
        :>> ScopeS AwaitS
        :>> AwaitS
