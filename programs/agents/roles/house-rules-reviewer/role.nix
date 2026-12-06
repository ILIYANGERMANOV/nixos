{ role }:
{
  description = "Checks one diff for a review-lead against the written house rules, DRY first, each finding quoting its rule. Changes nothing.";
  family = "reviewer";
  instructions = [ (role ./role.md) ];
}
