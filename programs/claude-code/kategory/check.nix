# claude-kategory builds, so its relocated files name no ~/.claude path
# (relocate.sh) and its wrapper passes shellcheck, and its `--settings` denies
# reading the login in both ~/.claude and ~/.claude-kategory, and the picker
# every flavor denies, and allows reading ~/.claude-kategory and the store
# without a prompt, in exactly the rendered form Claude Code matches: a
# malformed pattern silently approves nothing.
{ pkgs, claude-kategory }:

pkgs.runCommand "kategory-check" { nativeBuildInputs = [ pkgs.jq ]; } ''
  : ${claude-kategory}
  jq -e '.permissions.deny
    | index("Read(~/.claude/.credentials.json)")
      and index("Read(~/.claude-kategory/.credentials.json)")
      and index("AskUserQuestion")' \
    ${claude-kategory.settingsFile}
  jq -e '.permissions.allow
    | index("Read(~/.claude-kategory/**)")
      and index("Read(//nix/store/**)")' \
    ${claude-kategory.settingsFile}
  touch "$out"
''
