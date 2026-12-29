# shellcheck shell=bash disable=SC2154,SC2312 # other fragments and the preamble's pipefail: the assembled script is checked whole
# What concerns every Remote Control server at once: restarting them all, and the
# Claude account they share.
#
# The active login is ~/.claude/.credentials.json with .oauthAccount in
# ~/.claude.json. A stored one is a folder of $accounts_dir, named by its
# account's ids, with credentials.json and oauth-account.json. A login is in one
# of the two, never both: its refresh token works once, so a copy would break it.

# The servers and their logins are under ~/.claude, wherever the caller's own
# Claude keeps its configuration (claude_json reads this).
unset CLAUDE_CONFIG_DIR

readonly active_credentials="$HOME/.claude/.credentials.json"
readonly switch_unit=factory-account-switch
# From TERM to KILL: long enough for a Claude process to finish renewing its
# login, and short enough that a server waiting on the lock does not give up.
readonly claude_grace_seconds=5

# account list | switch [text] | new. All that can be refused is refused here,
# before the job starts and ends the sessions.
cmd_account() {
  case "${1:-}:$#" in
    list:1) list_accounts ;;
    switch:1 | switch:2) switch_account "${2:-}" ;;
    new:1) new_account ;;
    *) die "usage: account list | switch [part of an email or organization] | new" ;;
  esac
}

list_accounts() {
  local rows
  rows=$(accounts)
  case "$rows" in
    "") echo "No account is active, and none is stored." ;;
    active*) account_labels <<<"$rows" ;;
    *)
      account_labels <<<"$rows"
      echo "No account is active."
      ;;
  esac
}

# With no text, the only other account.
switch_account() {
  local text="$1" rows matches listing state key label
  rows=$(accounts)
  matches=$(accounts_named "$text" <<<"$rows")
  case "$matches" in
    "")
      [ -n "$text" ] || die "no other account is stored. To add one: factory-ctl account new"
      listing=$(list_accounts)
      die "no account fits '$text'."$'\n'"$listing"
      ;;
    *$'\n'*)
      listing=$(account_labels <<<"$matches")
      die "several accounts fit, so name one:"$'\n'"$listing"
      ;;
    *) ;;
  esac
  IFS=$'\t' read -r state key label <<<"$matches"
  case "$state" in
    active) echo "$label is already active. Nothing was stopped." ;;
    *)
      echo "Switching to $label."
      start_swap "$key"
      ;;
  esac
}

new_account() {
  local active
  active=$(active_account)
  case "$active" in
    "") echo "No account is active, so there is no login to store." ;;
    *) echo "Storing the login of ${active#*$'\t'}." ;;
  esac
  # A login made before the job stored the old one would replace it.
  echo "Log in only once 'factory-ctl account list' says that no account is active."
  echo "Then, over SSH: claude-factory auth login"
  start_swap none
}

# Every account once, the active one first: state (active or stored), key and
# label, tab-separated. A stored login of the active account is an old one, so
# it is left out.
accounts() {
  local active folder account
  # shellcheck disable=SC2310 # a substitution has errexit off anyway
  active=$(active_account) || return
  [ -z "$active" ] || printf 'active\t%s\n' "$active"
  for folder in "$HOME/$accounts_dir"/*/; do
    [ -e "$folder/credentials.json" ] || continue
    # shellcheck disable=SC2310 # its failure is handled
    account=$(describe_account <"$folder/oauth-account.json") ||
      die "${folder}oauth-account.json does not name its account"
    [ "${account%%$'\t'*}" = "${active%%$'\t'*}" ] || printf 'stored\t%s\n' "$account"
  done
}

# The rows on stdin whose label holds the text in any case. With no text, the
# stored ones.
accounts_named() {
  text="$1" awk -F '\t' '
    BEGIN { text = tolower(ENVIRON["text"]) }
    text == "" ? $1 == "stored" : index(tolower($3), text)'
}

account_labels() { awk -F '\t' '{ print "  " $3 ($1 == "active" ? " - active" : "") }'; }

# Key and label of the active login's account. Nothing when no login is active.
active_account() {
  local config
  [ -e "$active_credentials" ] || return 0
  config=$(claude_json)
  # shellcheck disable=SC2310 # its failure is handled
  { jq .oauthAccount "$config" | describe_account; } 2>/dev/null ||
    die "$config does not name the account of the current login. Log in again: claude-factory auth login"
}

# Key and label of the oauthAccount on stdin. The key names a folder, so an id
# is held to what is safe as one. jq's errors can quote its input, so they are
# dropped.
describe_account() {
  # shellcheck disable=SC2016 # jq's variable
  jq -er '
    def id: strings | select(test("\\A[0-9A-Za-z-]+\\z"));
    "\(.accountUuid | id)_\(.organizationUuid | id)" as $key
    | [$key, "\(.emailAddress // "?") (\(.organizationName // "?"))"] | @tsv' 2>/dev/null
}

# start_swap <key|none>: runs account-swap as a unit of its own, which outlives
# the session that asked, and which systemd refuses to start twice. Its
# ExecStopPost= starts the servers again even if it fails or is killed.
start_swap() {
  local restart
  restart=$(restart_servers_command)
  cat <<EOF
Every session on this box ends now, then all servers restart.
To check: factory-ctl account list
Its log:  journalctl --user -u $switch_unit
EOF
  systemd-run --user --collect --unit="$switch_unit" --property=ExecStopPost="$restart" \
    "$0" account-swap "$1" ||
    die "the switch did not start, so nothing was stopped. Another one may still be running."
}

# account-swap <key|none>: the job of a switch. The lock keeps servers from
# starting until this process ends. The account changes only while no login is
# active, so the same switch run again finishes one that stopped anywhere.
cmd_account_swap() {
  local target="$1" stored
  umask 077
  take_factory_lock
  systemctl --user stop "$server_units_glob"
  end_leftover_claude
  store_active_login
  case "$target" in
    none)
      edit_claude_json 'del(.oauthAccount)'
      echo "No account is active."
      ;;
    *)
      stored="$HOME/$accounts_dir/$target"
      # shellcheck disable=SC2016 # jq's variable
      edit_claude_json --slurpfile account "$stored/oauth-account.json" '.oauthAccount = $account[0]'
      move_login "$stored/credentials.json" "$active_credentials"
      echo "The login of $target is active."
      ;;
  esac
}

# Claude processes outside the servers, such as those in tmux.
end_leftover_claude() {
  # pkill and pidwait read the name as a regex.
  local ours=(-x -u "$EUID" "${claude_process//./\\.}")
  may_find_none pkill -TERM "${ours[@]}"
  may_find_none timeout "$claude_grace_seconds" pidwait "${ours[@]}"
  may_find_none pkill -KILL "${ours[@]}"
}

# pkill and pidwait exit 1 when nothing matched, and timeout exits 124.
may_find_none() {
  local status=0
  "$@" || status=$?
  case "$status" in
    0 | 1 | 124) ;;
    *) die "$1 failed with exit $status, so the logins were left alone" ;;
  esac
}

store_active_login() {
  local active folder config
  active=$(active_account)
  [ -n "$active" ] || return 0
  folder="$HOME/$accounts_dir/${active%%$'\t'*}"
  mkdir -p "$folder"
  # mkdir leaves a folder that exists as it is.
  chmod 700 "$HOME/$accounts_dir" "$folder"
  config=$(claude_json)
  jq .oauthAccount "$config" >"$folder/oauth-account.json.tmp"
  mv "$folder/oauth-account.json.tmp" "$folder/oauth-account.json"
  chmod 600 "$active_credentials"
  move_login "$active_credentials" "$folder/credentials.json"
}

move_login() { mv --no-copy --no-target-directory "$1" "$2"; }

edit_claude_json() {
  # shellcheck disable=SC2310 # it checks each of its steps itself
  write_claude_json "$@" 2>/dev/null || die "could not set the account in ~/.claude.json"
}

# restart-all: restarts every server, which ends their sessions without asking.
# The caller may be a session of one of them, so the restart runs as a unit of
# its own, and what it does is said before it starts.
cmd_restart_all() {
  local command words
  command=$(restart_servers_command)
  read -ra words <<<"$command"
  echo "Restarting every server. All their sessions end now:"
  server_units
  systemd-run --user --collect "${words[@]}"
}

# The command that restarts every server, as one line whose words hold no space.
# Its path is absolute, as systemd wants it in an ExecStopPost=. It restarts
# rather than starts, so a server that is already up is replaced too.
restart_servers_command() {
  local systemctl units
  systemctl=$(command -v systemctl)
  units=$(server_units | paste -sd ' ')
  echo "$systemctl --user restart $units"
}
