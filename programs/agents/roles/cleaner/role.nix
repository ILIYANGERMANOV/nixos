{ role }:
{
  description = "Cuts a branch's diff to what its plan and requirements ask: deletes the rest, checks, commits and pushes, and hands back what it deleted.";
  instructions = [ (role ./role.md) ];
}
