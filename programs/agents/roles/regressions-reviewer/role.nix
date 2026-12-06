{ role }:
{
  description = "Checks one diff for a review-lead: does it break its first run, or a caller, stored row or flow that worked. Changes nothing.";
  family = "reviewer";
  instructions = [ (role ./role.md) ];
}
