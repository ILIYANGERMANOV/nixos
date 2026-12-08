{ role }:
{
  description = "Runs a pre-mortem on the research so far: assumes the work failed and finds why. Writes a notes file; changes nothing else.";
  instructions = [ (role ./role.md) ];
  effort = "medium";
  family = "researcher";
}
