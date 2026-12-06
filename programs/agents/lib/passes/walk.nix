# The prompt sources a guard reads: every file under `roots`, a root that is a
# file taken as is, minus those under an `exempt` path.
{ lib }:
{ roots, exempt }:
let
  files = root: if lib.pathIsDirectory root then lib.filesystem.listFilesRecursive root else [ root ];
in
lib.filter (file: !lib.any (dir: lib.hasPrefix (toString dir) (toString file)) exempt) (
  lib.concatMap files roots
)
