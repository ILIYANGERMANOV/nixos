{ role }:
{
  description = "Audits a QA run's verdicts against its artifacts: keeps a Pass only when a screenshot or frame shows it, else turns it Unverified with the reason. Never reruns or edits.";
  instructions = [ (role ./role.md) ];
}
