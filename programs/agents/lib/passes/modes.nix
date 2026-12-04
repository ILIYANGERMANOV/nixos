# A guard over the prompt sources, not a transformer: it returns the files
# unchanged, or throws if one still holds a Fuel rule of its own. Each role's
# Fuel rows, rendered from the kernel into its skill, are the one place a Fuel
# changes a step, so a skill, role or instruction that repeats a Fuel row or a
# self-activation phrase has drifted from them. Prose branches count too: a
# line opening `Low:`, `Balanced:` or `Max:`, or a `**<level> row.**`
# paragraph.
{
  pkgs,
  lib,
  # The directories whose files may only read the rows: skills, roles and
  # instructions.
  roots,
  # Files under `roots` that may hold a Fuel rule: self-improve, whose analyzer
  # and metrics explain transcripts written before the rows.
  exempt,
  # The skills that paste a role's rows from `state render fuel --role`.
  # kernel/rendered.nix holds each block equal to the kernel, so only its
  # header line is let through: the rest of the file is still scanned.
  rendered,
}:

let
  phrases = [
    "| Low |"
    "| Balanced |"
    "| Max |"
    "unless your input says"
  ];

  # The header line `state render fuel` prints.
  header = "| Step | Low | Balanced | Max |";

  # The label a prose branch opens with, or null.
  branch =
    line:
    let
      m = builtins.match "[[:space:]]*((Low|Balanced|Max):|\\*\\*(Low|Balanced|Max) row\\.\\*\\*).*" line;
    in
    if m == null then null else builtins.head m;

  scanned =
    file:
    let
      text = lib.fileContents file;
    in
    if lib.elem (toString file) (map toString rendered) then
      lib.replaceStrings [ header ] [ "" ] text
    else
      text;

  findings =
    file:
    let
      text = scanned file;
      labels = lib.filter (label: label != null) (map branch (lib.splitString "\n" text));
    in
    map (phrase: "${toString file} holds `${phrase}`") (
      lib.filter (phrase: lib.hasInfix phrase text) phrases
    )
    ++ map (label: "${toString file} opens a line with `${label}`") labels;

  modes =
    files:
    let
      found = lib.concatMap findings files;
    in
    if found == [ ] then
      files
    else
      throw "modes: a Fuel rule outside the rendered Fuel rows: ${lib.concatStringsSep ", " found}";

  sources = lib.filter (file: !lib.any (dir: lib.hasPrefix (toString dir) (toString file)) exempt) (
    lib.concatMap lib.filesystem.listFilesRecursive roots
  );

  check =
    let
      clean = [ (builtins.toFile "clean.md" "Your Fuel rows say how deep.\n") ];
      dirty = [
        (builtins.toFile "dirty.md" "| Fuel | Refactor |\n|---|---|\n| Low | one quick pass |\n")
      ];
      pasted = [ (builtins.toFile "pasted.md" "${header}\n|---|---|---|---|\n") ];
      prose = [ (builtins.toFile "prose.md" "Refactor the diff.\nLow: skip it.\n") ];
      row = [ (builtins.toFile "row.md" "**Max row.** Run every agent.\n") ];
      throws = import ../throws.nix;
    in
    assert lib.assertMsg (modes clean == clean) "modes: refused a file that only reads the rows";
    assert lib.assertMsg (throws (modes dirty)) "modes: let a Fuel table row through";
    assert lib.assertMsg (throws (modes pasted)) "modes: let a Fuel header through outside a skill";
    assert lib.assertMsg (throws (modes prose)) "modes: let a `Low:` prose branch through";
    assert lib.assertMsg (throws (modes row)) "modes: let a `**Max row.**` prose branch through";
    builtins.seq (modes sources) (pkgs.writeText "modes-check" "");
in
{
  inherit modes check;
}
