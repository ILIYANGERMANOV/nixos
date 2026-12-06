# The size budget every agent program shares, in tokens of what the repository
# controls, measured here in bytes that budget-compare converts: the lead's
# instructions; `shared`, the instructions every role starts with (`forAll`),
# counted once; and `loads`, what one kind of agent reads for its work beyond
# them - its role's own instructions, the SKILL.md of each skill it preloads and
# the references it reads - plus the repository's own instructions. A vendor
# measures what only its format adds, appends those lines, and holds both to
# `ceilings` and its own.
#
# A rise in budget.json is the visible diff that says a change costs every agent
# more start-up context.
{
  pkgs,
  lib,
  # name -> skill directory, the catalog.
  skills,
  roles,
  renderRole,
  # The instructions monoid's identity: a role's own fragments, no `forAll`.
  empty,
}:

let
  # A role's references, beyond the skills it preloads.
  reads =
    let
      review = "${skills.pragmatic-review}/references";
    in
    {
      # A requirement group, which the first group's regressions fold reaches.
      requirement-reviewer = [
        "${review}/bar.md"
        "${review}/regressions.md"
      ];
      review-lead = [
        "${review}/first-pass.md"
        "${review}/bar.md"
      ];
      blockers-reviewer = [
        "${review}/bar.md"
        "${review}/blockers.md"
      ];
      regressions-reviewer = [
        "${review}/bar.md"
        "${review}/regressions.md"
      ];
      data-model-reviewer = [
        "${review}/bar.md"
        "${review}/data-model.md"
      ];
      house-rules-reviewer = [ "${review}/bar.md" ];
      scream-reviewer = [ "${review}/bar.md" ];
      tests-reviewer = [ "${review}/bar.md" ];
    };

  # Keyed by the records, so a new role has no ceiling in budget.json and fails
  # the check until it gets one.
  roleLoads = lib.mapAttrs (
    name: role:
    renderRole empty role.instructions
    ++ map (skill: "${skills.${skill}}/SKILL.md") role.skills
    ++ reads.${name} or [ ]
  ) roles;

  # `<ceiling key> <subject> <bytes>` lines.
  #   leads            - subject -> a lead's rendered instructions file
  #   roleInstructions - the instructions roles are rendered with, measured
  #                      once as `shared` at their largest
  #   repoInstructions - the repository's own instructions file
  sizes =
    {
      leads,
      roleInstructions,
      repoInstructions,
    }:
    let
      loads = roleLoads // {
        shared = renderRole roleInstructions [ ];
        repo-instructions = [ repoInstructions ];
      };
    in
    pkgs.runCommand "agent-budget-sizes" { } ''
      ${lib.concatStrings (
        lib.mapAttrsToList (subject: file: ''
          echo "instructions ${subject} $(wc -c <${file})" >>"$out"
        '') leads
      )}
      ${lib.concatStrings (
        lib.mapAttrsToList (name: files: ''
          cat ${lib.concatMapStringsSep " " (file: lib.escapeShellArg "${file}") files} >load
          echo "${name} - $(wc -c <load)" >>"$out"
        '') loads
      )}
    '';

in
{
  inherit sizes;
  ceilings = ../../budget.json;
}
