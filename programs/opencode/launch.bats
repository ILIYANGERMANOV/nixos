#!/usr/bin/env bats
# shellcheck disable=SC2016,SC2030,SC2031,SC2089,SC2090,SC2312 # a stub's body expands when the stub runs, each test exports in its own subshell, a JSON value's quotes are its own, and a masked failure fails the assertion around it
# default.nix splices in these values. If a name here stops matching it, the
# assembled script fails its own shellcheck phase.

load ../shell-check/test_helper

setup() {
  export WORK="$BATS_TEST_TMPDIR"
  export HOME="$WORK/home"
  mkdir -p "$HOME"
  unset XDG_CONFIG_HOME XDG_DATA_HOME XDG_STATE_HOME XDG_CACHE_HOME
  unset KATEGORY_LEAD_MODEL KATEGORY_WORKER_MODEL OPENCODE_CONFIG_CONTENT

  # What OpenCode is started with: its arguments, then its environment.
  stub opencode 'printf "arg: %s\n" "$@"
for var in XDG_CONFIG_HOME XDG_DATA_HOME XDG_STATE_HOME XDG_CACHE_HOME; do echo "$var=${!var}"; done
echo "user: $OPENCODE_KATEGORY_USER_XDG"
echo "content: ${OPENCODE_CONFIG_CONTENT-unset}"'
}

launch() {
  {
    echo 'kategory_dir=.opencode-kategory'
    echo 'config_home=/nix/store/config-home'
    echo 'declare -A moved_xdg=([XDG_CACHE_HOME]=cache [XDG_DATA_HOME]=data [XDG_STATE_HOME]=state)'
    echo 'declare -A user_xdg_defaults=([XDG_CACHE_HOME]=.cache [XDG_CONFIG_HOME]=.config [XDG_DATA_HOME]=.local/share)'
    echo 'user_xdg_var=OPENCODE_KATEGORY_USER_XDG'
    printf 'role_rungs=%q\n' '{"engineer":"lead","implementer":"worker","review-lead":"lead","reviewer":"worker"}'
    echo "source '$BATS_TEST_DIRNAME/launch.sh'"
  } >"$WORK/wrapper"
  bash -euo pipefail "$WORK/wrapper" "$@"
}

# The saved user dirs, one `name=dir` per line, sorted.
saved() {
  sed -n 's/^user: //p' <<<"$1" | jq -r 'to_entries[] | "\(.key)=\(.value)"' | sort
}

# The OPENCODE_CONFIG_CONTENT OpenCode got, as given, or `unset`.
content() {
  sed -n 's/^content: //p' <<<"$1"
}

# The same, with its keys sorted, for comparing JSON.
config() {
  content "$1" | jq -cS .
}

@test "OpenCode gets its own data, state and cache dirs and the store's config dir, whatever the user set" {
  export XDG_CONFIG_HOME="$WORK/mine" XDG_STATE_HOME="$WORK/my-state"

  run launch

  [ "$status" -eq 0 ]
  [[ "$output" == *"XDG_CONFIG_HOME=/nix/store/config-home"* ]]
  [[ "$output" == *"XDG_DATA_HOME=$HOME/.opencode-kategory/data"* ]]
  [[ "$output" == *"XDG_STATE_HOME=$HOME/.opencode-kategory/state"* ]]
  [[ "$output" == *"XDG_CACHE_HOME=$HOME/.opencode-kategory/cache"* ]]
}

@test "unset user dirs are saved as their spec defaults" {
  run launch

  [ "$status" -eq 0 ]
  [ "$(saved "$output")" = "XDG_CACHE_HOME=$HOME/.cache
XDG_CONFIG_HOME=$HOME/.config
XDG_DATA_HOME=$HOME/.local/share" ]
}

@test "user dirs that are set are saved as set, an empty one as its default, and never the state dir" {
  export XDG_CONFIG_HOME="$WORK/my config" XDG_DATA_HOME="" XDG_CACHE_HOME="$WORK/my-cache"
  export XDG_STATE_HOME="$WORK/my-state"

  run launch

  [ "$status" -eq 0 ]
  [ "$(saved "$output")" = "XDG_CACHE_HOME=$WORK/my-cache
XDG_CONFIG_HOME=$WORK/my config
XDG_DATA_HOME=$HOME/.local/share" ]
}

@test "the arguments reach OpenCode as given" {
  run launch run --command engineer "fix the bug"

  [ "$status" -eq 0 ]
  [ "$(sed -n 's/^arg: //p' <<<"$output")" = 'run
--command
engineer
fix the bug' ]
}

@test "nothing is written in HOME" {
  run launch

  [ "$status" -eq 0 ]
  [ -z "$(ls -A "$HOME")" ]
}

@test "with no model set, OpenCode gets the config content as the caller left it" {
  run launch
  [ "$status" -eq 0 ]
  [ "$(content "$output")" = unset ]

  export OPENCODE_CONFIG_CONTENT='{ "model": "a/b",
  "permission": {} }'
  run launch
  [ "$status" -eq 0 ]
  [ "$(sed -n '/^content: /,$p' <<<"$output")" = "content: $OPENCODE_CONFIG_CONTENT" ]
}

@test "the lead's model is the top-level model and every lead role's" {
  export KATEGORY_LEAD_MODEL=deepseek/deepseek-v4-pro

  run launch

  [ "$status" -eq 0 ]
  [ "$(config "$output")" = '{"agent":{"engineer":{"model":"deepseek/deepseek-v4-pro"},"review-lead":{"model":"deepseek/deepseek-v4-pro"}},"model":"deepseek/deepseek-v4-pro"}' ]
}

@test "the worker's model is every other role's, and leaves the top-level model alone" {
  export KATEGORY_WORKER_MODEL=deepseek/deepseek-flash

  run launch

  [ "$status" -eq 0 ]
  [ "$(config "$output")" = '{"agent":{"implementer":{"model":"deepseek/deepseek-flash"},"reviewer":{"model":"deepseek/deepseek-flash"}}}' ]
}

@test "with both set, every role is named with its rung's model" {
  export KATEGORY_LEAD_MODEL=lead/big KATEGORY_WORKER_MODEL=worker/small

  run launch

  [ "$status" -eq 0 ]
  [ "$(config "$output")" = '{"agent":{"engineer":{"model":"lead/big"},"implementer":{"model":"worker/small"},"review-lead":{"model":"lead/big"},"reviewer":{"model":"worker/small"}},"model":"lead/big"}' ]
}

@test "an empty model is unset" {
  export KATEGORY_LEAD_MODEL="" KATEGORY_WORKER_MODEL=worker/small

  run launch

  [ "$status" -eq 0 ]
  [ "$(config "$output")" = '{"agent":{"implementer":{"model":"worker/small"},"reviewer":{"model":"worker/small"}}}' ]

  export KATEGORY_WORKER_MODEL=""
  run launch
  [ "$status" -eq 0 ]
  [ "$(content "$output")" = unset ]
}

@test "a model ID that holds a slash is kept whole" {
  export KATEGORY_WORKER_MODEL=openrouter/deepseek/deepseek-v4

  run launch

  [ "$status" -eq 0 ]
  [ "$(content "$output" | jq -r .agent.reviewer.model)" = openrouter/deepseek/deepseek-v4 ]
}

@test "a model that is not provider/model stops the launch before OpenCode starts" {
  for model in deepseek /deepseek deepseek/ "deep seek/flash"; do
    export KATEGORY_WORKER_MODEL=$model

    run launch

    [ "$status" -ne 0 ] || fail "$model was accepted"
    [[ "$output" == *"KATEGORY_WORKER_MODEL=$model is not provider/model"* ]]
    [[ "$output" != *"arg:"* && "$output" != *"user:"* ]] || fail "OpenCode started with $model"
  done
}

@test "the models merge into the caller's content, which keeps every other key" {
  export OPENCODE_CONFIG_CONTENT='{"model":"old/one","provider":{"scripted":{"npm":"x"}},"agent":{"reviewer":{"prompt":"p"}}}'
  export KATEGORY_LEAD_MODEL=lead/big KATEGORY_WORKER_MODEL=worker/small

  run launch

  [ "$status" -eq 0 ]
  [ "$(config "$output" | jq -c '{model, provider, reviewer: .agent.reviewer}')" = '{"model":"lead/big","provider":{"scripted":{"npm":"x"}},"reviewer":{"model":"worker/small","prompt":"p"}}' ]
}

@test "the lead's overlay, then the worker's, equals both at once" {
  export KATEGORY_LEAD_MODEL=lead/big KATEGORY_WORKER_MODEL=worker/small
  run launch
  both=$(config "$output")

  unset KATEGORY_WORKER_MODEL
  run launch
  export OPENCODE_CONFIG_CONTENT
  OPENCODE_CONFIG_CONTENT=$(content "$output")
  unset KATEGORY_LEAD_MODEL
  export KATEGORY_WORKER_MODEL=worker/small
  run launch

  [ "$status" -eq 0 ]
  [ "$(config "$output")" = "$both" ]
}

@test "applying the overlay twice equals applying it once" {
  export KATEGORY_LEAD_MODEL=lead/big KATEGORY_WORKER_MODEL=worker/small
  run launch
  once=$(config "$output")

  export OPENCODE_CONFIG_CONTENT
  OPENCODE_CONFIG_CONTENT=$(content "$output")
  run launch

  [ "$status" -eq 0 ]
  [ "$(config "$output")" = "$once" ]
}
