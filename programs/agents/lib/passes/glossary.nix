# A guard over the glossary topic: it returns the file, or throws naming each
# seed term with no entry. An entry opens a line `**Term**:`; one entry may
# define several terms, `**R0, V0, S0**:`. Terms match case-insensitively.
{
  pkgs,
  lib,
  # instructions/topics/glossary.md.
  file,
  # The terms the prose uses that must have an entry.
  seeds,
}:

let
  glossary =
    seeds: file:
    let
      defined = entries (builtins.readFile file);
      missing = lib.filter (term: !lib.elem (lib.toLower term) defined) seeds;
    in
    if missing == [ ] then
      file
    else
      throw "glossary: ${toString file} has no entry for ${lib.concatStringsSep ", " missing}";

  # The terms a glossary defines, lowercased.
  entries =
    text:
    lib.concatMap (
      line:
      let
        m = builtins.match "\\*\\*([^*]+)\\*\\*:.*" line;
      in
      if m == null then [ ] else map lib.toLower (lib.splitString ", " (builtins.head m))
    ) (lib.splitString "\n" text);

  check =
    let
      full = builtins.toFile "full.md" "**Brief**:\nA prompt.\n\n**R0, V0, S0**:\nFixed work.\n";
      short = builtins.toFile "short.md" "**Brief**:\nA prompt, not a **slice**: one.\n";
      throws = import ../throws.nix;
    in
    assert lib.assertMsg (
      glossary [ "brief" "V0" ] full == full
    ) "glossary: refused a glossary with every seed term";
    assert lib.assertMsg (throws (
      glossary [ "brief" "slice" ] short
    )) "glossary: let a seed term with no entry through";
    builtins.seq (glossary seeds file) (pkgs.writeText "glossary-check" "");
in
{
  inherit glossary check;
}
