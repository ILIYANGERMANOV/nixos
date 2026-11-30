# Elixir's editor tooling. Projects bring their own Elixir and OTP through
# their dev shell; Expert builds its engine with whichever `elixir` it finds
# on PATH, so only the language server is installed globally.
{ expert }:
{
  # The language server alone, for what checks the editor's use of it.
  lsp = expert;

  workstation.packages = [ expert ];
}
