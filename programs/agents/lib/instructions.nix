# Instructions as a monoid. A fragment is one prose file at one layer; an
# instructions value is three ordered sets of fragments: `forAll` reaches every
# agent, subagent roles included, `forLead` only the agent leading a session,
# and `forRole` only the subagent roles.
#
# `append` concatenates each set and keeps the first occurrence, so `empty` is
# its identity and appending a value to itself changes nothing. The render sorts
# stably by layer, so the order values were appended in only matters within a
# layer.
{ pkgs, lib }:

let
  # Broadest first. Agent: what every agent gets. Context: where it runs (a
  # profile's prose). Role: what this agent is. Topic: one subject it needs.
  layers = [
    "agent"
    "context"
    "role"
    "topic"
  ];

  mkFragment =
    { layer, file }:
    if lib.elem layer layers then
      { inherit layer file; }
    else
      throw "instructions: unknown layer ${layer} for ${toString file}, expected one of ${toString layers}";

  mkInstructions =
    {
      forAll ? [ ],
      forLead ? [ ],
      forRole ? [ ],
    }:
    {
      forAll = lib.unique forAll;
      forLead = lib.unique forLead;
      forRole = lib.unique forRole;
    };

  empty = mkInstructions { };

  append =
    a: b:
    mkInstructions {
      forAll = a.forAll ++ b.forAll;
      forLead = a.forLead ++ b.forLead;
      forRole = a.forRole ++ b.forRole;
    };

  # The agent leading a session.
  renderLead = instructions: render (instructions.forAll ++ instructions.forLead);

  # A subagent role: `forAll`, `forRole`, then its own fragments (its prose and
  # topics).
  renderRole =
    instructions: fragments: render (instructions.forAll ++ instructions.forRole ++ fragments);

  # The files of these fragments, in layer order, with a blank line between
  # each two: every fragment ends in one newline, so `partBreak` adds the blank
  # line. builtins.sort is stable.
  render =
    fragments:
    lib.intersperse partBreak (
      map (fragment: fragment.file) (
        builtins.sort (a: b: rank a.layer < rank b.layer) (lib.unique fragments)
      )
    );

  partBreak = builtins.toFile "part-break" "\n";

  rank = layer: lib.lists.findFirstIndex (l: l == layer) null layers;

  # Laws, over fragments at every layer with one duplicate across values.
  check =
    let
      at =
        layer: name:
        mkFragment {
          inherit layer;
          file = "/${name}.md";
        };
      a = mkInstructions {
        forAll = [ (at "topic" "t") ];
        forLead = [ (at "role" "r") ];
      };
      b = mkInstructions {
        forAll = [
          (at "agent" "a")
          (at "topic" "t")
        ];
      };
      c = mkInstructions {
        forLead = [ (at "context" "c") ];
        forRole = [ (at "agent" "w") ];
      };
      throws = import ./throws.nix;
    in
    assert lib.assertMsg (append empty a == a) "instructions: empty is not a left identity";
    assert lib.assertMsg (append a empty == a) "instructions: empty is not a right identity";
    assert lib.assertMsg (
      append (append a b) c == append a (append b c)
    ) "instructions: append is not associative";
    assert lib.assertMsg (append a a == a) "instructions: appending a value to itself changed it";
    assert lib.assertMsg (
      (append a b).forAll == [
        (at "topic" "t")
        (at "agent" "a")
      ]
    ) "instructions: append did not keep the first occurrence";
    assert lib.assertMsg (
      renderLead (append (append a b) c) == [
        "/a.md"
        partBreak
        "/c.md"
        partBreak
        "/r.md"
        partBreak
        "/t.md"
      ]
    ) "instructions: the lead render is not sorted by layer, or holds forRole";
    assert lib.assertMsg (
      renderRole (append b c) [ (at "role" "r1") ] == [
        "/a.md"
        partBreak
        "/w.md"
        partBreak
        "/r1.md"
        partBreak
        "/t.md"
      ]
    ) "instructions: the role render does not hold forAll then forRole, or holds forLead";
    assert lib.assertMsg (
      renderRole b [
        (at "role" "r2")
        (at "role" "r1")
      ] == [
        "/a.md"
        partBreak
        "/r2.md"
        partBreak
        "/r1.md"
        partBreak
        "/t.md"
      ]
    ) "instructions: the role render is not a stable sort by layer";
    assert lib.assertMsg (throws (
      at "chapter" "x"
    )) "instructions: mkFragment accepted an unknown layer";
    pkgs.writeText "instructions-check" "";
in
{
  inherit
    mkFragment
    mkInstructions
    empty
    append
    renderLead
    renderRole
    check
    ;
}
