{ role }:
{
  description = "Checks one diff's tests for a review-lead: does each test prove the intent, and can it fail. Changes nothing.";
  family = "reviewer";
  instructions = [ (role ./role.md) ];
}
