#!/usr/bin/env bats
# shellcheck disable=SC2016,SC2030,SC2031,SC2154,SC2312 # a session expands its own script, a helper reads the output of its own run, test_helper and check.nix set the variables, and a masked failure fails the assertion around it

load ../test_helper

# Repositories one and two are on, and off was turned off.
given_two_repos_on_and_one_off() {
  local name
  for name in one two off; do
    clone_repo "$name"
    factory-ctl start "$name"
  done
  factory-ctl stop off
  : >"$CALLS"
}

all_servers="claude-rc-admin.service claude-rc-chief.service claude-rc@one.service claude-rc@two.service"

@test "restart-all: restarts admin, chief and the enabled repositories alone, from a unit that outlives the server that asked" {
  given_two_repos_on_and_one_off

  factory-ctl restart-all

  # The one systemctl call is the unit's.
  [ "$(<"$CALLS")" = "systemd-run --user --collect $(command -v systemctl) --user restart $all_servers
systemctl --user restart $all_servers" ] || fail_showing "$CALLS" "unexpected calls"
}

@test "restart-all: says which servers restart and that their sessions end" {
  given_two_repos_on_and_one_off

  run -0 factory-ctl restart-all

  [ "$output" = "Restarting every server. All their sessions end now:
$(tr ' ' '\n' <<<"$all_servers")" ] || fail "unexpected output: $output"
}

@test "restart-all: works over plain SSH, where XDG_RUNTIME_DIR is unset" {
  unset XDG_RUNTIME_DIR

  factory-ctl restart-all

  called "systemctl --user restart claude-rc-admin.service claude-rc-chief.service"
}

# ─── Accounts ────────────────────────────────────────────────────────────────

# Account <who> is <who>@example.com of "<who> Ltd", and its login holds the
# token secret-<who>.
accounts="$HOME/.local/state/factory/accounts"
live="$HOME/.claude/.credentials.json" config="$HOME/.claude.json"

oauth_account() {
  jq -n --arg who "$1" '{
    accountUuid: "\($who)-account", emailAddress: "\($who)@example.com",
    organizationUuid: "\($who)-org", organizationName: "\($who) Ltd"
  }'
}
credentials() { echo "{\"claudeAiOauth\": {\"refreshToken\": \"secret-$1\"}}"; }
folder() { echo "$accounts/$1-account_$1-org"; }

given_active() {
  mkdir -p "$HOME/.claude"
  credentials "$1" >"$live"
  given_identity "$(oauth_account "$1")"
}
# ~/.claude.json with this oauthAccount among keys that are not the account's.
given_identity() {
  jq -n --argjson account "$1" '{
    projects: {"/repo": {hasTrustDialogAccepted: true}}, oauthAccount: $account, theme: "dark"
  }' >"$config"
}
given_stored() {
  mkdir -p "$(folder "$1")"
  credentials "$1" >"$(folder "$1")/credentials.json"
  oauth_account "$1" >"$(folder "$1")/oauth-account.json"
}

# Every login on disk, one per line: active or stored, whose, and its token.
logins() {
  local dir
  [ ! -e "$live" ] || login active "$live" <(jq .oauthAccount "$config")
  for dir in "$accounts"/*/; do
    [ ! -e "$dir/credentials.json" ] || login stored "$dir/credentials.json" "$dir/oauth-account.json"
  done
}
login() { echo "$1 $(jq -r .emailAddress "$3") $(jq -r .claudeAiOauth.refreshToken "$2")"; }
expect_logins() {
  local found
  found=$(logins)
  [ "$found" = "$1" ] || fail_showing "$work/journal" "expected the logins: $1"$'\n'"but found: $found"
}
ann_active_bob_stored="active ann@example.com secret-ann
stored bob@example.com secret-bob"
bob_active_ann_stored="active bob@example.com secret-bob
stored ann@example.com secret-ann"

# A refused systemd-run call names a restart too, so only systemctl's own count.
nothing_stopped() {
  ! grep -q '^systemctl' "$CALLS" || fail_showing "$CALLS" "a server was stopped or restarted"
}

# A process with this name that runs <on TERM> when told to end. It ends by
# itself after 30 s, so one that ignores TERM cannot hang a failed test.
start_process() {
  local name="$1" on_term="$2" _
  ln -sfn "$BASH" "$work/$name"
  rm -f "$work/ready"
  in_background "$work/$name" -c '
    trap "$1" TERM
    touch "$work/ready"
    for _ in $(seq 300); do sleep 0.1; done
  ' "$name" "$on_term"
  appears "$work/ready" || fail "$name never started"
}
start_claude() { start_process .fake-claude "${1-exit}"; }
appears() {
  local _
  for _ in $(seq 100); do
    [ ! -e "$1" ] || return 0
    sleep 0.1
  done
  return 1
}

@test "account list: shows every account and marks the active one, without a token" {
  given_active ann
  given_stored bob

  run -0 factory-ctl account list

  [ "$output" = "  ann@example.com (ann Ltd) - active
  bob@example.com (bob Ltd)" ] || fail "unexpected output: $output"
}

@test "account list: works before any account is stored" {
  run -0 factory-ctl account list

  [ "$output" = "No account is active, and none is stored." ] || fail "unexpected output: $output"
}

@test "account list: says when no account is active" {
  given_identity "$(oauth_account ann)"
  given_stored bob

  run -0 factory-ctl account list

  [ "$output" = "  bob@example.com (bob Ltd)
No account is active." ] || fail "unexpected output: $output"
}

@test "account list: shows an account once when an older login of it is stored" {
  given_active ann
  given_stored ann

  run -0 factory-ctl account list

  [ "$output" = "  ann@example.com (ann Ltd) - active" ] || fail "unexpected output: $output"
}

@test "account list: reads the servers' login, whatever configuration the caller's Claude uses" {
  given_active ann

  CLAUDE_CONFIG_DIR="$work/elsewhere" run -0 factory-ctl account list

  [ "$output" = "  ann@example.com (ann Ltd) - active" ] || fail "unexpected output: $output"
}

@test "account switch: with one other account, moves to it and stores the active one" {
  given_active ann
  given_stored bob

  factory-ctl account switch

  expect_logins "$bob_active_ann_stored"
}

@test "account switch: finds the account by part of its email, in any case" {
  given_active ann
  given_stored bob
  given_stored cat

  factory-ctl account switch BOB@ex

  expect_logins "$bob_active_ann_stored
stored cat@example.com secret-cat"
}

@test "account switch: finds the account by part of its organization, in any case" {
  given_active ann
  given_stored bob
  given_stored cat

  factory-ctl account switch 'B LTD'

  expect_logins "$bob_active_ann_stored
stored cat@example.com secret-cat"
}

@test "account switch: changes only oauthAccount in ~/.claude.json" {
  given_active ann
  given_stored bob
  jq -S 'del(.oauthAccount)' "$config" >"$work/rest"

  factory-ctl account switch

  jq -S .oauthAccount "$config" | cmp - <(oauth_account bob | jq -S .)
  jq -S 'del(.oauthAccount)' "$config" | cmp - "$work/rest"
}

@test "account switch: there and back ends where it began" {
  given_active ann
  given_stored bob
  cp "$config" "$work/before"

  factory-ctl account switch
  factory-ctl account switch

  expect_logins "$ann_active_bob_stored"
  cmp <(jq -S . "$config") <(jq -S . "$work/before")
}

@test "account switch: overwrites an older stored login of the account it leaves" {
  given_active ann
  given_stored bob
  given_stored ann
  credentials ann-old >"$(folder ann)/credentials.json"

  factory-ctl account switch bob

  expect_logins "$bob_active_ann_stored"
}

@test "account switch: works when no account is active" {
  given_stored bob

  factory-ctl account switch

  expect_logins "active bob@example.com secret-bob"
}

@test "account switch: keeps the stored logins from every other user" {
  given_active ann
  given_stored bob
  chmod 755 "$accounts"
  chmod 644 "$live"

  factory-ctl account switch

  exposed=$(find "$accounts" "$config" \
    '(' -type d ! -perm 700 -o -type f ! -perm 600 ')' ! -path "$(folder bob)*")
  [ -z "$exposed" ] || fail "open to other users: $exposed"
}

@test "account switch: says who is next, that sessions end and how to check, without a token" {
  given_active ann
  given_stored bob

  run -0 factory-ctl account switch

  [ "$output" = "Switching to bob@example.com (bob Ltd).
Every session on this box ends now, then all servers restart.
To check: factory-ctl account list
Its log:  journalctl --user -u factory-account-switch" ] || fail "unexpected output: $output"
  ! grep secret "$work/journal" "$CALLS" || fail "a token was printed"
}

# ─── Refused before anything stops ───────────────────────────────────────────

@test "account switch: the active account stays, and nothing stops" {
  given_active ann
  given_stored bob

  run -0 factory-ctl account switch ann

  [ "$output" = "ann@example.com (ann Ltd) is already active. Nothing was stopped." ] || fail "unexpected output: $output"
  nothing_stopped
  expect_logins "$ann_active_bob_stored"
}

@test "account switch: refuses a text no account has, and lists them" {
  given_active ann
  given_stored bob

  # A regex would match both.
  run -1 factory-ctl account switch '.*'

  [ "$output" = "factory-ctl: no account fits '.*'.
  ann@example.com (ann Ltd) - active
  bob@example.com (bob Ltd)" ] || fail "unexpected output: $output"
  nothing_stopped
}

@test "account switch: refuses a text several accounts have, and lists those" {
  given_active ann
  given_stored bob
  given_stored bobby

  run -1 factory-ctl account switch bob

  [ "$output" = "factory-ctl: several accounts fit, so name one:
  bob@example.com (bob Ltd)
  bobby@example.com (bobby Ltd)" ] || fail "unexpected output: $output"
  nothing_stopped
}

@test "account switch: refuses to choose between several others" {
  given_active ann
  given_stored bob
  given_stored cat

  run -1 factory-ctl account switch

  [ "$output" = "factory-ctl: several accounts fit, so name one:
  bob@example.com (bob Ltd)
  cat@example.com (cat Ltd)" ] || fail "unexpected output: $output"
  nothing_stopped
}

@test "account switch: refuses when no other account is stored" {
  given_active ann

  run -1 factory-ctl account switch

  [ "$output" = "factory-ctl: no other account is stored. To add one: factory-ctl account new" ] || fail "unexpected output: $output"
  nothing_stopped
}

# A login that does not name its account could be filed under the wrong one.
refuses_identity() {
  given_active ann
  given_stored bob
  given_identity "$1"

  run -1 factory-ctl account switch bob
  [[ $output == *"does not name the account of the current login"* ]] || fail "unexpected output: $output"
  [[ $output != *secret* ]] || fail "a token was printed"
  run -1 factory-ctl account new

  nothing_stopped
  [ "$(<"$live")" = "$(credentials ann)" ] || fail "the active login moved"
}

@test "account switch and new: refuse a login with no oauthAccount" {
  refuses_identity null
}

@test "account switch and new: refuse a login with no account id" {
  refuses_identity '{"organizationUuid": "ann-org", "emailAddress": "secret"}'
}

@test "account switch and new: refuse a login with no organization id" {
  refuses_identity '{"accountUuid": "ann-account", "emailAddress": "secret"}'
}

@test "account switch and new: refuse an id that would lead out of the accounts folder" {
  refuses_identity '{"accountUuid": "../secret", "organizationUuid": "ann-org"}'
}

@test "account switch: refuses while another one runs, and stops nothing" {
  given_active ann
  given_stored bob
  mkdir -p "$UNITS"
  touch "$UNITS/factory-account-switch.service"

  run -1 factory-ctl account switch

  [[ $output == *"the switch did not start, so nothing was stopped. Another one may still be running."* ]] ||
    fail "unexpected output: $output"
  nothing_stopped
  expect_logins "$ann_active_bob_stored"
}

@test "account: refuses what it does not know, and stops nothing" {
  given_active ann
  given_stored bob

  run -1 factory-ctl account switch bob ltd
  run -1 factory-ctl account
  run -1 factory-ctl account remove

  nothing_stopped
}

# ─── New ─────────────────────────────────────────────────────────────────────

@test "account new: stores the current login and leaves none active" {
  given_active ann

  run -0 factory-ctl account new

  expect_logins "stored ann@example.com secret-ann"
  [ "$(jq -c . "$config")" = '{"projects":{"/repo":{"hasTrustDialogAccepted":true}},"theme":"dark"}' ] ||
    fail_showing "$config" "it still names the account, or lost another key"
}

# A login made before the job stored the old one would replace it.
@test "account new: says to log in only once no account is active" {
  given_active ann

  run -0 factory-ctl account new

  [ "$output" = "Storing the login of ann@example.com (ann Ltd).
Log in only once 'factory-ctl account list' says that no account is active.
Then, over SSH: claude-factory auth login
Every session on this box ends now, then all servers restart.
To check: factory-ctl account list
Its log:  journalctl --user -u factory-account-switch" ] || fail "unexpected output: $output"
}

@test "account new: a switch by email goes back without a login" {
  given_active ann
  given_stored bob

  factory-ctl account new
  factory-ctl account switch ann@example.com

  expect_logins "$ann_active_bob_stored"
}

# ─── Sessions and servers ────────────────────────────────────────────────────

@test "account switch: stops every server, then restarts admin, chief and the enabled repositories" {
  given_two_repos_on_and_one_off
  given_active ann
  given_stored bob

  factory-ctl account switch

  [ "$(grep '^systemctl' "$CALLS")" = "systemctl --user stop claude-rc[@-]*.service
systemctl --user restart $all_servers" ] || fail_showing "$CALLS" "unexpected stops and starts"
}

@test "account switch: ends the sessions outside the servers, and no other process" {
  given_active ann
  given_stored bob
  start_claude
  session=$!
  # A regex .fake-claude would match it.
  start_process xfake-claude exit
  other=$!

  factory-ctl account switch

  ended "$session" || fail "a session is still running"
  alive "$other" || fail "a process that is not Claude was ended"
  expect_logins "$bob_active_ann_stored"
}

@test "account switch: ends a session that ignores TERM" {
  given_active ann
  given_stored bob
  start_claude ''
  session=$!

  factory-ctl account switch

  ended "$session" || fail "the session is still running"
  expect_logins "$bob_active_ann_stored"
}

@test "account switch: stores the login a session renewed as it ended" {
  given_active ann
  given_stored bob
  credentials ann-renewed >"$work/renewed"
  start_claude 'cp "$work/renewed" "$HOME/.claude/.credentials.json"; exit'

  factory-ctl account switch

  expect_logins "active bob@example.com secret-bob
stored ann@example.com secret-ann-renewed"
}

@test "account switch: a server that starts meanwhile waits, then finds the new login" {
  given_active ann
  given_stored bob
  # As serve.sh does: take the lock, then read the login.
  start_claude '
    flock --wait 20 "$HOME/.claude/.factory.lock" \
      sh -c "cp $HOME/.claude/.credentials.json $work/seen.tmp; mv $work/seen.tmp $work/seen" &
    exit'

  factory-ctl account switch

  appears "$work/seen" || fail "the server never got the lock"
  [ "$(<"$work/seen")" = "$(credentials bob)" ] || fail_showing "$work/seen" "the server read the login mid-switch"
}

@test "account switch: gives up when the lock stays held, and restarts the servers" {
  given_active ann
  given_stored bob
  in_background flock "$HOME/.claude/.factory.lock" sh -c "touch $work/held; exec sleep 30"
  appears "$work/held"

  factory-ctl account switch

  not_called "--user stop"
  called "systemctl --user restart claude-rc-admin.service claude-rc-chief.service"
  expect_logins "$ann_active_bob_stored"
}

@test "account switch: restarts the servers when the swap fails, and keeps both logins" {
  given_active ann
  given_stored bob
  # In the way of ann's folder.
  touch "$(folder ann)"

  factory-ctl account switch

  called "systemctl --user restart claude-rc-admin.service claude-rc-chief.service"
  expect_logins "$ann_active_bob_stored"
}

@test "account switch: activates no login when it cannot name the next account" {
  given_active ann
  given_stored bob
  # Runs after the switch read bob's account, and before it names it.
  start_claude "echo '{' >'$(folder bob)/oauth-account.json'; exit"

  factory-ctl account switch

  # Bob's login no longer says whose it is.
  expect_logins "stored ann@example.com secret-ann
stored  secret-bob"
  called "systemctl --user restart claude-rc-admin.service claude-rc-chief.service"
}

# ─── A swap that stopped halfway ─────────────────────────────────────────────

# The disk as each step of a switch from ann to bob leaves it. `account new`
# shares the steps up to stopped_after_storing.
stopped_storing_identity() {
  mkdir -p "$(folder ann)"
  echo '{"accountUu' >"$(folder ann)/oauth-account.json.tmp"
}
stopped_after_identity() {
  mkdir -p "$(folder ann)"
  oauth_account ann >"$(folder ann)/oauth-account.json"
}
stopped_after_storing() {
  stopped_after_identity
  mv "$live" "$(folder ann)/credentials.json"
}
stopped_after_naming() {
  stopped_after_storing
  given_identity "$(oauth_account bob)"
}
stopped_after_activating() {
  stopped_after_naming
  mv "$(folder bob)/credentials.json" "$live"
}

finishes_switch_to_bob() {
  given_active ann
  given_stored bob
  "$@"

  factory-ctl account switch bob

  expect_logins "$bob_active_ann_stored"
}

@test "account switch: finishes one that stopped while it stored the identity" {
  finishes_switch_to_bob stopped_storing_identity
}

@test "account switch: finishes one that stopped after it stored the identity" {
  finishes_switch_to_bob stopped_after_identity
}

@test "account switch: finishes one that stopped after it stored the login" {
  finishes_switch_to_bob stopped_after_storing
}

@test "account switch: finishes one that stopped after it named the next account" {
  finishes_switch_to_bob stopped_after_naming
}

@test "account switch: finishes one that stopped after it activated the next login" {
  finishes_switch_to_bob stopped_after_activating
}

finishes_new() {
  given_active ann
  "$@"

  factory-ctl account new

  expect_logins "stored ann@example.com secret-ann"
  [ "$(jq .oauthAccount "$config")" = null ] || fail_showing "$config" "it still names an account"
}

@test "account new: finishes one that stopped after it stored the identity" {
  finishes_new stopped_after_identity
}

@test "account new: finishes one that stopped after it stored the login" {
  finishes_new stopped_after_storing
}
