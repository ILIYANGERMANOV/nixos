set shell := ["bash", "-euo", "pipefail", "-c"]

import 'just/secrets.just'
import 'just/ssh.just'
import 'just/nixos/live-iso.just'
import 'just/nixos/post-boot.just'
import 'just/nix-darwin/install.just'
import 'just/nix-darwin/post-install.just'
import 'just/cache-check/cache-check.just'
import 'just/software-factory.just'

# Show available recipes
default:
    @just --list

# Lint all Nix files
lint:
    statix check .
    deadnix --fail .

# The rules live in deslop/rules/; `deslop explore .` draws the graph into
# deslop/diagram/index.html. See docs/adr/0008-deslop-enforces-the-architecture.md.
#
# Check the module graph against the architecture rules
architecture:
    deslop check .

# Format all files through treefmt; pass --ci to check without writing
format *ARGS:
    nix fmt -- {{ ARGS }}

# `--inputs-from .` resolves nixpkgs through flake.lock, so this is the same
# build the `typos` flake check runs in CI. Runs unwrapped, so it sees only the
# committed .typos.toml — never the private global allowlist, exactly like CI.
#
# Spell check all files (pinned to flake.lock; identical to CI)
typos *ARGS:
    nix run --inputs-from . nixpkgs#typos -- {{ ARGS }}

# Holds words that must not be disclosed, so it is committed nowhere — seeded
# once by home activation, then left unmanaged. Path mirrors programs/typos,
# which is the source of truth. Note that already-running Neovim instances keep
# the old list until their typos_lsp restarts: <leader>ad does that for you,
# editing by hand does not.
#
# Edit the private global typos allowlist in Neovim
typos-edit:
    #!/usr/bin/env bash
    set -euo pipefail
    allowlist="$HOME/.config/typos/typos.toml"
    if [ ! -e "$allowlist" ]; then
        echo "No global allowlist yet — run darwin-rebuild switch to seed it." >&2
        exit 1
    fi
    nvim "$allowlist"

# `nix flake check` spends most of its time evaluating every host; this builds
# only the `checks` derivations, `typos` among them, so it is the mid-work gate
# and `check` stays the final one.
#
# Run the fast checks (lint + format + every flake check, no host evaluation)
quick-check: lint architecture (format "--ci") (_build-checks ".*")

# Prints `All good (N)`, or every failure in full and exits nonzero, so never
# pipe it through grep. See docs/adr/0009-tech-checks.md.
#
# Run one technology's checks, every `<NAME>-*` flake check, with no host evaluation
tech NAME: (_build-checks (NAME + "-.*"))

# Check Markdown links and anchors offline, as CI does
links: (_build-checks "links")

# CMD is quick-typecheck, quick-test, build, test, lint or format; see
# .claude/rules/haskell.md.
#
# Run a Haskell kernel runner, such as `just kernel quick-test State.Table`
kernel CMD *ARGS:
    nix run .#kernel-{{ CMD }} -- {{ ARGS }}

# Builds this system's checks whose name matches `pattern`. Matching nothing
# fails: a typo in a group name must not pass with nothing built. A pass prints
# no build log. A failure prints nix's errors with each tail swapped for the
# whole `nix log`: `-L` would also print the passing logs, and `log-lines` is a
# setting only trusted users may change. If a `nix log` fails, nix's raw errors
# follow, tails included, so a failure never hides its error.
[private]
_build-checks pattern:
    #!/usr/bin/env bash
    set -euo pipefail
    system=$(nix eval --impure --raw --expr builtins.currentSystem)
    names=$(nix eval --raw ".#checks.$system" --apply \
      'cs: toString (builtins.filter (n: builtins.match "{{ pattern }}" n != null) (builtins.attrNames cs))')
    [ -n "$names" ] || { echo "no checks match {{ pattern }} on $system" >&2; exit 1; }
    read -ra checks <<<"$names"
    errors=$(mktemp)
    trap 'rm -f "$errors"' EXIT
    nix build --no-link --keep-going --quiet "${checks[@]/#/.#checks.$system.}" 2>"$errors" || {
      sed '/Last [0-9]* log lines:/,/^ *nix log \/nix\/store/d' "$errors" >&2
      log_lost=false
      # shellcheck disable=SC2013 # one store path a line, so a word is a line
      for drv in $(sed -n 's/^ *nix log //p' "$errors"); do nix log "$drv" >&2 || log_lost=true; done
      if "$log_lost"; then cat "$errors" >&2; fi
      exit 1
    }
    echo "All good (${#checks[@]})"

# The ceilings, in tokens (ceil(bytes / 4)), live in programs/agents/budget.json
# and programs/claude-code/budget/budget.json; checks.claude-config fails above
# them.
#
# Print instruction, skill listing and per-agent sizes against their ceilings
skill-budget:
    #!/usr/bin/env bash
    set -euo pipefail
    system=$(nix eval --impure --raw --expr builtins.currentSystem)
    report=$(nix build --no-link --print-out-paths ".#checks.$system.claude-config.report")
    cat "$report"

# Advisory, and never part of `check`: see docs/adr/0010-mutation-testing.md.
# Writes .mutation/mutation-diff.{json,md}; tool output goes to .mutation/mutation.log.
#
# List the mutants on the lines changed since the merge-base with `base`
mutation-diff $base="origin/main":
    nix run .#mutation -- diff "$base"

# List every mutant of the mutated Python and TypeScript logic
mutation:
    nix run .#mutation -- full

# Never part of `check`: it runs the real Claude Code, see its probe.py.
# Run it after a Claude Code or any agent update; `--update` rewrites the snapshot,
# `--live` runs the live probe on haiku with your login (live.py).
#
# Snapshot the hook contract of the pinned Claude Code and diff it
probe-agents-hooks *ARGS:
    nix run .#probe-agents-hooks -- programs/claude-code/hooks/contract/snapshot.json {{ ARGS }}

# Never part of `check`: it runs Haiku with your login and costs money, see
# programs/claude-code/dryrun/dryrun.py. `--update` rewrites the baseline,
# `--claude <path>` or $DRYRUN_CLAUDE runs another binary than claude-factory.
#
# Run Haiku on this branch's prose in a sandbox and list where it stalls
dry-run *ARGS:
    nix run .#dryrun -- programs/claude-code/dryrun/baseline.json {{ ARGS }}

# In the shell-tests check's environment. Runs one after another: its programs
# have the fixed work dir /tmp/factory-check baked in.
#
# Run one bats suite `n` times in a row, stopping at the first failure
bats-repeat file n="20":
    #!/usr/bin/env bash
    set -euo pipefail
    system=$(nix eval --impure --raw --expr builtins.currentSystem)
    # shellcheck disable=SC2016 # the inner bash expands them
    nix develop ".#checks.$system.shell-tests" -c bash -c \
      'for i in $(seq "$1"); do bats "$2" || { echo "failed on run $i of $1" >&2; exit 1; }; done' _ {{ n }} {{ file }}

# Run all checks (lint + architecture + format + spell + flake check)
check:
    just lint
    just architecture
    just format --ci
    just typos
    nix flake check
