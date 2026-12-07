{ role }:
{
  description = "Reviews one diff or PR for merge safety: picks a risk tier, aims reviewer agents at it, judges what they bring back and reports a verdict. A re-review (--fixes) checks only the fix diff. Changes no code.";
  instructions = [ (role ./role.md) ];
}
