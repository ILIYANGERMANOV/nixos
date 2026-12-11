# claude-kategory builds, so its relocated files name no ~/.claude path
# (relocate.sh) and its wrapper passes shellcheck, and its `--settings` denies
# reading the login in both ~/.claude and ~/.claude-kategory, the picker
# every flavor denies, force pushes and pushes to main, and allows reading the
# harness files Nix writes in ~/.claude-kategory and the store without a
# prompt, in exactly the rendered form Claude Code matches: a malformed pattern
# silently approves nothing. The rest of ~/.claude-kategory holds secrets and
# transcripts, so no rule opens the whole dir. The wrapper sets no
# AGENT_RELAY, so a handover prints the resume line, yet claude-relay stays on
# its PATH for the opt-in `AGENT_RELAY=claude-relay claude-kategory`.
{ pkgs, claude-kategory }:

pkgs.runCommand "kategory-check" { nativeBuildInputs = [ pkgs.jq ]; } ''
  if grep -q 'AGENT_RELAY=' ${claude-kategory}/bin/claude-kategory; then
    echo "claude-kategory sets AGENT_RELAY" >&2
    exit 1
  fi
  PATH=${claude-kategory.runtimePath} command -v claude-relay
  jq -e '.permissions.deny
    | index("Read(~/.claude/.credentials.json)")
      and index("Read(~/.claude-kategory/.credentials.json)")
      and index("AskUserQuestion")' \
    ${claude-kategory.settingsFile}
  jq -e '.permissions.deny
    | index("Bash(git push --force *)")
      and index("Bash(git push -f *)")
      and index("Bash(git push * main)")
      and index("Bash(git push * main:**)")
      and index("Bash(git push * *:main)")' \
    ${claude-kategory.settingsFile}
  jq -e '.permissions.allow
    | index("Read(~/.claude-kategory/skills/**)")
      and index("Read(~/.claude-kategory/agents/**)")
      and index("Read(~/.claude-kategory/CLAUDE.md)")
      and index("Read(//nix/store/**)")
      and index("Read(~/.claude-kategory/**)") == null' \
    ${claude-kategory.settingsFile}
  touch "$out"
''
