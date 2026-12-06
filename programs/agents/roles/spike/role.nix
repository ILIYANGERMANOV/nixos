{ role }:
{
  description = "Answers one technical question with a verdict and evidence, from a throwaway prototype if needed. Writes only in its throwaway clone or worktree and /tmp; never pushes.";
  instructions = [ (role ./role.md) ];
  effort = "medium";
  family = "researcher";
}
