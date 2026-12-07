{ role }:
{
  description = "Runs a pre-mortem on the research before a plan: assumes the plan failed and finds why. Writes a notes file; changes nothing else.";
  instructions = [ (role ./role.md) ];
  effort = "medium";
  family = "researcher";
}
