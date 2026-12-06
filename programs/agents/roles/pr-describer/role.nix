{ role }:
{
  description = "Writes a PR body's facts (row R0) and fixes the final review's picked rows, at the engineer's describe step. Commits and pushes.";
  instructions = [ (role ./role.md) ];
}
