# shellcheck shell=bash
# Claude Code's records of two answers nobody is at a terminal to give, in
# its .claude.json (CLAUDE_CONFIG_DIR's, else $HOME's):
#   projects.<dir>.hasTrustDialogAccepted  the folder trust dialog
#   remoteDialogSeen                       Remote Control's first-run
#                                          "Enable Remote Control? (y/n)"
# Keyed: only these keys are set, everything else in the file is the user's
# and Claude Code's. Without them a session started under systemd or tmux
# waits on a dialog forever. Shared by the factory's servers (serve.sh) and
# claude-relay, which starts a successor session in a worktree.

claude_json() {
  printf '%s\n' "${CLAUDE_CONFIG_DIR:-$HOME}/.claude.json"
}

# trust <dir>: records both answers for <dir>.
trust() {
  # shellcheck disable=SC2016 # a jq filter
  write_claude_json --arg dir "$1" '.projects[$dir].hasTrustDialogAccepted = true | .remoteDialogSeen = true'
}

# remote_dialog_seen: records Remote Control's answer alone.
remote_dialog_seen() {
  write_claude_json '.remoteDialogSeen = true'
}

# write_claude_json <jq args>: the file through jq, written beside it and
# renamed over it, so Claude Code never reads half a file. It fails, the file
# untouched, unless jq wrote a JSON object: the file holds the user's login,
# MCP servers and projects. Each step's status is checked here, as a caller
# may run it where errexit is off (`if ! trust_worktree`).
write_claude_json() {
  local config tmp
  config=$(claude_json)
  [ -f "$config" ] || echo '{}' >"$config" || return
  tmp=$(mktemp "$config.XXXXXX") || return
  if jq "$@" "$config" >"$tmp" && jq -e 'type == "object"' "$tmp" >/dev/null; then
    mv "$tmp" "$config"
  else
    rm -f "$tmp"
    return 1
  fi
}

# trusted <dir>: whether Claude Code trusts <dir>: its own record or any
# parent folder's accepted the dialog. No directory (a failed lookup) is not
# trusted; a relative one is walked up to ".".
trusted() {
  local dir=$1 config
  local -a up=()
  [ -n "$dir" ] || return 1
  config=$(claude_json)
  while [ "$dir" != / ] && [ "$dir" != . ]; do
    up+=("$dir")
    dir=$(dirname "$dir")
  done
  [ -f "$config" ] &&
    jq -e '. as $root | any($ARGS.positional[]; $root.projects[.].hasTrustDialogAccepted == true)' \
      "$config" --args "${up[@]}" >/dev/null
}

# asks_nothing <dir>: whether a session in <dir> starts with no dialog.
asks_nothing() {
  local config
  config=$(claude_json)
  # shellcheck disable=SC2310 # a predicate
  trusted "$1" && jq -e '.remoteDialogSeen == true' "$config" >/dev/null
}
