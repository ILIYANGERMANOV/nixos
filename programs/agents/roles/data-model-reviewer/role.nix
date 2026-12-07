{ role }:
{
  description = "Checks one diff's tables, types and state for a review-lead: contradictory, derived, unconstrained or lost data. Changes nothing.";
  family = "reviewer";
  instructions = [ (role ./role.md) ];
}
