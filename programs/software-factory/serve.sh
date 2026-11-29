# shellcheck shell=bash disable=SC2154 # set by another fragment: the assembled script is checked whole
# Applies the flavor, trusts the directory and replaces this process
# with a Remote Control server for it. Every factory shares one Claude account,
# so the box's label in the server name, and in place of the hostname at the
# start of each session's name, tells the phone which factory it is on.
serve() {
  local dir="$1" name="$2"
  shift 2
  enter "$dir"
  exec "$claude_unwrapped" remote-control --name "$name · $server_label" \
    --remote-control-session-name-prefix "$server_label" "$@"
}

# enter <dir>: what every Claude process the factory starts needs first. The
# flavor applied under the lock, the directory trusted, the bot's GitHub token
# exported and the directory entered. The token is read here, at run time:
# never an argument or a unit property, where `ps` and `systemctl show` print it.
enter() {
  open_factory_lock
  flock 9
  "$claude_bin" --version >/dev/null
  trust "$1"
  exec 9>&-

  GH_TOKEN=$(cat "$gh_token_file")
  export GH_TOKEN
  cd "$1" || exit
}

# Remote Control refuses an untrusted directory when nobody is at a
# terminal to confirm it, and on its first run it waits on stdin for
# "Enable Remote Control? (y/n)" - forever, under systemd, while the
# unit reports active. These are the records the two answers write.
trust() {
  local config="$HOME/.claude.json" tmp
  [ -f "$config" ] || echo '{}' >"$config"
  tmp=$(mktemp "$config.XXXXXX")
  jq --arg dir "$1" '.projects[$dir].hasTrustDialogAccepted = true | .remoteDialogSeen = true' "$config" >"$tmp"
  mv "$tmp" "$config"
}
