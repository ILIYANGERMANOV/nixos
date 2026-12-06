{ role }:
{
  description = "Checks one requirement group against a diff for a review-lead: a verdict per requirement, then its findings. Changes nothing.";
  family = "reviewer";
  instructions = [ (role ./role.md) ];
}
