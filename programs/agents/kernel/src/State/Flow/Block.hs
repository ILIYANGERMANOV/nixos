{- | #351's flow library: the small typed flows the named flows compose. Each
is a flow the skills share today, and carries its own budgets as 'PerFuel'
values, so a flow names these flows rather than their steps.
-}
module State.Flow.Block (
    agree,
    AgreeS,
    gather,
    gatherName,
    GatherS,
    gatherResearcherLimit,
    research,
    ResearchS,
    researchLoop,
    ResearchLoopS,
    discuss,
    DiscussS,
    propose,
    ProposeS,
    build,
    BuildS,
    fixReReview,
    review,
    ReviewS,
    describe,
    DescribeS,
    ship,
    ShipS,
    delegates,
) where

import Data.Typeable (Typeable)
import GHC.TypeLits (Symbol)
import State.Category.Flow (
    AgentRole (..),
    Branch (..),
    Branches (..),
    CapTarget (..),
    Flow (..),
    Group (..),
    Name (..),
    Runner (..),
    Shape (..),
 )
import State.Category.Fuel (PerFuel (..), SkipWhen (..))
import State.Category.Meter (AtCap (..), Limit (..))
import State.Category.Ty (Summands, Ty, TyOf (..))
import State.Flow.Combinator (
    ChoiceLoopS,
    ParallelS,
    SkippableS,
    choiceLoop,
    parallel,
    skippable,
    skippableBlock,
    upTo,
    upToByFuel,
 )
import State.Flow.Role.Review (ReviewRunS, reviewRun)
import State.FlowName (FlowName (EngineerFlow, ReviewFlow))
import State.Step.Build (BuildStep (..), Sing (..))
import State.Step.Fan qualified as Fan
import State.Step.Gather (GatherStep (..), Sing (..))
import State.Step.Pick (Over, PickLabels)
import State.Step.Plan (PlanStep (..), Sing (..), refineName)
import State.Step.Review (ReviewStep (..), Sing (..))
import State.Step.Ship (ShipStep (..), Sing (..))

{- | Gather and propose until a plan is confirmed: both flows open with it.
'settle' caps the adjusted plans by Fuel, then a stop: a plan that never
settles needs the user.
-}
agree :: Flow AgreeS 'Ctx 'Nothing 'Plan
agree = Loop "plan" (gather :> propose)

type AgreeS = LoopS (GatherS :>> ProposeS)

{- | The agent's choice, until it has enough: spawn a researcher on a fact
gap, in the background, or interview the user. More researchers may follow
any answer; @enough@ waits for every researcher to hand back, then merges
their notes. Its meters are the researchers and the questions; at either cap
the user is asked whether to go on, and @extend@ grants both again.
-}
gather :: Flow GatherS 'Ctx 'Nothing 'Ctx
gather =
    researchLoop
        gatherName
        gatherResearcherLimit
        (#interview :-> Capped questionLimit Extend (Step Interview) :& End)
  where
    -- The questions the user is asked in an interview, by Fuel.
    questionLimit = upToByFuel 15 60 200

-- | The gathering's loop and pick state.
gatherName :: Name
gatherName = "gather"

type GatherS = ResearchLoopS '[ '("interview", 'Ctx)] '[CappedS (DoS Interview)]

{- | Researchers alone, up to the given cap, until the agent has enough: the
facts before a ticket opens. Named apart from its action, @research@, as a
pick's state is its name.
-}
research :: PerFuel Limit -> Flow ResearchS 'Ctx 'Nothing 'Ctx
research cap = researchLoop "exploring" cap End

type ResearchS = ResearchLoopS '[] '[]

{- | The design discussion named @name@: spawn a researcher on a fact gap, or
ask the user design questions, each explained before it is asked, then the
other actions; @extend@ grants both budgets again at the user's yes.
-}
discuss ::
    ( Summands ('("enough", 'Ctx) ': '("research", 'Ctx) ': '("discuss", 'Ctx) ': ss)
    , Over 'Ctx ss
    , PickLabels
        ('("enough", 'Ctx) ': '("research", 'Ctx) ': '("discuss", 'Ctx) ': ss)
        ('("enough", 'Ctx) ': '("research", 'Ctx) ': '("discuss", 'Ctx) ': ss)
    , Typeable ss
    ) =>
    Name ->
    Branches bs ss 'Nothing 'Ctx ->
    Flow (DiscussS ss bs) 'Ctx 'Nothing 'Ctx
discuss name actions =
    researchLoop
        name
        designResearcherLimit
        (#discuss :-> Capped designQuestionLimit Extend (Step Discuss) :& actions)
  where
    -- The researchers a design spawns, by Fuel: the architect's and the chief's discussion.
    designResearcherLimit = upToByFuel 10 60 200
    -- The design questions the user is asked in a discussion, by Fuel.
    designQuestionLimit = upToByFuel 50 200 500

type DiscussS :: [(Symbol, Ty)] -> [Shape] -> Shape
type DiscussS ss bs =
    ResearchLoopS ('("discuss", 'Ctx) ': ss) (CappedS (DoS Discuss) ': bs)

{- | A 'choiceLoop' named @name@ whose first action, @research@, spawns
researchers up to the cap and whose @enough@ merges their notes, both in its
scope, then the other actions. The name is the pick's state and the
researchers' scope.
-}
researchLoop ::
    ( Summands ('("enough", 'Ctx) ': '("research", 'Ctx) ': ss)
    , Over 'Ctx ss
    , PickLabels
        ('("enough", 'Ctx) ': '("research", 'Ctx) ': ss)
        ('("enough", 'Ctx) ': '("research", 'Ctx) ': ss)
    , Typeable ss
    ) =>
    Name ->
    PerFuel Limit ->
    Branches bs ss 'Nothing 'Ctx ->
    Flow (ResearchLoopS ss bs) 'Ctx 'Nothing 'Ctx
researchLoop name cap actions = choiceLoop name merged (#research :-> researchersOf :& actions)
  where
    -- Researchers up to the cap: each spawn starts a child of the group. In
    -- the choice's scope, as one flow may hold two choices that research.
    researchersOf = Scope name (Capped cap Extend (ForkOf researchers Research))
    -- Every researcher's hand-back, awaited, then merged into the notes: a choice's @enough@.
    merged = Scope name (Await researchers :> Do Notes)
    -- The researchers a choice spawns, each handing back its facts: the group's state is its 'Await'.
    -- Run by @flows/steps.nix@'s runner of @research@, which "State.Table" checks.
    researchers = Group "researchers" (Agents (AgentRole "researcher"))

type ResearchLoopS :: [(Symbol, Ty)] -> [Shape] -> Shape
type ResearchLoopS ss bs =
    ChoiceLoopS 'Ctx ('("research", 'Ctx) ': ss) MergedS (ResearchersS ': bs)

type ResearchersS = ScopeS (CappedS (ForkS (DoS Research)))

type MergedS = ScopeS (AwaitS :>> DoS Notes)

-- | The researchers a gathering spawns, by Fuel: one at Low, one per open fact group at Max.
gatherResearcherLimit :: PerFuel Limit
gatherResearcherLimit = PerFuel (UpTo 1) (UpTo 10) PerGroup

-- | Write the plan, refine it, then settle it with the user.
propose :: Flow ProposeS 'Ctx ('Just 'Plan) 'Ctx
propose = Do PlanS :> refine :> settle

type ProposeS = DoS PlanS :>> SkippableS 'Plan RefineS :>> SettleS

{- | Present the plan and confirm it, at every level. Questions about it
present it again, with the answers, up to a cap per plan round by Fuel;
then the user is asked whether to go on. A confirmed plan exits; an adjusted
one takes the user's correction and goes back round, up to a cap by Fuel,
then a stop.
-}
settle :: Flow SettleS 'Plan ('Just 'Plan) 'Ctx
settle =
    Loop "questions" (Do Present :> Capped questionLimit Extend (Step Confirm))
        :> Case
            (#confirmed :-> Exit :& #adjusted :-> Capped roundLimit Stop (Step Adjust) :& End)
  where
    questionLimit = upToByFuel 10 20 50
    roundLimit = upToByFuel 5 10 30

type SettleS =
    LoopS (DoS Present :>> CappedS (DoS Confirm))
        :>> CaseS '[ExitS, CappedS (DoS Adjust)]

{- | The passes that refine a plan, in order: add or drop one here. Each
hands back findings; the lead alone edits the plan. Low may skip the block
on a trivial task; Balanced and Max run it. Besides its Fuel, a plan
settled without the user skips it ('refineName').
-}
refine :: Flow (SkippableS 'Plan RefineS) 'Plan 'Nothing 'Plan
refine =
    skippableBlock refineName (PerFuel Skippable Never Never) $
        Do SimplifyP :> Do StandardsP :> Do AlignP

type RefineS = DoS SimplifyP :>> DoS StandardsP :>> DoS AlignP

{- | @draft@ opens the draft PR before the first commit, so each slice's
branch starts off the PR branch. At @slice@ the lead draws the plan as a
graph of slices; an implementer builds each, and the group's await is left
by itself once every live slice is settled: merged or dropped. @implement@
joins the slices' diffs at once. Balanced skips the refactor at or below
100 changed lines, Low on a trivial task. Then the 'review'.

The feedback loop: the review's end (a final pick or a clean re-review)
reaches @feedback@. @feedback.again@ is the back-arrow to @slice@, which
spends a re-entry; @feedback.done@ leaves the loop for describe. A slice
edit after implement also moves the run to @feedback@, off any drawn edge,
as a reopen moves it. Re-entries are capped by Fuel, then the user is
asked.
-}
build :: Flow BuildS 'Plan 'Nothing 'Diff
build =
    Do Draft
        :> Loop
            "feedback"
            ( Do SliceS
                :> parallel implementers (Do ImplementSlice)
                :> Do Implement
                :> skippable Refactor (PerFuel Skippable (AtOrBelow 100) Never)
                :> review
                :> Capped (upToByFuel 2 5 20) Extend (Step Feedback)
                :> Case (#again :-> Id :& #done :-> Exit :& End)
            )
  where
    -- The slices' workers: the await waits on the slices too ('Fan.awaitedNamed').
    implementers = Group Fan.implementers (Agents Fan.implementer)

type BuildS =
    DoS Draft
        :>> LoopS
                ( DoS SliceS
                    :>> ParallelS (DoS ImplementSlice)
                    :>> DoS Implement
                    :>> SkippableS 'Diff (DoS Refactor)
                    :>> ReviewS
                    :>> CappedS (DoS Feedback)
                    :>> CaseS '[IdS, ExitS]
                )

{- | The review block, one 'Diff' in and one out, so another flow can glue it
in: whoever does supplies the requirements the diff must meet. It forks a
child review run (@state init --parent --flow review@), which reviews the
diff against the parent's requirements, and waits for its hand-back; the
judged join then hands its findings to pick, which reads the child's
judgement. A clean child review reaches pick with no rows: pick takes
@final@.
-}
review :: Flow ReviewS 'Diff 'Nothing 'Diff
review = Fork reviews reviewRun :> Await reviews :> Do Judged :> fixReReview
  where
    -- Named as the engineer's state was: the await's state is @review@, the fork's @spawn_review@.
    reviews = Group "review" (ChildRuns ReviewFlow)

type ReviewS = ForkS ReviewRunS :>> AwaitS :>> DoS Judged :>> FixReReviewS

{- | Pick, fix and re-review the fix until a pick is final or a re-review
clean. Each @pick.loop@ spends a re-review, #351's @n(m)@: once none is
left, pick offers only @pick.final@.
-}
fixReReview :: Flow FixReReviewS 'Findings 'Nothing 'Diff
fixReReview =
    Loop
        "fix"
        (Capped (upToByFuel 1 6 20) Refuse (Step PickRows) :> Do Fix :> Do ReReview)

type FixReReviewS = LoopS (CappedS (DoS PickRows) :>> DoS Fix :>> DoS ReReview)

{- | @describe@ writes the prose, @visual@ adds its visuals and @simplify_pr@
trims it: @visual@ and @simplify_pr@ are never skipped (the Keep law).
-}
describe :: Flow DescribeS 'Diff 'Nothing 'PR
describe = Do Describe :> Do Visual :> Do SimplifyPR

type DescribeS = DoS Describe :>> DoS Visual :>> DoS SimplifyPR

{- | No level skips @ready@: a round on an existing PR leaves its PR as it
is, by its task's shape, and records the url it keeps.
-}
ship :: Flow ShipS 'PR 'Nothing 'PR
ship =
    Loop "ci" (Do AwaitCi :> upTo 5 Stop (Step FixPR))
        :> Do Ready
        :> Case (#done :-> Id :& #skipped :-> Id :& End)

type ShipS =
    LoopS (DoS AwaitCi :>> CappedS (DoS FixPR)) :>> DoS Ready :>> CaseS '[IdS, IdS]

{- | The child engineer runs a lead hands a request to whole, each beside it:
its init (@state init --parent@) at the fork is its spawn. An engineer's, or a
10x's: the child's own init names its flow, as the body is not drawn.
-}
delegates :: Group 'PR
delegates = Group "delegates" (ChildRuns EngineerFlow)
