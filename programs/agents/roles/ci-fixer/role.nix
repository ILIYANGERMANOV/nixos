{ role }:
{
  description = "Fixes a PR's failing checks or rebases its branch, commits and pushes, and updates the body when the fix changes it. Spawns nobody.";
  instructions = [ (role ./role.md) ];
}
