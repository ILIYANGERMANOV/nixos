# Probe surfaces: old vs new binary

Probe each change you mapped on both binaries and compare. A probe that
cannot tell the two apart proves nothing: aim it at the changed behavior.

## Setup

- Build both binaries into store paths: the old one from the locked
  `llm-agents` rev, the new one from the bumped rev
  (`nix build --no-link --print-out-paths github:numtide/llm-agents.nix/<rev>#claude-code`).
- Build the settings files our config generates (Claude Code settings, the
  factory and admin settings, the managed settings) into one store path, and
  pass them with `--settings <file>`.
- Run each probe in a throwaway `HOME` under `/tmp`, with a clean env:
  `env -i PATH="$PATH" HOME=<tmp> USER=probe TERM=dumb`. It then reads no
  real login and writes nothing outside `/tmp`.
- A live probe reuses your login (`HOME="$HOME"`) but sets
  `--setting-sources project` and points `XDG_STATE_HOME` at `/tmp`, so only
  the settings under test apply.

## Settings and doctor

- `claude doctor` in the `/tmp` HOME, with the settings under test as user
  settings (`<tmp>/.claude/settings.json`). It lists invalid keys and
  "Permission rules that may not work as written". Diff old vs new.
- `claude -p --debug-file <log> ... -- hi` with no login. It fails at the
  login, but the debug log shows how settings, MDM and managed settings
  loaded, and stderr prints rule warnings first.

## Hook payloads

- `just probe-agents-hooks` and `--live` cover the hook contract. The rule
  file says when each one runs.
- For a changed payload field the probes do not pin, run one live haiku
  session (`claude -p --model haiku --output-format json --permission-mode
  auto`) with a prompt that triggers the hook, on both binaries. Compare the
  debug logs.

## Permission rules

Two ways, from cheap to sure:

1. **The bundle's own matcher.** Copy the Bash rule parser and the wildcard
   matcher out of `bin/.claude-wrapped` into a `.js` file. Find the parser by
   its legacy-prefix regex (`/^(.+):\*$/`) and the matcher by its
   `(e,n,r=!1,o=!1){if(e.includes(` signature. Then match a table of
   commands against each candidate rule with `node`. Rule type matters: a
   trailing `:*` is the legacy prefix form, and any earlier `*` is then
   literal.
2. **A live run.** One haiku session in a scratch repo whose `origin` is a
   local bare repo, with the candidate deny rules in `--settings`. Ask it to
   run each command and report the result verbatim. Then check the bare repo:
   a denied push leaves no branch there.

Always test both sides: what must be denied, and what must still work
(`git push -u origin HEAD`, a feature branch, a name like `maintenance`).

## Managed settings

- On a software factory, `claude doctor` reads the real managed settings.
  Elsewhere, pass the generated managed settings file and read the doctor and
  `-p` warnings above.
- Check that the policy keys still exist in the docs: login method, allowed
  providers, `defaultMode`, the bypass switch, `autoMode` lists.

## Statusline

- Take the example statusline payload from the current docs. Pipe it into
  our statusline command and check the output renders. A new or renamed field
  shows up here first.

## Remote Control

- Diff `claude remote-control --help` old vs new. Map each changed flag to
  `programs/software-factory/` and `modules/home/factory/`.
- Exit codes: run `claude remote-control --name probe </dev/null` in a `/tmp`
  HOME for each case the launchers can meet, and record each exit code:
  - not logged in, and a bogus `CLAUDE_CODE_OAUTH_TOKEN`,
  - a made-up claude.ai login in `<tmp>/.claude/.credentials.json`, so
    registration fails at the server,
  - the first-run dialog, with and without `remoteDialogSeen` in
    `<tmp>/.claude.json`.
- Read the `process.exit(...)` calls near the Remote Control code in the
  bundle for cases you cannot trigger, such as a clean stop.
- Match each code to the systemd `Restart=` policy of the Remote Control
  units. A new nonzero code means a restart: say whether that is wanted.

## OpenCode

- Read the release notes and the upstream compare
  (`gh api repos/<owner>/opencode/compare/v<old>...v<new>`; `llm-agents`'
  `packages/opencode` names the repo) for config, plugin, permission, CLI or
  env changes.
- Run `nix build --no-link .#checks.x86_64-linux.opencode
  .#checks.x86_64-linux.opencode-headless`. They run offline against a
  scripted model.
