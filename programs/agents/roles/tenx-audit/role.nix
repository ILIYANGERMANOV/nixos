{ role }:
{
  description = "Audits a finished 10x-engineer run: tasks settled with reasons, issues closed or left open as they should be, nothing pending, merged worktrees gone. Reports and never closes anything.";
  instructions = [ (role ./role.md) ];
}
