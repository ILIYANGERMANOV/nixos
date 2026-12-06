{ role }:
{
  description = "Writes the QA plan for one pull request: happy and unhappy path items, prerequisites, conflicts and blockers. Plans only; never runs the plan.";
  instructions = [ (role ./role.md) ];
  effort = "medium";
  family = "researcher";
}
