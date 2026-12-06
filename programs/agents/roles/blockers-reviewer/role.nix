{ role }:
{
  description = "Hunts one diff's blockers for a review-lead: security holes and irreversible damage, each unrefuted one Major. Changes nothing.";
  family = "reviewer";
  instructions = [ (role ./role.md) ];
}
