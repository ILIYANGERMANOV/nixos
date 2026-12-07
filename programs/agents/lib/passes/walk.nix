# The prompt sources a guard reads: every file under `roots`, a root that is a
# file taken as is.
{ lib }:
{ roots }:
lib.concatMap (
  root: if lib.pathIsDirectory root then lib.filesystem.listFilesRecursive root else [ root ]
) roots
