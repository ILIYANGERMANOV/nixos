{ role }:
{
  description = "Walks a changed skill on a toy task by reading it, as a small model would, and returns rows for a fixer: ambiguity, contradiction, dead reference, missing output. Changes nothing.";
  instructions = [ (role ./role.md) ];
}
