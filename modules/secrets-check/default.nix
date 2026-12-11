# That a declared secret whose key its sops file lacks fails evaluation with a
# message naming the key, and a present key passes. Not a module: a check that
# runs modules/secrets.nix against the fixture under ./root, with stub options
# for what it reads and sets. Without it, a revert to "the file exists" stays
# green once every real host has its keys.
{ pkgs }:
let
  inherit (pkgs) lib;

  # The messages of the assertions that fail when the fixture host declares
  # `secrets`.
  failures =
    secrets:
    let
      inherit
        (lib.evalModules {
          specialArgs = {
            inherit pkgs;
            root = ./root;
          };
          modules = [
            ../secrets.nix
            {
              options = {
                assertions = lib.mkOption { type = lib.types.listOf lib.types.unspecified; };
                sops = lib.mkOption { type = lib.types.attrsOf lib.types.anything; };
                networking.hostName = lib.mkOption { type = lib.types.str; };
                myConfig.user.name = lib.mkOption { type = lib.types.str; };
              };
              config = {
                networking.hostName = "fixture";
                myConfig = {
                  user.name = "fixture";
                  inherit secrets;
                };
              };
            }
          ];
        })
        config
        ;
    in
    map (a: a.message) (lib.filter (a: !a.assertion) config.assertions);
in
assert lib.assertMsg (failures { present-key = { }; } == [ ]) "secrets-check: a present key fails";
assert lib.assertMsg (lib.hasInfix "`missing-key`" (
  toString (failures {
    missing-key = { };
  })
)) "secrets-check: a missing key passes, or its message does not name it";
# `key` is only a suffix of `present-key`: the match is on whole key names.
assert lib.assertMsg (
  failures { key = { }; } != [ ]
) "secrets-check: a key matches inside another key's name";
pkgs.emptyFile
