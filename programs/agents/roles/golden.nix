# The role records as they were written by hand before stage A (#360 call
# 17), plus their `operations` and the roles added since: lib/derive.nix's
# derivation must equal them. A change here is a reviewed change to what a
# role may do.
{
  align-plan = {
    capabilities = [
      "read"
      "shell"
    ];
    skills = [ ];
    operations = [ ];
    prose = [
      "topics/engineering.md"
      "topics/fuel.md"
      "topics/glossary.md"
    ];
  };
  checker = {
    capabilities = [
      "read"
      "shell"
    ];
    skills = [ ];
    operations = [ ];
    prose = [ ];
  };
  ci-fixer = {
    capabilities = [
      "read"
      "edit"
      "shell"
    ];
    skills = [ ];
    operations = [ ];
    prose = [
      "shared/building.md"
      "topics/engineering.md"
      "topics/glossary.md"
    ];
  };
  engineer = {
    capabilities = [
      "read"
      "edit"
      "shell"
      "delegate"
    ];
    skills = [ "engineer" ];
    operations = [
      "ask"
      "await"
      "notify"
      "spawn:align-plan"
      "spawn:checker"
      "spawn:ci-fixer"
      "spawn:cleaner"
      "spawn:fixer"
      "spawn:generalizer"
      "spawn:implementer"
      "spawn:pr-describer"
      "spawn:pr-simplifier"
      "spawn:pr-visualizer"
      "spawn:refactorer"
      "spawn:researcher"
      "spawn:review-lead"
      "spawn:simplify-plan"
      "spawn:standards-plan"
    ];
    prose = [
      "topics/engineering.md"
      "topics/fuel.md"
      "topics/glossary.md"
      "topics/fuel-lead.md"
      "topics/state-lead.md"
    ];
  };
  fixer = {
    capabilities = [
      "read"
      "edit"
      "shell"
    ];
    skills = [ ];
    operations = [ ];
    prose = [
      "shared/building.md"
      "topics/engineering.md"
      "topics/glossary.md"
    ];
  };
  implementer = {
    capabilities = [
      "read"
      "edit"
      "shell"
    ];
    skills = [ ];
    operations = [ ];
    prose = [
      "shared/building.md"
      "topics/engineering.md"
      "topics/glossary.md"
    ];
  };
  pr-describer = {
    capabilities = [
      "read"
      "edit"
      "shell"
    ];
    skills = [ "pr-description" ];
    operations = [ ];
    prose = [
      "shared/building.md"
      "topics/engineering.md"
      "topics/glossary.md"
    ];
  };
  pr-simplifier = {
    capabilities = [
      "read"
      "edit"
      "shell"
    ];
    skills = [ "pr-description" ];
    operations = [ ];
    prose = [
      "shared/building.md"
      "topics/engineering.md"
      "topics/glossary.md"
    ];
  };
  pr-visualizer = {
    capabilities = [
      "read"
      "edit"
      "shell"
    ];
    skills = [ "pr-description" ];
    operations = [ ];
    prose = [
      "shared/building.md"
      "topics/engineering.md"
      "topics/glossary.md"
    ];
  };
  qa-planner = {
    capabilities = [
      "read"
      "shell"
      "web"
    ];
    skills = [ ];
    operations = [ ];
    prose = [
      "shared/researching.md"
      "topics/engineering.md"
      "topics/fuel.md"
      "topics/glossary.md"
    ];
  };
  qa-runner = {
    capabilities = [
      "read"
      "edit"
      "shell"
      "web"
    ];
    skills = [ ];
    operations = [ ];
    prose = [ "topics/engineering.md" ];
  };
  cleaner = {
    capabilities = [
      "read"
      "edit"
      "shell"
    ];
    skills = [ ];
    operations = [ ];
    prose = [
      "shared/building.md"
      "topics/engineering.md"
      "topics/glossary.md"
    ];
  };
  refactorer = {
    capabilities = [
      "read"
      "edit"
      "shell"
    ];
    skills = [ ];
    operations = [ ];
    prose = [
      "shared/building.md"
      "topics/engineering.md"
      "topics/glossary.md"
      "topics/fuel.md"
    ];
  };
  researcher = {
    capabilities = [
      "read"
      "shell"
      "web"
    ];
    skills = [ ];
    operations = [ ];
    prose = [
      "shared/researching.md"
      "topics/engineering.md"
      "topics/fuel.md"
      "topics/glossary.md"
    ];
  };
  reviewer = {
    capabilities = [
      "read"
      "shell"
    ];
    skills = [ ];
    operations = [ ];
    prose = [
      "shared/bar.md"
      "topics/engineering.md"
      "topics/fuel.md"
      "topics/glossary.md"
    ];
  };
  requirement-reviewer = {
    capabilities = [
      "read"
      "shell"
    ];
    skills = [ ];
    operations = [ ];
    prose = [
      "shared/bar.md"
      "shared/regressions.md"
      "topics/engineering.md"
      "topics/fuel.md"
      "topics/glossary.md"
    ];
  };
  skill-dry-run = {
    capabilities = [
      "read"
      "shell"
    ];
    skills = [ ];
    operations = [ ];
    prose = [
      "topics/engineering.md"
      "topics/fuel.md"
      "topics/glossary.md"
    ];
  };
  tenx-audit = {
    capabilities = [
      "read"
      "shell"
    ];
    skills = [ ];
    operations = [ ];
    prose = [
      "topics/engineering.md"
      "topics/fuel.md"
      "topics/glossary.md"
    ];
  };
  qa-evidence = {
    capabilities = [
      "read"
      "shell"
    ];
    skills = [ ];
    operations = [ ];
    prose = [
      "topics/engineering.md"
      "topics/fuel.md"
      "topics/glossary.md"
    ];
  };
  blockers-reviewer = {
    capabilities = [
      "read"
      "shell"
    ];
    skills = [ ];
    operations = [ ];
    prose = [
      "shared/bar.md"
      "shared/blockers.md"
      "topics/engineering.md"
      "topics/fuel.md"
      "topics/glossary.md"
    ];
  };
  regressions-reviewer = {
    capabilities = [
      "read"
      "shell"
    ];
    skills = [ ];
    operations = [ ];
    prose = [
      "shared/bar.md"
      "shared/regressions.md"
      "topics/engineering.md"
      "topics/fuel.md"
      "topics/glossary.md"
    ];
  };
  house-rules-reviewer = {
    capabilities = [
      "read"
      "shell"
    ];
    skills = [ ];
    operations = [ ];
    prose = [
      "shared/bar.md"
      "topics/engineering.md"
      "topics/fuel.md"
      "topics/glossary.md"
    ];
  };
  data-model-reviewer = {
    capabilities = [
      "read"
      "shell"
    ];
    skills = [ ];
    operations = [ ];
    prose = [
      "shared/bar.md"
      "shared/data-model.md"
      "topics/engineering.md"
      "topics/fuel.md"
      "topics/glossary.md"
    ];
  };
  scream-reviewer = {
    capabilities = [
      "read"
      "shell"
    ];
    skills = [ ];
    operations = [ ];
    prose = [
      "shared/bar.md"
      "topics/engineering.md"
      "topics/fuel.md"
      "topics/glossary.md"
    ];
  };
  tests-reviewer = {
    capabilities = [
      "read"
      "shell"
    ];
    skills = [ ];
    operations = [ ];
    prose = [
      "shared/bar.md"
      "topics/engineering.md"
      "topics/fuel.md"
      "topics/glossary.md"
    ];
  };
  review-lead = {
    capabilities = [
      "read"
      "shell"
      "delegate"
    ];
    skills = [ ];
    operations = [
      "spawn:researcher"
      "spawn:reviewer"
    ];
    prose = [
      "shared/bar.md"
      "shared/blockers.md"
      "shared/data-model.md"
      "topics/engineering.md"
      "topics/fuel.md"
      "topics/glossary.md"
    ];
  };
  simplify-plan = {
    capabilities = [
      "read"
      "shell"
      "web"
    ];
    skills = [ ];
    operations = [ ];
    prose = [
      "shared/researching.md"
      "topics/engineering.md"
      "topics/fuel.md"
      "topics/glossary.md"
    ];
  };
  skeptic = {
    capabilities = [
      "read"
      "shell"
      "web"
    ];
    skills = [ ];
    operations = [ ];
    prose = [
      "shared/researching.md"
      "topics/engineering.md"
      "topics/fuel.md"
      "topics/glossary.md"
    ];
  };
  spike = {
    capabilities = [
      "read"
      "edit"
      "shell"
      "web"
    ];
    skills = [ ];
    operations = [ ];
    prose = [
      "shared/researching.md"
      "topics/engineering.md"
      "topics/fuel.md"
      "topics/glossary.md"
    ];
  };
  standards-plan = {
    capabilities = [
      "read"
      "shell"
      "web"
    ];
    skills = [ ];
    operations = [ ];
    prose = [
      "shared/researching.md"
      "topics/engineering.md"
      "topics/fuel.md"
      "topics/glossary.md"
    ];
  };
  generalizer = {
    capabilities = [
      "read"
      "shell"
      "web"
    ];
    skills = [ ];
    operations = [ ];
    prose = [
      "shared/researching.md"
      "topics/engineering.md"
      "topics/fuel.md"
      "topics/glossary.md"
    ];
  };
}
