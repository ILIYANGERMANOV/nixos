# claude-kategory builds, so its relocated files name no ~/.claude path
# (relocate.sh) and its wrapper passes shellcheck, and its `--settings` denies
# reading the login in both ~/.claude and ~/.claude-kategory, and the picker
# every flavor denies. claude-kategory-drive builds and hosts claude-kategory;
# test_drive.py tests the driver itself.
{
  pkgs,
  claude-kategory,
  claude-kategory-drive,
}:

pkgs.runCommand "kategory-check" { nativeBuildInputs = [ pkgs.jq ]; } ''
  : ${claude-kategory}
  jq -e '.permissions.deny
    | index("Read(~/.claude/.credentials.json)")
      and index("Read(~/.claude-kategory/.credentials.json)")
      and index("AskUserQuestion")' \
    ${claude-kategory.settingsFile}
  grep -qF ${pkgs.lib.getExe claude-kategory} ${pkgs.lib.getExe claude-kategory-drive}
  touch "$out"
''
