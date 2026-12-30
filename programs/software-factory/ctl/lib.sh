# shellcheck shell=bash disable=SC2034,SC2154,SC2312 # other fragments and the preamble's pipefail: the assembled script is checked whole
# The rest of factory-ctl's shared state: the enabled set, live agents and
# local work. Sourced into one script after paths.sh, so these are plain
# functions over $HOME.

# systemctl --user and systemd-run --user find the user's systemd through it, and
# plain SSH can leave it unset.
export XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/run/user/$EUID}"

state_file="${XDG_STATE_HOME:-$HOME/.local/state}/factory/enabled"

# Exit codes the admin skills branch on.
readonly exit_refused=2    # refused: would lose work or end sessions
readonly exit_not_cloned=3 # a bare name with no clone; needs a URL

readonly force_hint="Rerun with --force to go ahead."

# repo_unit <verb> <repo>: runs a systemctl verb on the repository's server.
repo_unit() { systemctl --user "$1" "claude-rc@$2.service"; }

# Every Remote Control server, for systemctl: the repositories'
# (claude-rc@<repo>) and the home servers (claude-rc-<name>).
readonly server_units_glob='claude-rc[@-]*.service'

# The units of the servers that should run, one per line: the home servers, then
# the enabled repositories.
server_units() {
  printf 'claude-rc-%s.service\n' "${home_servers[@]}"
  enabled_repos | sed 's/.*/claude-rc@&.service/'
}

cloned_repos() {
  local dir
  for dir in "$repos_dir"/*/; do
    [ -d "$dir.git" ] && basename "$dir"
  done
  return 0
}

# The enabled set: one repository name per line. It is what boot starts, so a
# stopped repository stays stopped across reboots.
enabled_repos() {
  [ -f "$state_file" ] && cat "$state_file"
  return 0
}

is_enabled() { enabled_repos | grep -qxF "$1"; }

enable_repo() {
  mkdir -p "${state_file%/*}"
  {
    enabled_repos
    echo "$1"
  } | sort -u >"$state_file.tmp"
  mv "$state_file.tmp" "$state_file"
}

disable_repo() {
  mkdir -p "${state_file%/*}"
  # shellcheck disable=SC2310 # the || is for grep, which fails on the last name
  enabled_repos | grep -vxF "$1" >"$state_file.tmp" || true
  mv "$state_file.tmp" "$state_file"
}

# The live agents, one "pid<TAB>kind<TAB>cwd" line each, of kind remote-control
# (a session of a server) or other. Fails when it cannot tell. A command reads
# them once, with `|| die` or its own answer to a failure, and filters the text:
# inside a condition a failed read would count as no agents.
live_agents() { "$disk_plan" live-agents "$claude_process"; }
readonly agents_unreadable="could not list the live agents"

# agents_under <live> <dir>: those working in the directory or below it.
agents_under() {
  awk -F '\t' -v dir="$2" '$3 == dir || index($3, dir "/") == 1' <<<"$1"
}

# server_sessions <live> <repo>...: the sessions of these repositories' servers,
# the only agents that terminate ends.
server_sessions() {
  local live="$1" repo
  shift
  for repo in "$@"; do
    agents_under "$live" "$repos_dir/$repo" | awk -F '\t' '$2 == "remote-control"'
  done
}

# other_agents <live> <repo>...: every agent that server_sessions leaves out.
other_agents() {
  # shellcheck disable=SC2310,SC2312 # both only filter text, and grep fails on no match
  printf '%s' "$1" | grep -vxF -f <(server_sessions "$@") || true
}

worktrees_of() {
  git -C "$repos_dir/$1" worktree list --porcelain | sed -n 's/^worktree //p'
}

# The checkout holding $1, a path in a repository: its longest worktree, since
# git's own answer walks past a worktree that lost its .git to the checkout above.
# With none, $1 itself: its work reads as unknown.
checkout_of() {
  local repo="${1#"$repos_dir"/}"
  # shellcheck disable=SC2310,SC2312 # awk answers even when the listing fails
  worktrees_of "${repo%%/*}" | awk -v dir="$1" '
    (dir == $0 || index(dir, $0 "/") == 1) && length($0) > length(longest) { longest = $0 }
    END { print (longest == "" ? dir : longest) }
  ' || true
}

# What would be lost if the worktree were deleted, one phrase per line.
local_work() { "$disk_plan" local-work "$1"; }

# check_nothing_at_risk <live> <repo>: prints what stopping the repository would
# cost and fails if it costs anything: live agents, or worktrees with local work.
check_nothing_at_risk() {
  local live="$1" repo="$2" wt work label at_risk=0
  # shellcheck disable=SC2310 # a predicate
  check_no_live_agents "$live" "$repo" || at_risk=1
  # shellcheck disable=SC2312 # a failed listing has always read as no worktrees
  while read -r wt; do
    work=$(local_work "$wt" | paste -sd ',' | sed 's/,/, /g')
    if [ -n "$work" ]; then
      label=$(worktree_label "$repo" "$wt")
      echo "$repo: $label: $work"
      at_risk=1
    fi
  done < <(worktrees_of "$repo")
  return "$at_risk"
}

# check_no_live_agents <live> <repo>: prints how many agents work in the
# repository, and how many of them outlive its server. Fails if there are any.
check_no_live_agents() {
  local repo="$2" agents count others
  agents=$(agents_under "$1" "$repos_dir/$repo")
  [ -n "$agents" ] || return 0
  count=$(wc -l <<<"$agents")
  echo "$repo: $count live agent(s)"
  others=$(other_agents "$agents" "$repo" | wc -l)
  [ "$others" -eq 0 ] || echo "$repo: $others not ended by stop: ask chief, or close the agent"
  return 1
}

worktree_label() {
  case "$2" in
    "$repos_dir/$1") echo "main checkout" ;;
    *) echo "${2#"$repos_dir/$1"/}" ;;
  esac
}

# Shared by commands that take --force: sets $force and leaves the remaining
# arguments in $args.
parse_force() {
  force=0
  args=()
  local arg
  for arg in "$@"; do
    case "$arg" in
      --force) force=1 ;;
      *) args+=("$arg") ;;
    esac
  done
}

# refuse <reason> [hint]: exits as refused, with $force_hint when the caller
# offers to go ahead.
refuse() {
  echo "Refused: $1.${2:+ $2}" >&2
  exit "$exit_refused"
}
