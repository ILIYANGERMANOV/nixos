#!/usr/bin/env bats
# shellcheck disable=SC2154,SC2312 # test_helper and check.nix set the variables, and a masked failure fails the assertion around it
# trust.sh, the fragment factory-rc's serve and claude-relay share: Claude
# Code's trust and Remote Control answers in its .claude.json.

load test_helper

setup() {
  fresh_world
  unset CLAUDE_CONFIG_DIR
  # shellcheck source=programs/software-factory/trust.sh
  source "$BATS_TEST_DIRNAME/trust.sh"
  config="$HOME/.claude.json"
}

@test "trust records every answer and keeps the user's keys" {
  echo '{"oauthAccount":{"id":1},"projects":{"/elsewhere":{"hasTrustDialogAccepted":true}}}' >"$config"

  trust /work

  jq -e '.projects["/work"].hasTrustDialogAccepted and .remoteDialogSeen and .hasSeenAutoModeOutsideReadPrompt' "$config" >/dev/null ||
    fail_showing "$config" "the answers were not recorded"
  jq -e '.oauthAccount.id == 1 and .projects["/elsewhere"].hasTrustDialogAccepted' "$config" >/dev/null ||
    fail_showing "$config" "the user's keys were lost"
}

@test "trust twice leaves the file as trust once does" {
  echo '{"oauthAccount":{"id":1}}' >"$config"
  trust /work
  local once
  once=$(cat "$config")

  trust /work

  [ "$(cat "$config")" = "$once" ] || fail_showing "$config" "a second trust changed the file"
}

@test "trust writes the .claude.json of CLAUDE_CONFIG_DIR when it is set" {
  export CLAUDE_CONFIG_DIR="$work/config"
  mkdir -p "$CLAUDE_CONFIG_DIR"

  trust /work

  jq -e '.projects["/work"].hasTrustDialogAccepted' "$CLAUDE_CONFIG_DIR/.claude.json" >/dev/null ||
    fail "the answers went elsewhere"
  [ ! -e "$config" ] || fail "wrote \$HOME's .claude.json"
}

# A half-written file stands in for any jq failure. The caller runs it where
# errexit is off, as claude-relay does under `if !`.
@test "a write jq fails leaves .claude.json as it was, and fails" {
  printf '{"oauthAccount":' >"$config"

  if trust /work 2>/dev/null; then
    fail "trust succeeded on a file jq cannot read"
  fi

  [ "$(cat "$config")" = '{"oauthAccount":' ] || fail_showing "$config" ".claude.json was replaced"
  [ -z "$(find "$HOME" -name '.claude.json.*')" ] || fail "a temporary file was left behind"
}

# jq reads an empty file as no input: it succeeds and writes nothing. A
# `null` file is not this case: jq turns it into an object.
@test "an empty .claude.json is left as it was, and the write fails" {
  : >"$config"

  if trust /work 2>/dev/null; then
    fail "trust succeeded with no object to write"
  fi

  [ ! -s "$config" ] || fail_showing "$config" ".claude.json was replaced"
  [ -z "$(find "$HOME" -name '.claude.json.*')" ] || fail "a temporary file was left behind"
}

@test "a folder is trusted through its own record or a parent's, never a prefix sibling's" {
  echo '{"projects":{"/repos/repo":{"hasTrustDialogAccepted":true}}}' >"$config"

  trusted /repos/repo || fail "its own record"
  trusted /repos/repo/sub/dir || fail "a parent's record"
  ! trusted /repos/repo-evil || fail "a sibling sharing the prefix"
  ! trusted /repos || fail "a child's record"
}

@test "no directory, as a failed lookup gives, is not trusted, and the walk ends" {
  echo '{"projects":{"/":{"hasTrustDialogAccepted":false}}}' >"$config"

  run timeout 10 bash -c "source '$BATS_TEST_DIRNAME/trust.sh'; trusted ''"
  [ "$status" -eq 1 ] || fail "trusted '' gave $status"
  run timeout 10 bash -c "source '$BATS_TEST_DIRNAME/trust.sh'; trusted relative/dir"
  [ "$status" -eq 1 ] || fail "trusted relative/dir gave $status"
}

@test "a session asks nothing once its folder is trusted and the global answers are recorded" {
  echo '{"projects":{"/work":{"hasTrustDialogAccepted":true}}}' >"$config"
  ! asks_nothing /work || fail "Remote Control's answer is missing"

  dialogs_seen

  asks_nothing /work || fail_showing "$config" "it still asks"
}

# Auto mode's one-time "read outside the working directory?" prompt, which a
# relay successor otherwise waits on.
@test "a session still asks while auto mode's outside-read answer is missing" {
  echo '{"remoteDialogSeen":true,"projects":{"/work":{"hasTrustDialogAccepted":true}}}' >"$config"

  ! asks_nothing /work || fail "the outside-read answer is missing, yet nothing asks"
}
