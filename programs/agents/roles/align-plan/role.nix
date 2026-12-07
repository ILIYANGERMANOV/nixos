{ role }:
{
  description = "Checks a plan against the engineering instructions and the repository's own rules. Writes a findings table to the notes directory; never edits the plan.";
  instructions = [ (role ./role.md) ];
}
