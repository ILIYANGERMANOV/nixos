# mkRole: one role as a harness-agnostic record. Each agent program renders it
# its own way; a field here that one harness cannot honour is that renderer's
# problem, and nothing here may name a harness.
#
# A renderer writes a record to a format that ignores what it does not know, so a
# typo here could quietly widen what the role may do. Anything unknown throws.
#
# discover: a roles directory holds one folder per role, `<name>/role.nix`, and
# `shared/` for prose more than one role reads. Every other folder is a role.
{
  pkgs,
  lib,
  skillNames,
}:

let
  # name, description: what the role is, for whoever spawns it.
  # instructions: fragments of its prose and topics (lib/instructions.nix). A
  # renderer puts the instructions every agent gets in front of them.
  # capabilities: what it may do, from `capabilities` below.
  # skills: catalog skills it starts with loaded.
  # operations: what it may call, `ask`, `await`, `notify` or `spawn:<role>`.
  # No harness enforces them yet; a check holds them equal to its steps'.
  # tier, effort: null inherits from whoever spawns it.
  # cache: how long its prompt cache lives between calls, `default` (the
  # harness's own) or `long`, for a role that waits long on its workers.
  # family: the role whose fan this role joins, itself by default. The kernel
  # matches a worker by its family, so a role joins the researcher or reviewer
  # fan as data, while its records keep its own name (`families`).
  fields = [
    "name"
    "family"
    "description"
    "instructions"
    "capabilities"
    "skills"
    "operations"
    "tier"
    "effort"
    "cache"
  ];
  capabilities = [
    "read"
    "edit"
    "shell"
    "web"
    "delegate"
    "skill"
  ];
  operations = [
    "ask"
    "await"
    "notify"
  ];
  tiers = [
    null
    "small"
    "medium"
    "large"
  ];
  efforts = [
    null
    "low"
    "medium"
    "high"
  ];
  caches = [
    "default"
    "long"
  ];

  problems =
    record:
    map (field: "unknown field ${field}") (lib.subtractLists fields (lib.attrNames record))
    ++ map (field: "missing field ${field}") (lib.subtractLists (lib.attrNames record) fields)
    ++ map (capability: "unknown capability ${capability}") (
      lib.subtractLists capabilities (record.capabilities or [ ])
    )
    ++ map (skill: "${skill} is not in the skill catalog") (lib.subtractLists skillNames record.skills)
    ++ map (operation: "unknown operation ${operation}") (
      lib.filter (
        operation: !(lib.elem operation operations || lib.hasPrefix "spawn:" operation)
      ) record.operations
    )
    # A harness reserves `:` in an agent's name for its own namespaces.
    ++ lib.optional (lib.hasInfix ":" (record.name or "")) "a role name holds no `:`"
    ++ lib.optional (!lib.elem record.tier tiers) "unknown tier"
    ++ lib.optional (!lib.elem record.effort efforts) "unknown effort"
    ++ lib.optional (!lib.elem record.cache caches) "unknown cache";

  mkRole =
    spec:
    let
      record = {
        family = spec.name or null;
        skills = [ ];
        operations = [ ];
        tier = null;
        effort = null;
        cache = "default";
      }
      // spec;
      found = problems record;
    in
    if found != [ ] then
      throw "role ${spec.name or "?"}: ${lib.concatStringsSep ", " found}"
    else
      record;

  # The parts every role.md holds after its `# <Title>` line and role sentence:
  # exactly these `##` headings, once each, in this order, as markdownlint
  # MD043 (required-headings). `## Read when needed` may follow them, last.
  # Fixed names and order are easy to check and easy for a small model to find.
  parts = [
    "Task"
    "Where to look"
    "Example"
    "Steps"
    "Output"
  ];
  lazy = "Read when needed";

  # The ways a role.md text breaks the shape, [] when it holds it. Lines in a
  # code fence or an <example> block are not the role's own headings, as
  # CommonMark 0.31.2 (4.5, 4.6) would not read them as this file's sections.
  partsOf =
    text:
    let
      lines = lib.splitString "\n" text;
      scan = lib.foldl' scanLine {
        fence = null;
        example = false;
        examples = false;
        headings = [ ];
        sentence = false;
        found = 0;
        all = 0;
        bare = 0;
      } (lib.tail lines);
      inherit (scan) headings;
      known = parts ++ [ lazy ];
      missing = lib.subtractLists headings parts;
      unknown = lib.filter (heading: !lib.elem heading known) headings;
      twice = lib.unique (lib.filter (heading: lib.count (h: h == heading) headings > 1) headings);
      exact = headings == parts || headings == known;
    in
    lib.optional (builtins.match "# .+" (lib.head lines) == null) "no `# <Title>` first line"
    ++ lib.optional (!scan.sentence) "no role sentence before `## Task`"
    ++ map (part: "missing `## ${part}`") missing
    ++ map (heading: "unknown heading `## ${heading}`") unknown
    ++ map (heading: "`## ${heading}` twice") twice
    ++ lib.optional (
      missing == [ ] && unknown == [ ] && twice == [ ] && !exact
    ) "parts out of order, `## ${lazy}` last"
    ++ lib.optional (
      lib.elem "Example" headings && scan.found == 0
    ) "`## Example` holds no <example> block"
    ++ lib.optional (
      scan.all > 1 && scan.bare > 0
    ) "two or more <example> blocks outside one <examples>"
    ++ lib.optional (scan.fence != null) "an unclosed code fence"
    ++ lib.optional scan.example "an unclosed <example>";

  # One line of partsOf's scan. A fence closes on a run of its own character at
  # least as long; an <example> on the line holding `</example>`. `found`
  # counts the <example> blocks in `## Example`, `all` and `bare` (outside
  # <examples>) those in every part.
  scanLine =
    s: line:
    let
      opens = builtins.match " {0,3}(`{3,}|~{3,}).*" line;
      closes = builtins.match " {0,3}(`+|~+)[[:space:]]*" line;
      heading = builtins.match "## (.+)" line;
      trimmed = lib.trim line;
      inExample = s.headings != [ ] && lib.last s.headings == "Example";
    in
    if s.fence != null then
      s
      // {
        fence = if closes != null && lib.hasPrefix s.fence (lib.head closes) then null else s.fence;
      }
    else if opens != null then
      s // { fence = lib.head opens; }
    else if s.example then
      s // { example = !lib.hasInfix "</example>" line; }
    else if lib.hasPrefix "<examples>" trimmed then
      s // { examples = true; }
    else if lib.hasPrefix "</examples>" trimmed then
      s // { examples = false; }
    else if lib.hasPrefix "<example>" trimmed then
      s
      // {
        example = !lib.hasInfix "</example>" line;
        found = s.found + (if inExample then 1 else 0);
        all = s.all + 1;
        bare = s.bare + (if s.examples then 0 else 1);
      }
    else if heading != null then
      s // { headings = s.headings ++ [ (lib.trim (lib.head heading)) ]; }
    else if s.headings == [ ] && trimmed != "" then
      s // { sentence = true; }
    else
      s;

  # Role name -> its family, for the kernel's roles.json. A family is one level
  # deep: it names a role that is its own family, else this throws.
  families =
    roles:
    let
      family = lib.mapAttrs (_: role: role.family) roles;
      wrong = lib.filterAttrs (_: head: (family.${head} or null) != head) family;
    in
    if wrong != { } then
      throw "roles: a family names no role that is its own family: ${
        lib.concatStringsSep ", " (lib.mapAttrsToList (name: head: "${name} -> ${head}") wrong)
      }"
    else
      family;

  # Role name -> its role.nix.
  discover =
    dir:
    lib.mapAttrs (name: _: dir + "/${name}/role.nix") (
      lib.filterAttrs (name: type: type == "directory" && name != "shared") (builtins.readDir dir)
    );

  # Each way to break a record or a role.md is refused, discovery finds the one
  # role in a fixture that also holds shared/ and a plain file, and every role in
  # `dir` holds the shape.
  check =
    dir:
    let
      offShape = lib.filterAttrs (_: found: found != [ ]) (
        lib.mapAttrs (_: file: partsOf (lib.fileContents (dirOf file + "/role.md"))) (discover dir)
      );
      shaped = body: "# Title\n\nYou do one thing.\n\n" + body;
      task = "## Task\n\nDo it.\n\n## Where to look\n\nThe brief.\n\n";
      tail = "## Steps\n\n1. Act.\n\n## Output\n\n`DONE`.\n";
      example = "<example>\nIn, out.\n</example>\n\n";
      validText = shaped (task + "## Example\n\n" + example + tail);
      problems = text: partsOf text != [ ];
      lists = problem: text: lib.elem problem (partsOf text);
      valid = {
        name = "valid";
        description = "A valid role.";
        instructions = [ ];
        capabilities = [ "read" ];
      };
      rejected = spec: !(builtins.tryEval (mkRole spec)).success;
      head = name: mkRole (valid // { inherit name; });
      member = name: family: mkRole (valid // { inherit name family; });
      refused = roles: !(builtins.tryEval (builtins.deepSeq (families roles) null)).success;
    in
    assert lib.assertMsg (!rejected valid) "mkRole refused a valid record";
    assert lib.assertMsg (rejected (valid // { tolls = [ ]; })) "mkRole accepted a misspelled field";
    assert lib.assertMsg (rejected (
      removeAttrs valid [ "description" ]
    )) "mkRole accepted a missing field";
    assert lib.assertMsg (rejected (
      valid // { capabilities = [ "reed" ]; }
    )) "mkRole accepted an unknown capability";
    assert lib.assertMsg (rejected (
      valid // { skills = [ "no-such-skill" ]; }
    )) "mkRole accepted an unknown skill";
    assert lib.assertMsg (
      !rejected (
        valid
        // {
          operations = [
            "ask"
            "spawn:reviewer"
          ];
        }
      )
    ) "mkRole refused known operations";
    assert lib.assertMsg (rejected (
      valid // { operations = [ "delegate" ]; }
    )) "mkRole accepted an unknown operation";
    assert lib.assertMsg (rejected (valid // { tier = "huge"; })) "mkRole accepted an unknown tier";
    assert lib.assertMsg (rejected (valid // { effort = "hgih"; })) "mkRole accepted an unknown effort";
    assert lib.assertMsg (rejected (valid // { cache = null; })) "mkRole accepted a null cache";
    assert lib.assertMsg (rejected (valid // { cache = "1h"; })) "mkRole accepted an unknown cache";
    assert lib.assertMsg (rejected (
      valid // { name = "team:valid"; }
    )) "mkRole accepted a `:` in a name";
    assert lib.assertMsg ((head "valid").family == "valid") "mkRole gave a role another family";
    assert lib.assertMsg (
      families {
        researcher = head "researcher";
        spike = member "spike" "researcher";
      } == {
        researcher = "researcher";
        spike = "researcher";
      }
    ) "families refused a member of a head's family";
    assert lib.assertMsg (refused {
      spike = member "spike" "researcher";
    }) "families accepted a family naming no role";
    assert lib.assertMsg (refused {
      researcher = head "researcher";
      spike = member "spike" "researcher";
      probe = member "probe" "spike";
    }) "families accepted a family two levels deep";
    assert lib.assertMsg (
      discover ./fixtures/roles == { alpha = ./fixtures/roles/alpha/role.nix; }
    ) "discover did not find exactly the role folders";
    assert lib.assertMsg (offShape == { })
      "role.md off the shape: ${
        lib.concatStringsSep "; " (
          lib.mapAttrsToList (name: found: "${name}: ${lib.concatStringsSep ", " found}") offShape
        )
      }";
    assert lib.assertMsg (
      partsOf validText == [ ]
    ) "partsOf refused a valid role: ${toString (partsOf validText)}";
    assert lib.assertMsg (lists "missing `## Example`" (
      shaped (task + tail)
    )) "partsOf did not list a missing `## Example`";
    assert lib.assertMsg (problems (
      lib.removePrefix "# Title\n" validText
    )) "partsOf accepted no title";
    assert lib.assertMsg (problems (
      "# Title\n\n" + task + "## Example\n\n" + example + tail
    )) "partsOf accepted no role sentence";
    assert lib.assertMsg (lists "unknown heading `## Notes`" (
      validText + "\n## Notes\n\nMore.\n"
    )) "partsOf accepted an unknown heading";
    assert lib.assertMsg (lists "`## Steps` twice" (
      validText + "\n## Steps\n\nAgain.\n"
    )) "partsOf accepted a part twice";
    assert lib.assertMsg (problems (
      shaped ("## Where to look\n\nThe brief.\n\n## Task\n\nDo it.\n\n## Example\n\n" + example + tail)
    )) "partsOf accepted parts out of order";
    assert lib.assertMsg (
      partsOf (validText + "\n## Read when needed\n\n- Read `x.md` when y.\n") == [ ]
    ) "partsOf refused `## Read when needed` last";
    assert lib.assertMsg (problems (
      shaped (
        task + "## Example\n\n" + example + "## Read when needed\n\n- Read `x.md` when y.\n\n" + tail
      )
    )) "partsOf accepted `## Read when needed` before the last part";
    assert lib.assertMsg (lists "`## Example` holds no <example> block" (
      shaped (task + "## Example\n\nNone here.\n\n" + tail)
    )) "partsOf accepted an `## Example` with no <example>";
    assert lib.assertMsg (lists "two or more <example> blocks outside one <examples>" (
      shaped (task + "## Example\n\n" + example + example + tail)
    )) "partsOf accepted two bare <example> blocks";
    assert lib.assertMsg (lists "two or more <example> blocks outside one <examples>" (
      shaped (task + "## Example\n\n" + example + "## Steps\n\n" + example + "## Output\n\n`DONE`.\n")
    )) "partsOf accepted a bare <example> outside `## Example`";
    assert lib.assertMsg (
      partsOf (
        shaped (task + "## Example\n\n<examples>\n" + example + example + "</examples>\n\n" + tail)
      ) == [ ]
    ) "partsOf refused two <example> blocks inside <examples>";
    assert lib.assertMsg (
      partsOf (validText + "\n```markdown\n## Notes\n```\n") == [ ]
    ) "partsOf read a heading inside a code fence";
    assert lib.assertMsg (
      partsOf (shaped (task + "## Example\n\n<example>\n## Notes\n</example>\n\n" + tail)) == [ ]
    ) "partsOf read a heading inside an <example>";
    assert lib.assertMsg (lists "missing `## Example`" (
      shaped (task + "~~~\n## Example\n<example>x</example>\n~~~\n\n" + tail)
    )) "partsOf took a fenced `## Example` as the part";
    pkgs.writeText "role-check" "";
in
{
  inherit
    mkRole
    partsOf
    families
    discover
    check
    capabilities
    ;
}
