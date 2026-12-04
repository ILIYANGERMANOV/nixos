#!/usr/bin/env bats
# permission-mode.sh: the mode a Kategory session starts in, exported for
# claude-relay. link.bats runs it inside the whole wrapper.

load ../../shell-check/test_helper

# The mode the fragment exports for these wrapper arguments, or "unset".
mode_for() {
  bash -euo pipefail -c "source '$BATS_TEST_DIRNAME/permission-mode.sh'; echo \"\${CLAUDE_RELAY_PERMISSION_MODE-unset}\"" wrapper "$@"
}

@test "exports the mode given as two arguments" {
  run mode_for --model opus --permission-mode plan --verbose

  [ "$output" = plan ]
}

@test "exports the mode given as one argument" {
  run mode_for --permission-mode=acceptEdits

  [ "$output" = acceptEdits ]
}

@test "without the flag no outer session's mode carries over" {
  CLAUDE_RELAY_PERMISSION_MODE=plan run mode_for --verbose

  [ "$output" = unset ]
}
