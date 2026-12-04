# A guard over the prompt sources, not a transformer: it returns the files
# unchanged, or throws if one tells its reader to read only a section of a
# prompt file. A reader handed part of a file misses the rule it holds in
# another part, so a prompt file is read whole. Citing a section of a file the
# reader already holds whole ("the 10x skill's Merge says") stays allowed: it
# is not this law's target, and a pattern for it flags too much.
{
  pkgs,
  lib,
  # The directories and files whose text is a prompt.
  roots,
  # The sites that still break the law: `{ file; phrase; task; }`, `phrase` a
  # quote of the site holding every hit there, `task` the one that clears it.
  # An entry that covers no hit fails, so a task drops its rows as it clears
  # them.
  allowed,
}:

let
  # Matched on text with each whitespace run made one space, so a phrase
  # wrapped across lines still matches.
  pattern = lib.concatStringsSep "|" [
    "([Tt]his|[Tt]hat|[Oo]ne) section only"
    "section of it"
    # A heading of a skill or reference file named as what to read.
    "(skill('s)?|SKILL\\.md`?|references/[a-z0-9-]+\\.md`?|skills/[a-z0-9/-]+\\.md`?)('s)? `##[^`]*`"
    "`##[^`]*` (in|of|from) (the [a-z0-9-]+ skill|`?~?/?[a-z0-9./_-]*(SKILL|references/[a-z0-9-]+)\\.md)"
    # An anchor into a skill or reference file; a link into docs/ is not a prompt.
    "(SKILL|references/[a-z0-9-]+)\\.md#[a-z0-9-]+"
  ];

  normalize =
    text: lib.concatStringsSep " " (lib.filter lib.isString (builtins.split "[[:space:]]+" text));

  # Each hit as the text it matched.
  hits =
    file:
    map builtins.head (
      lib.filter lib.isList (builtins.split "(${pattern})" (normalize (lib.fileContents file)))
    );

  covers = entry: hit: lib.hasInfix hit (normalize entry.phrase);

  sections =
    allowed: files:
    let
      found = lib.concatMap (file: map (hit: { inherit file hit; }) (hits file)) files;
      entriesOf = file: lib.filter (entry: toString entry.file == toString file) allowed;
      new = lib.filter (h: !lib.any (entry: covers entry h.hit) (entriesOf h.file)) found;
      stale = lib.filter (
        entry: !lib.any (h: toString h.file == toString entry.file && covers entry h.hit) found
      ) allowed;
      errors =
        map (h: "${toString h.file} points at a section: `${h.hit}`") new
        ++ map (
          entry: "${toString entry.file} no longer holds `${entry.phrase}` (${entry.task}): drop its entry"
        ) stale;
    in
    if errors == [ ] then
      files
    else
      throw "sections: a prompt file is read whole: ${lib.concatStringsSep ", " errors}";

  sources = import ./walk.nix { inherit lib; } {
    inherit roots;
    exempt = [ ];
  };

  check =
    let
      hit = builtins.toFile "hit.md" "Read `## Callers` in\nthe researcher skill, this section\nonly.\n";
      whole = builtins.toFile "whole.md" "Merge as the 10x skill's Merge says.\n";
      entry = {
        file = hit;
        phrase = "`## Callers` in the researcher skill, this section only";
        task = "p0";
      };
      throws = import ../throws.nix;
    in
    assert lib.assertMsg (throws (sections [ ] [ hit ])) "sections: let a section pointer through";
    assert lib.assertMsg (
      sections [ entry ] [ hit ] == [ hit ]
    ) "sections: refused an allowlisted section pointer";
    assert lib.assertMsg (throws (
      sections [ (entry // { file = whole; }) ] [ whole ]
    )) "sections: kept a stale entry";
    assert lib.assertMsg (
      sections [ ] [ whole ] == [ whole ]
    ) "sections: flagged a citation of a file held whole";
    builtins.seq (sections allowed sources) (pkgs.writeText "sections-check" "");
in
{
  inherit check;
}
