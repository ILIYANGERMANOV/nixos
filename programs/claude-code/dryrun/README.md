# Dry run

`just dry-run` runs Haiku on this branch's prose in a sandbox. It prints
where Haiku stalls. It is a runner, never a flake check: it needs your Claude
login and costs money.

```
dryrun.py   the CLI: parse, run each mode, check the sandbox, write the baseline
first.py    mode `first`: Haiku names its first action per advice and brief
flow.py     mode `flow`: Haiku leads each flow; the simulated user; stall judging
shim.py     the sandbox's `spawn` and `state` shims; the flow's run index
advice.py   `state next` advice, the expected action and the stall classes
claude.py   one Claude run: its command and what its stream says
sandbox.py  the sandbox and the check of your real files
gh.sh       the fake GitHub on the sandbox's PATH
```

## Run it

From the repo root:

```sh
just dry-run --help          # offline, no login, no cost
just dry-run first           # one mode: first action per advice and brief
just dry-run flow            # one mode: each lead runs its flow
just dry-run                 # both modes
just dry-run --update        # both modes, then write baseline.json
```

| Flag | What it does |
|---|---|
| `first` or `flow` | run one mode; both by default |
| `--update` | rewrite `baseline.json`; only when the run exits 0 |
| `--fuel low` or `max` | the Fuel the flow leads run at; default `max` |
| `--claude <path>` | another Claude binary; else `$DRYRUN_CLAUDE`, else `claude-factory` |

Exit codes:

- `0`: the run finished. Stalls do not fail it.
- `1`: the sandbox check found a change in your real files. Nothing is written.
- `2`: usage error, such as no Claude binary on PATH.
- `3`: harness error. `--update` writes nothing.

The stall list and summary go to stdout. Progress goes to stderr.

## Record the baseline

`baseline.json` holds the stall list of a base branch, with the cost and
turns of each run. Record it with `just dry-run --update`, then commit it.

An agent in auto mode cannot run it. The permission classifier blocks two
things that one `just dry-run` call does:

- a `claude-factory` run with the real `CLAUDE_CONFIG_DIR` (your login)
- a read-only sqlite read of the real `state` store (the sandbox check)

So pick one:

- Run `just dry-run --update` in your own terminal. No classifier sees it.
- Or allow it for an agent. Add these entries to `permissions.allow` in
  `.claude/settings.local.json` of the agent's checkout. They match only
  `just dry-run` and its flags. Remove them after the run.

```json
{
  "permissions": {
    "allow": [
      "Bash(just dry-run)",
      "Bash(just dry-run *)"
    ]
  }
}
```

## Cost and time

Every run is Haiku at low effort, with caps on turns and dollars.

| Mode | Runs | Cap per run | Hard cap |
|---|---|---|---|
| `first` | each case x 3 trials | 3 turns, $0.05 | $0.15 per case |
| `flow`, Fuel Max | 3 leads: architect, engineer, 10x | lead 300 turns, $3; worker 200 turns, $2 | $10 per flow |
| `flow`, `--fuel low` | 3 leads | same | $3 per flow |

- `first` has up to 3 cases per lead and advice kind across the goldens.
  The flow goldens come first; `arms.txt` fills the kinds still under the
  cap. It adds one case per worker brief, up to 3 per role.
- It prints the count in its summary line. The goldens gave 68 lead cases
  when last counted: about $3-10 and 25-45 minutes in all.
- A flow may take a few hours.
- Each Claude call times out: 3 minutes in `first`, 1 hour in `flow`.

## What the sandbox check covers

The sandbox gets its own home, state store, temp dir and tools. Only your
login dir is real, since the login lives nowhere else.

The check compares, by content hash, `settings.json`, `CLAUDE.md`, `skills`,
`agents` and `hooks` in the config dir. It checks the top-level dirs of
`~/.10x`. It checks that the real store holds no run or session of the
sandbox.

Every Claude run writes these login files, so the check leaves them out:

- `~/.claude.json`
- `~/.claude/.claude.json`
- `~/.claude/backups`
- `~/.claude/projects` (transcripts)
- `~/.claude/session-env`
- `~/.claude/sessions`
- `~/.claude/shell-snapshots`
- `~/.claude/plugins/store`

## Known gaps

- The lead skills name their notes dirs under `/tmp` word for word, such as
  `/tmp/engineer-<owner>-<repo>-<slug>/`. `TMPDIR` cannot steer that. So the
  harness adds a line to every run's system prompt: use the sandbox's temp
  dir instead. A run that ignores the line writes to the real `/tmp`. The
  check does not look at `/tmp`.
