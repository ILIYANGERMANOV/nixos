# shellcheck shell=bash disable=SC2154,SC2312 # default.nix sets the inputs, and a masked failure fails the assertion around it
# checks.opencode-headless, its first phase: runs opencode-kategory-review
# ($kategory), the headless flavor without browser QA, offline in a fresh
# HOME, with nobody there, and asserts:
#
# - `debug config` denies the question tool and ignores the project's own
#   opencode.json, and turns snapshots off;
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
#
# check-headless-review.sh is the second phase.
set -euo pipefail
# shellcheck source=/dev/null # the prelude, default.nix names it
source "$prelude"

project=$HOME/project
mkdir -p "$project"
cd "$project"

# A reviewed PR's own config, which must not load.
echo '{"username": "project-config-loaded"}' >opencode.json
"$kategory" debug config >config.json
jq -e '.permission.question == "deny"' config.json >/dev/null || fail "the question tool is not denied"
jq -e '.username != "project-config-loaded"' config.json >/dev/null || fail "the project's opencode.json loaded"
# OpenCode lowers the config's `snapshots` to `snapshot` on load.
jq -e '.snapshot == false' config.json >/dev/null || fail "snapshots are on"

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
# The lead spawns one reviewer, which runs one shell call, and the lead
# prints its final text.
jq -n --arg lead "$lead_model" --arg worker "$worker_model" \
  --arg command "echo $marker > marker.txt" --arg final "$final_text" \
  '{agents: [
    {model: $lead, match: "", turns: [
      {tool: "task", args: {description: "the scripted review", prompt: "Run the scripted command.", subagent_type: "reviewer"}},
      {text: $final}]},
    {model: $worker, match: "", turns: [
      {tool: "bash", args: {command: $command, description: "the scripted command"}},
      {text: "The scripted command ran."}]}
  ]}' >"$work/script.json"
start_model "$work/script.json"

scripted_run "$kategory" "run the scripted review"
[ "$(cat marker.txt 2>/dev/null)" = "$marker" ] || fail "the reviewer's shell call did not run: $(tail -c 2000 "$work/run.out" "$work/run.err")"
grep -qF "$final_text" "$work/run.out" || fail "run did not print the final text: $(cat "$work/run.out")"
jq -se --arg model "$lead_model" 'any(.[]; .model == $model)' "$work/requests" >/dev/null ||
  fail "no request ran on the lead's model: $(jq -c .model "$work/requests")"
jq -se --arg model "$worker_model" 'any(.[]; .model == $model)' "$work/requests" >/dev/null ||
  fail "no request ran on the worker's model: $(jq -c .model "$work/requests")"
# The lead's prose, the headless profile's with it, reaches the lead's
# requests only: a worker runs on its role's prose alone.
prose='# No user is present'
jq -se --arg model "$lead_model" --arg prose "$prose" \
  'all(.[] | select(.model == $model); .system | contains($prose))' "$work/requests" >/dev/null ||
  fail "a lead request lacks the headless prose"
jq -se --arg model "$worker_model" --arg prose "$prose" \
  'all(.[] | select(.model == $model); .system | contains($prose) | not)' "$work/requests" >/dev/null ||
  fail "a worker request holds the lead's prose"

# The events the adapter sent the kernel.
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

echo "opencode-headless-check: first phase all good"
