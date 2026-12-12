# OpenCode, as three flavors (see flavor.nix):
#
# - opencode-kategory: the base, qa and local profiles, for a person at a
#   terminal;
# - opencode-kategory-headless: the same plus the headless profile, for a run
#   with nobody there, such as a CI job. Its lead answers every question
#   itself, and OpenCode's question tool is off;
# - opencode-kategory-review: headless without the qa and local profiles, for
#   a PR review in CI. It never runs /qa, so it leaves out the ~2.3 GiB of
#   browser tooling. It leaves out the local profile, made for a person's
#   machine, and it ignores the reviewed repo's own OpenCode config.
{
  pkgs,
  lib ? pkgs.lib,
  opencode,
  agents,
  # harness-dry-run's fake GitHub, for checks.opencode-headless's review.
  dryRunGh,
  ...
}:

let
  mkFlavor = import ./flavor.nix {
    inherit
      pkgs
      lib
      opencode
      agents
      ;
  };

  localProfiles = [
    agents.profiles.base
    agents.profiles.qa
    agents.profiles.local
  ];

  local = mkFlavor {
    name = "opencode-kategory";
    profiles = localProfiles;
  };

  # Nobody is there to pick an answer. `run` already denies the tool in a
  # new session; this says so in the config, where the check sees it.
  headlessPermission.question = "deny";

  headless = mkFlavor {
    name = "opencode-kategory-headless";
    profiles = localProfiles ++ [ agents.profiles.headless ];
    permission = headlessPermission;
  };

  reviewFlavor = {
    name = "opencode-kategory-review";
    profiles = [
      agents.profiles.base
      agents.profiles.headless
    ];
    permission = headlessPermission;
    # The reviewed PR is untrusted input: its opencode.json or .opencode/
    # plugin would otherwise load and run with the reviewer's tools
    # (CWE-829). OpenCode then also skips the repo's AGENTS.md and CLAUDE.md;
    # the review gathers the repo's rules itself.
    env.OPENCODE_DISABLE_PROJECT_CONFIG = "1";
    # No one reverts or undoes a headless review, and a snapshot costs time
    # on each step.
    snapshots = false;
  };
  review = mkFlavor reviewFlavor;
  # The same, its gh the fake one: a review offline, in a check.
  reviewOffline = mkFlavor (reviewFlavor // { gh = dryRunGh; });
in
{
  inherit (local) kategory;
  kategoryHeadless = headless.kategory;
  kategoryReview = review.kategory;
  # For `python-tests`: the opencode-kategory flavor's hook adapter.
  inherit (local) hookAdapter;

  # checks.opencode: the wrapper run offline against everything above.
  check = import ./check.nix {
    inherit pkgs lib;
    inherit (local) kategory;
    tiers = lib.mapAttrs (_: role: role.tier) agents.roles;
    inherit (local) leadRoles;
    inherit (local.profile) skills;
    # A role that may only read, rendered as the real ones are: none of them
    # is that narrow, as every one may run a shell.
    readOnlyRole =
      (local.renderRoles {
        read-only = agents.roles.reviewer // {
          name = "read-only";
          capabilities = [ "read" ];
        };
      } local.profile.instructions).read-only;
  };

  # checks.opencode-headless: the review flavor, headless without browser QA,
  # runs scripted agents to the end with nobody there, in two phases, each in
  # its own dir: a lead and a reviewer, each on its own model
  # (check-headless.sh), then a strict review over a fake PR whose spawns the
  # spawner starts, one reviewer hung and one failed
  # (check-headless-review.sh).
  checkHeadless =
    pkgs.runCommand "opencode-headless-check"
      {
        nativeBuildInputs = [
          # For the review's report, as its run read the PR.
          dryRunGh
          pkgs.git
          pkgs.jq
          pkgs.python3
        ];
        env = {
          kategory = lib.getExe review.kategory;
          plugin = "${review.kategory.configDir}/plugin/kategory.js";
          hook_manifest = review.hookAdapter.manifest;
          review_kategory = lib.getExe reviewOffline.kategory;
          state = lib.getExe agents.state;
          inherit ((import ./codegen/tools.nix).delegate) spawner;
          prelude = "${./headless-prelude.sh}";
          scripted_model = "${./scripted-model.py}";
        };
      }
      ''
        mkdir lead review
        (cd lead && bash ${./check-headless.sh})
        (cd review && bash ${./check-headless-review.sh})
        touch "$out"
      '';

  # checks.opencode-review-closure: the review flavor's closure holds no browser
  # QA, and its config holds none of the local profile's skills. Its output
  # links the wrapper, so Nix fails the build when anything it reaches is one
  # of the disallowed requisites.
  checkReviewClosure =
    pkgs.runCommand "opencode-review-closure"
      {
        disallowedRequisites = agents.profiles.qa.runtime ++ [
          pkgs.playwright-test
          pkgs.ffmpeg-headless
        ];
      }
      ''
        for skill in ${lib.escapeShellArgs agents.profiles.local.skills}; do
          if test -e ${review.kategory.configDir}/skills/"$skill"; then
            echo "review flavor ships local skill $skill"
            exit 1
          fi
        done
        ln -s ${review.kategory} "$out"
      '';
}
