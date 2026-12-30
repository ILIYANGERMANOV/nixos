# shellcheck shell=bash disable=SC2154 # set by another fragment: the assembled script is checked whole
# wait-deploy <sha>: wait until this box runs the system of that commit, or until
# it is clear that it will not. Reads only. Always ends with one stdout line,
# `deploy: <outcome> <url>`, and exits 0 only when the outcome is success:
#
#   success          the box runs it, boots it, and Home Manager applied its setup
#   settings-failed  the box runs it, but Home Manager failed
#   failure          the deploy failed
#   superseded       a newer deploy took its place
#   timeout          still none of these after about an hour
#   error            a bad argument, or the commit has no system; stderr says why
#
# On a box that runs the commit, a failure counts only once GitHub answers and
# shows no deployment of it that still waits for its pickup.
cmd_wait_deploy() {
  local sha url ref system outcome
  # The input is never echoed: it is not yet known to be a commit.
  [[ $# -eq 1 && $1 =~ ^[0-9a-f]{40}$ ]] || {
    echo "usage: factory-ctl wait-deploy <sha>, all 40 lowercase hex digits of one commit" >&2
    finish_wait error "https://github.com/$deploy_repo"
  }
  sha="$1"
  url="https://github.com/$deploy_repo/commit/$sha"

  ref=$(system_ref "$deploy_repo" "$sha" "$deploy_host")
  # The box accepts every flake's nixConfig, which can make Nix run a program.
  # This commit may be one nobody reviewed, and a wait only reads: so not here.
  system=$(nix eval --read-only --no-accept-flake-config --raw "$ref.outPath") || finish_wait error "$url"
  outcome=$(await_deploy "$sha" "$system")
  finish_wait "$outcome" "$url"
}

finish_wait() {
  echo "deploy: $1 $2"
  [ "$1" = success ] || exit 1
  exit 0
}

# Prints the outcome once there is one, or timeout after $wait_attempts looks.
await_deploy() {
  local sha="$1" system="$2" attempt running profile recorded settings github outcome
  for attempt in $(seq "$wait_attempts"); do
    # GitHub is read first: a deploy records its state here before it reports it
    # there, so once GitHub shows a status, the record is no older deploy's.
    # Then the links: a deploy sets them before it records its result, so a match
    # never meets a result from before the switch.
    github=$(github_deploy_state "$sha")
    running=$(readlink -f "$current_system")
    profile=$(readlink -f "$system_profile")
    recorded=$(recorded_deploy "$sha")
    settings=$(settings_unit_state)
    outcome=$(deploy_outcome "$system" "$running" "$profile" "$recorded" "$settings" "$github")
    [ "$outcome" = wait ] || {
      echo "$outcome"
      return 0
    }
    [ "$attempt" -eq "$wait_attempts" ] || sleep "$wait_seconds"
  done
  echo timeout
}

# deploy_outcome <wanted system> <running system> <system profile> <recorded
# state> <Home Manager unit state> <GitHub state>: the outcome, or wait. Pure.
#
# Both links must match: the running system changes before Home Manager runs, the
# profile after it, so with the running system alone the unit's `active` could be
# the old one's. What this box shows wins over GitHub, whose last report can be
# lost. Only a failure waits while the deployment is pending, or unknown and so
# maybe pending: it can be an earlier deploy's of the same commit. A success does
# not, since a deployment that a newer one overtook stays pending for good.
deploy_outcome() {
  local wanted="$1" running="$2" profile="$3" recorded="$4" settings="$5" github="$6"
  if [ "$running" = "$wanted" ] && [ "$profile" = "$wanted" ]; then
    case "$recorded:$settings:$github" in
      # The boot entry is written after the profile.
      in_progress:*) echo wait ;;
      failure:*:pending | *:failed:pending) echo wait ;;
      failure:*:unknown | *:failed:unknown) echo wait ;;
      # Before the recorded failure, which failed settings cause too.
      *:failed:*) echo settings-failed ;;
      failure:*) echo failure ;;
      *:active:*) echo success ;;
      *) echo wait ;;
    esac
  else
    case "$github" in
      failure | error) echo failure ;;
      inactive) echo superseded ;;
      *) echo wait ;;
    esac
  fi
}

# How this box recorded its deploy of commit $1. Nothing when the last root
# operation was another one.
recorded_deploy() {
  local file="$ops_state_dir/last.json"
  [ ! -e "$file" ] || jq -r --arg sha "$1" 'select(.op == "deploy" and .sha == $sha) | .state' "$file"
}

# is-active also exits non-zero for every state but active.
settings_unit_state() { systemctl is-active "$settings_unit" || true; }

# The state GitHub shows for the newest deployment of commit $1 to this host,
# `pending` before the pickup, `unknown` when GitHub does not answer. Nothing when
# there is no deployment, as after one from a Mac. A failed `gh api` can still
# print the error's body, so its output is used only when it succeeds.
github_deploy_state() {
  local id state
  id=$(gh api "repos/$deploy_repo/deployments?sha=$1&environment=$deploy_host&per_page=1" --jq '.[0].id // empty') || {
    echo unknown
    return 0
  }
  [ -n "$id" ] || return 0
  state=$(gh api "repos/$deploy_repo/deployments/$id/statuses?per_page=1" --jq '.[0].state // "pending"') || state=unknown
  echo "$state"
}
