# shellcheck shell=bash disable=SC2154,SC2312 # default.nix sets the inputs, and a masked failure fails the assertion around it
# checks.opencode-headless: runs opencode-kategory-review ($kategory), the
# headless flavor without browser QA, offline in a fresh HOME, with nobody
# there, and asserts:
#
# - `debug config` denies the question tool and ignores the project's own
#   opencode.json;
# - its plugin ($plugin) runs this flavor's hooks ($hook_manifest): a lead may
#   not edit before its run exists;
# - `run --auto` against a scripted model ($scripted_model) exits 0 with no
#   step waiting for a person. The model sits on loopback, in place of
#   DeepSeek's API. KATEGORY_LEAD_MODEL and KATEGORY_WORKER_MODEL name two of
#   its models: the lead, on the first, spawns one reviewer, which runs a shell
#   call on the second, and the lead prints its final text;
# - the lead's prose, the headless profile's with it, reaches the lead's
#   requests and no worker's;
# - the adapter tells the kernel each model: the lead's sessionStart names
#   the lead's, the spawn's beforeTool the worker's, each with its provider;
#   every event of the lead names the agent it runs as (`lead_role`).
set -euo pipefail

export HOME=$PWD/home
project=$HOME/project
mkdir -p "$project"
cd "$project"

fail() {
  echo "opencode-headless-check: $*" >&2
  exit 1
}

# A reviewed PR's own config, which must not load.
echo '{"username": "project-config-loaded"}' >opencode.json
"$kategory" debug config >config.json
jq -e '.permission.question == "deny"' config.json >/dev/null || fail "the question tool is not denied"
jq -e '.username != "project-config-loaded"' config.json >/dev/null || fail "the project's opencode.json loaded"

# The plugin, imported as check.sh does, under this flavor's wrapper.
grep -qF "$hook_manifest" "$plugin" || fail "the plugin does not run this flavor's hooks"
cat >hooks.mjs <<'EOF'
const [plugin, directory] = process.argv.slice(2);
const { Kategory } = await import(plugin);
const hooks = await Kategory({ directory });
const sessionID = "ses_lead";
await hooks.event({ event: { type: "session.created", properties: { info: { id: sessionID } } } });
await hooks["command.execute.before"]({ command: "engineer", sessionID, arguments: "" }, { parts: [] });
try {
  const args = { filePath: `${directory}/a`, oldString: "a", newString: "b" };
  await hooks["tool.execute.before"]({ tool: "edit", sessionID, callID: "call_1" }, { args });
  console.log("allowed");
} catch (error) {
  console.log(error.message);
}
EOF
BUN_BE_BUN=1 "$kategory" hooks.mjs "$plugin" "$project" >hooks.out 2>&1 || fail "the plugin did not run: $(cat hooks.out)"
grep -qF "this lead has no run" hooks.out || fail "a lead edited before its run: $(cat hooks.out)"

marker=HEADLESS-MARKER
final_text="HEADLESS-DONE: the scripted run ended"
lead_model=scripted-lead
worker_model=scripted-worker
touch requests
python3 -I "$scripted_model" "$PWD/port" "$PWD/requests" "$lead_model" "$worker_model" \
  "echo $marker > marker.txt" "$final_text" &
model=$!
trap 'kill "$model" 2>/dev/null || true' EXIT
for _ in $(seq 100); do
  [ ! -s port ] || break
  sleep 0.1
done
[ -s port ] || fail "the scripted model did not start"

# The built-in deepseek provider, pointed at the scripted model, with its two
# models. No models.dev fetch: the build has no network.
provider=$(jq -cn --arg url "http://127.0.0.1:$(cat port)/v1" --arg lead "$lead_model" --arg worker "$worker_model" \
  '{provider: {deepseek: {options: {baseURL: $url}, models: {($lead): {}, ($worker): {}}}}}')

# A tap on the adapter, which runs each hook with subprocess.run: it records
# every command and the event on its stdin. Its sitecustomize shadows the
# interpreter's own, which this adapter does not need.
mkdir tap
cat >tap/sitecustomize.py <<'EOF'
import json
import os
import subprocess

run = subprocess.run


def tapped(args, *rest, **kwargs):
    with open(os.environ["HOOK_TAP"], "a") as tap:
        tap.write(json.dumps({"command": args, "input": kwargs.get("input")}) + "\n")
    return run(args, *rest, **kwargs)


subprocess.run = tapped
EOF
touch hooks.tap

status=0
# </dev/null is load-bearing: when stdin is not a TTY, `run` reads it to EOF
# for a piped message, so an open pipe stalls it after "init" forever.
OPENCODE_CONFIG_CONTENT=$provider DEEPSEEK_API_KEY=dummy OPENCODE_DISABLE_MODELS_FETCH=1 \
  KATEGORY_LEAD_MODEL=deepseek/$lead_model KATEGORY_WORKER_MODEL=deepseek/$worker_model \
  PYTHONPATH=$PWD/tap HOOK_TAP=$PWD/hooks.tap \
  timeout 120 "$kategory" run --auto "run the scripted review" </dev/null >run.out 2>run.err || status=$?
[ "$status" = 0 ] || fail "run exited $status: $(tail -c 2000 run.out run.err)"
[ "$(cat marker.txt 2>/dev/null)" = "$marker" ] || fail "the reviewer's shell call did not run: $(tail -c 2000 run.out run.err)"
grep -qF "$final_text" run.out || fail "run did not print the final text: $(cat run.out)"
jq -se --arg model "$lead_model" 'any(.[]; .model == $model)' requests >/dev/null ||
  fail "no request ran on the lead's model: $(jq -c .model requests)"
jq -se --arg model "$worker_model" 'any(.[]; .model == $model)' requests >/dev/null ||
  fail "no request ran on the worker's model: $(jq -c .model requests)"
# The lead's prose, the headless profile's with it, reaches the lead's
# requests only: a worker runs on its role's prose alone.
prose='# No user is present'
jq -se --arg model "$lead_model" --arg prose "$prose" \
  'all(.[] | select(.model == $model); .system | contains($prose))' requests >/dev/null ||
  fail "a lead request lacks the headless prose"
jq -se --arg model "$worker_model" --arg prose "$prose" \
  'all(.[] | select(.model == $model); .system | contains($prose) | not)' requests >/dev/null ||
  fail "a worker request holds the lead's prose"

# The events the adapter sent the kernel's hook, `state-hook <hook>`.
kernel_events() {
  jq -c --arg hook "$1" \
    'select((.command[0] | endswith("/state-hook")) and .command[1] == $hook) | .input | fromjson' hooks.tap
}
started=$(kernel_events resume)
spawned=$(kernel_events spawn)
jq -se --arg model "$lead_model" \
  'any(.[]; .event == "sessionStart" and .request_model == $model and .provider_name == "deepseek")' \
  <<<"$started" >/dev/null || fail "no sessionStart named the lead's model: $started"
jq -se --arg model "$worker_model" \
  'any(.[]; .tool == "delegate" and .input.model == $model and .provider_name == "deepseek")' \
  <<<"$spawned" >/dev/null || fail "no spawn named the worker's model: $spawned"
# The lead runs as OpenCode's default agent, which its first message names:
# the plugin sends it, so every lead event names it as `lead_role`.
jq -se 'all(.[]; .agent != null or .lead_role == "build") and any(.[]; .agent == null)' \
  <<<"$started$spawned" >/dev/null || fail "a lead event named no lead_role build: $started$spawned"

echo "opencode-headless-check: all good"
