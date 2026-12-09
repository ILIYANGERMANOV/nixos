{ role }:
{
  description = "Reviews one diff or PR for merge safety: plans the review, aims reviewer agents at it, triages what they bring back and hands back. A re-review (--fixes) checks only the fix diff. Changes no code.";
  instructions = [ (role ./role.md) ];
}
