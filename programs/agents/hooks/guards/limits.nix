# The guards' limits, one source: each reaches its guard script through a
# placeholder, and the prose rules that name them are checked against them
# (the `owned` pass in programs/agents/default.nix).
{
  # read-guard: the most bytes one read may put into context.
  readBytes = 16 * 1024;
  # wait-guard: past this many tokens of context, a long check is handed back.
  checkHandbackTokens = 60000;
  # wait-guard and context-guard: a check longer than this many minutes is long.
  longCheckMinutes = 4;
}
