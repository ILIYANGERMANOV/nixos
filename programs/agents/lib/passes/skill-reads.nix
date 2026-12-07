# A guard over by-path skill reads, not a transformer: it returns its input
# unchanged, or throws if prose reads `~/.claude/skills/<name>/` for a skill
# not installed wherever that prose runs. Only that canonical form is parsed: a
# read in prose form ("the grilling skill's SKILL.md") stays a manual duty
# (.claude/rules/agents-profiles.md).
{
  pkgs,
  lib,
  # One entry per profile: `{ profile; readers; installed; }`. `readers` are
  # the roots (directories or files) whose prose runs in that profile,
  # `installed` the skill names every flavor holding it installs. Sound
  # because every flavor folds base with each of its profiles, so a reader in
  # a profile always runs with base and that profile installed.
  profiles,
}:

let
  skillReads =
    profiles:
    let
      errors = lib.concatMap (
        {
          profile,
          readers,
          installed,
        }:
        lib.concatMap (
          file:
          map (skill: "${toString file} reads skill ${skill} by path, not installed in profile ${profile}") (
            lib.unique (lib.subtractLists installed (reads file))
          )
        ) (import ./walk.nix { inherit lib; } { roots = readers; })
      ) profiles;
    in
    if errors == [ ] then profiles else throw "skill-reads: ${lib.concatStringsSep ", " errors}";

  # The skill name each by-path read names. `<name>` placeholders do not match.
  reads =
    file:
    map builtins.head (
      lib.filter lib.isList (builtins.split "~/\\.claude/skills/([a-z0-9-]+)/" (lib.fileContents file))
    );

  check =
    let
      readsQa = builtins.toFile "reads-qa.md" "Read ~/.claude/skills/qa/SKILL.md first.\n";
      readsAndroid = builtins.toFile "reads-android.md" "Read\n~/.claude/skills/android/SKILL.md.\n";
      placeholder = builtins.toFile "placeholder.md" "Read ~/.claude/skills/<name>/SKILL.md.\n";
      base = {
        profile = "base";
        readers = [ readsQa ];
        installed = [ "qa" ];
      };
      factory = {
        profile = "factory";
        readers = [ readsAndroid ];
        installed = [
          "qa"
          "android"
        ];
      };
      throws = import ../throws.nix;
    in
    assert lib.assertMsg (throws (skillReads [
      (base // { installed = [ ]; })
    ])) "skill-reads: let a read of an uninstalled skill through";
    assert lib.assertMsg (
      skillReads [ base ] == [ base ]
    ) "skill-reads: refused a read of an installed skill";
    assert lib.assertMsg (
      let
        readsPlaceholder = base // {
          readers = [ placeholder ];
        };
      in
      skillReads [ readsPlaceholder ] == [ readsPlaceholder ]
    ) "skill-reads: took a <name> placeholder for a read";
    assert lib.assertMsg (throws (skillReads [
      (base // { readers = [ readsAndroid ]; })
      factory
    ])) "skill-reads: let a base reader read a skill only one profile installs";
    # A skill factory and local both install reads one only factory has.
    assert lib.assertMsg (throws (skillReads [
      factory
      {
        profile = "local";
        readers = [ readsAndroid ];
        installed = [ "qa" ];
      }
    ])) "skill-reads: let a skill two profiles install read one only one of them has";
    builtins.seq (skillReads profiles) (pkgs.writeText "skill-reads-check" "");
in
{
  inherit check;
}
