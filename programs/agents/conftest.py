"""Points `bash_commands` at the shfmt from SHFMT, for every test that imports it.

A guard's build substitutes its shfmt path (guards/default.nix); a test reads
the source, so it takes the one python-tests and the dev shell export.
"""

import os

import bash_commands

match os.environ.get("SHFMT"):
    case None:
        raise RuntimeError(
            "SHFMT is unset: run pytest in `nix develop .#dev`, or set SHFMT to a shfmt binary"
        )
    case shfmt:
        bash_commands.SHFMT = shfmt
