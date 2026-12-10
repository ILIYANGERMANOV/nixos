# shellcheck shell=bash disable=SC2154,SC2312 # default.nix sets the inputs, and a masked failure fails the assertion around it
# The setup checks.opencode-headless's phases share, sourced by each: a fresh
# HOME under the working dir, the scripted model ($scripted_model) on
# loopback in place of DeepSeek's API, and `scripted_run`, which runs a
# kategory against it with a tap on its hook adapter.

# Every file below lives in the dir the phase started in, $work: a phase
# runs OpenCode in a project dir under it.
work=$PWD
export HOME=$work/home
mkdir -p "$HOME"

fail() {
  echo "opencode-headless-check: $*" >&2
  exit 1
}

lead_model=scripted-lead
worker_model=scripted-worker

# Starts the scripted model on script file $1 (see scripted-model.py), its
# requests logged to $work/requests, and waits for its port.
start_model() {
  touch "$work/requests"
  python3 -I "$scripted_model" "$work/port" "$work/requests" "$1" &
  model=$!
  trap 'kill "$model" 2>/dev/null || true' EXIT
  for _ in $(seq 100); do
    [ ! -s "$work/port" ] || break
    sleep 0.1
  done
  [ -s "$work/port" ] || fail "the scripted model did not start"
}

# A tap on the adapter, which runs each hook with subprocess.run: it records
# every command and the event on its stdin to $work/hooks.tap. Its
# sitecustomize shadows the interpreter's own, which this adapter does not
# need.
mkdir "$work/tap"
cat >"$work/tap/sitecustomize.py" <<'EOF'
import json
import os
import subprocess

run = subprocess.run


def tapped(args, *rest, **kwargs):
    # Bytes, as ctx sends git, are no hook's event.
    given = kwargs.get("input")
    event = given if isinstance(given, str) else None
    with open(os.environ["HOOK_TAP"], "a") as tap:
        tap.write(json.dumps({"command": args, "input": event}) + "\n")
    return run(args, *rest, **kwargs)


subprocess.run = tapped
EOF
touch "$work/hooks.tap"

# Runs kategory $1 to its end, `run --auto` with the rest of the args, against the
# started model: the built-in deepseek provider pointed at it, with its two
# models, the lead on the first and every other agent on the second. No
# models.dev fetch: the build has no network. Its output lands in $work/run.out
# and run.err; it fails the check on a non-zero exit. The variables set before
# the call reach the run.
scripted_run() {
  local kategory=$1 provider status=0
  shift
  provider=$(jq -cn --arg url "http://127.0.0.1:$(cat "$work/port")/v1" --arg lead "$lead_model" --arg worker "$worker_model" \
    '{provider: {deepseek: {options: {baseURL: $url}, models: {($lead): {}, ($worker): {}}}}}')
  # </dev/null is load-bearing: when stdin is not a TTY, `run` reads it to EOF
  # for a piped message, so an open pipe stalls it after "init" forever.
  OPENCODE_CONFIG_CONTENT=$provider DEEPSEEK_API_KEY=dummy OPENCODE_DISABLE_MODELS_FETCH=1 \
    KATEGORY_LEAD_MODEL=deepseek/$lead_model KATEGORY_WORKER_MODEL=deepseek/$worker_model \
    PYTHONPATH=$work/tap HOOK_TAP=$work/hooks.tap \
    timeout 120 "$kategory" run --auto "$@" </dev/null >"$work/run.out" 2>"$work/run.err" || status=$?
  [ "$status" = 0 ] || fail "run exited $status: $(tail -c 2000 "$work/run.out" "$work/run.err")"
}

# The events the adapter sent the kernel's hook $1, `state-hook <hook>`.
kernel_events() {
  jq -c --arg hook "$1" \
    'select((.command[0] | endswith("/state-hook")) and .command[1] == $hook) | .input | fromjson' "$work/hooks.tap"
}
