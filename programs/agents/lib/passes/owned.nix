# A guard over the prompt sources, not a transformer: it returns the files
# unchanged, or throws where a rule is said twice. Each rule lives in one owner
# file, found by its fingerprint phrases; a phrase in any other file is a
# restatement that drifts from the owner. A rule with no owner bans its phrases
# everywhere, kernel code included.
#
# Phrases match case-insensitively with each whitespace run read as one space,
# so a rewrapped line still matches. A reworded restatement slips past: review
# catches those.
{
  pkgs,
  lib,
  # The prose directories every rule covers: skills, roles, instructions and
  # profiles.
  roots,
  # Code directories only the banned phrases cover: the kernel's own words are
  # its CLI, not a restated rule.
  code,
  # `{ owner; phrases; }`: owner the file that states the rule, or null for a
  # phrase banned everywhere.
  rules,
  # `{ file; phrases; task; }`: restatements a later task removes. An entry
  # whose phrase left its file throws, so that task drops it.
  allowed,
}:

let
  owned =
    {
      prose,
      sources,
      rules,
      allowed,
    }:
    let
      lists = { inherit rules allowed; };
      found =
        lib.concatMap (findings lists false) prose
        ++ lib.concatMap (findings lists true) sources
        ++ stale lists
        ++ untasked allowed;
    in
    if found == [ ] then
      prose ++ sources
    else
      throw "owned: a rule said outside its owner: ${lib.concatStringsSep "; " found}";

  # What one file says that it must not: a restated or a banned phrase.
  findings =
    { rules, allowed }:
    isCode: file:
    let
      text = contents file;
      exempt = allowedIn allowed file;
      covers = rule: rule.owner == null || (!isCode && !sameFile rule.owner file);
      broken =
        rule: lib.filter (phrase: holds text phrase && !lib.elem (normal phrase) exempt) rule.phrases;
      say =
        rule: phrase:
        if rule.owner == null then
          "${name file} holds the banned `${phrase}`"
        else
          "${name file} restates `${phrase}`, whose rule ${name rule.owner} owns";
    in
    lib.concatMap (rule: map (say rule) (broken rule)) (lib.filter covers rules);

  # An allowed entry lives only until its task drops it, so it must name one.
  untasked =
    allowed:
    map (entry: "${name entry.file} has an allowed entry with no task") (
      lib.filter (entry: (entry.task or "") == "") allowed
    );

  # Allowlist entries whose phrase left the file, and rule phrases that left
  # their owner: both mean the lists no longer match the prose.
  stale =
    { rules, allowed }:
    let
      gone = file: phrase: !holds (contents file) phrase;
    in
    lib.concatMap (
      entry:
      map (
        phrase: "${name entry.file} no longer holds `${phrase}`: drop its allowed entry (${entry.task})"
      ) (lib.filter (gone entry.file) entry.phrases)
    ) allowed
    ++ lib.concatMap (
      rule:
      map (phrase: "${name rule.owner} no longer states `${phrase}`, its rule's phrase") (
        lib.filter (gone rule.owner) rule.phrases
      )
    ) (lib.filter (rule: rule.owner != null) rules);

  contents = file: normal (lib.fileContents file);

  holds =
    text: phrase:
    let
      key = normal phrase;
    in
    builtins.replaceStrings [ key ] [ "" ] text != text;

  # No regex, so neither builtins.split nor lib.hasInfix: either overflows the
  # stack on a large file.
  normal =
    text:
    let
      collapse =
        s:
        let
          once = builtins.replaceStrings [ "  " ] [ " " ] s;
        in
        if once == s then s else collapse once;
    in
    lib.toLower (collapse (builtins.replaceStrings [ "\n" "\t" "\r" ] [ " " " " " " ] text));

  allowedIn =
    allowed: file:
    lib.concatMap (entry: map normal entry.phrases) (
      lib.filter (entry: sameFile entry.file file) allowed
    );

  sameFile = a: b: toString a == toString b;

  # A path as a reader finds it, below programs/agents. A path literal to that
  # folder would read to Deslop as an import cycle through its default.nix.
  name = file: lib.last (lib.splitString "/programs/agents/" (toString file));

  filesIn = lib.concatMap lib.filesystem.listFilesRecursive;

  check =
    let
      owner = builtins.toFile "owner.md" "Hand back in about 250 words.\n";
      copy = builtins.toFile "copy.md" "Hand back in about\n  250 Words, or fewer.\n";
      clean = builtins.toFile "clean.md" "Hand back as the instructions say.\n";
      banned = builtins.toFile "banned.hs" "-- run Delegated\n";
      rule = {
        inherit owner;
        phrases = [ "about 250 words" ];
      };
      ban = {
        owner = null;
        phrases = [ "delegated" ];
      };
      run =
        args:
        owned (
          {
            prose = [ ];
            sources = [ ];
            rules = [
              rule
              ban
            ];
            allowed = [ ];
          }
          // args
        );
      throws = import ../throws.nix;
      fixed = [
        owner
        clean
      ];
    in
    assert lib.assertMsg (run { prose = fixed; } == fixed) "owned: refused a rule said once";
    assert lib.assertMsg (throws (run {
      prose = [ copy ];
    })) "owned: let a rewrapped restatement through";
    assert lib.assertMsg (
      run {
        prose = [ copy ];
        allowed = [
          {
            file = copy;
            phrases = [ "about 250 words" ];
            task = "p0";
          }
        ];
      } == [ copy ]
    ) "owned: refused an allowed restatement";
    assert lib.assertMsg (throws (run {
      prose = [ clean ];
      allowed = [
        {
          file = clean;
          phrases = [ "about 250 words" ];
          task = "p0";
        }
      ];
    })) "owned: let a stale allowed entry through";
    assert lib.assertMsg (throws (run {
      prose = [ copy ];
      allowed = [
        {
          file = copy;
          phrases = [ "about 250 words" ];
          task = "";
        }
      ];
    })) "owned: let an allowed entry with no task through";
    assert lib.assertMsg (throws (run {
      rules = [
        (rule // { owner = clean; })
      ];
    })) "owned: let a rule phrase its owner lost through";
    assert lib.assertMsg (throws (run {
      sources = [ banned ];
    })) "owned: let a banned word in code through";
    assert lib.assertMsg (
      run {
        sources = [ copy ];
      } == [ copy ]
    ) "owned: held code to a prose rule";
    builtins.seq (owned {
      prose = filesIn roots;
      sources = filesIn code;
      inherit rules allowed;
    }) (pkgs.writeText "owned-check" "");
in
{
  inherit owned check;
}
