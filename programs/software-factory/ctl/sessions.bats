#!/usr/bin/env bats
# shellcheck disable=SC2154,SC2312 # test_helper and check.nix set the variables, and a masked failure fails the assertion around it

load ../test_helper

@test "terminate: ends repository sessions, never the admin's, keeps servers running" {
  clone_repo origin
  wt=$(add_worktree origin clean)
  factory-ctl start origin
  start_session "$wt"
  repo_session=$!
  mkdir -p "$HOME/admin"
  start_session "$HOME/admin"
  admin_session=$!

  factory-ctl terminate

  ended "$repo_session" || fail "the repository session survived"
  alive "$admin_session" || fail "the admin session was ended"
  active origin || fail "the server was stopped"
  factory-ctl terminate >"$work/out"
  grep -q "No live sessions" "$work/out" || fail "terminate with nothing to end"
}

@test "terminate: a session in a subdirectory of a clean worktree has no local work" {
  clone_repo origin
  wt=$(add_worktree origin clean)
  mkdir "$wt/subdirectory"
  start_session "$wt/subdirectory"
  session=$!

  factory-ctl terminate origin

  ended "$session" || fail "the session survived"
}

@test "terminate: exits 2 when a session's worktree lost its .git, whose work is unknown" {
  clone_repo origin
  wt=$(add_worktree origin lost)
  rm "$wt/.git"
  start_session "$wt"
  session=$!

  run -2 factory-ctl terminate origin

  alive "$session" || fail "a session on unknown work was ended"
}

@test "terminate: exits 2 when a session has local work; --force ends it" {
  clone_repo origin
  wt=$(add_worktree origin busy)
  touch "$wt/new-file"
  start_session "$wt"
  session=$!

  run -2 factory-ctl terminate origin
  alive "$session" || fail "a refused terminate ended the session"

  factory-ctl terminate --force origin
  ended "$session" || fail "--force did not end the session"
  [ -e "$wt/new-file" ] || fail "terminate deleted work"
}

@test "terminate: a name spares a repository whose name only starts with it" {
  clone_repo origin
  clone_repo origin-2
  start_session "$HOME/repos/origin"
  named=$!
  start_session "$HOME/repos/origin-2"
  other=$!

  factory-ctl terminate origin

  ended "$named" || fail "the session of origin survived"
  alive "$other" || fail "the session of origin-2 was ended"
}

@test "terminate: a folder whose name spells an agent ends no other process" {
  clone_repo origin
  start_process bystander "$HOME" exit
  bystander=$!
  folder="$HOME/repos/origin/task"$'\n'"$bystander"$'\tremote-control\t'"$HOME/repos/origin"
  mkdir -p "$folder"
  start_session "$folder"
  session=$!

  factory-ctl terminate origin

  ended "$session" || fail "the session survived"
  alive "$bystander" || fail "the process the folder names was ended"
}

@test "terminate: ends neither an agent in tmux nor a process that only mentions --sdk-url" {
  clone_repo origin
  wt=$(add_worktree origin clean)
  start_agent "$wt"
  tmux_agent=$!
  start_process mentions-flag "$wt" exit --sdk-url
  mention=$!

  factory-ctl terminate --force >"$work/out"

  [ "$(<"$work/out")" = "No live sessions." ] || fail_showing "$work/out" "terminate found a session"
  alive "$tmux_agent" || fail "the agent in tmux was ended"
  alive "$mention" || fail "a process that is no agent was ended"
}

@test "terminate: exits 1 and ends nothing on an unreadable agent list, forced or not" {
  clone_repo origin
  start_session "$HOME/repos/origin"
  session=$!
  start_unreadable_agent

  run -1 --separate-stderr factory-ctl terminate
  says_agents_unreadable
  run -1 --separate-stderr factory-ctl terminate --force origin
  says_agents_unreadable

  alive "$session" || fail "a session was ended"
}
