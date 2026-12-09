{ role }:
{
  description = "Hunts one diff's blockers for a review-lead: security holes and irreversible damage, each unrefuted one a Blocker. Changes nothing.";
  family = "reviewer";
  instructions = [ (role ./role.md) ];
}
