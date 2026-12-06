{ role }:
{
  description = "Refactors a diff without changing behaviour: applies the small items, checks, commits and pushes, and hands back the big ones as proposals.";
  instructions = [ (role ./role.md) ];
}
