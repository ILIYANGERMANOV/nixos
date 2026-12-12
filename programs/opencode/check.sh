# shellcheck shell=bash disable=SC2154,SC2310,SC2312 # check.nix sets the inputs, run_tool never fails, and a masked failure fails the assertion around it
# checks.opencode: runs opencode-kategory ($kategory) offline in a fresh HOME
# and asserts on what OpenCode itself reports - `debug config`, `debug skill`,
# `debug agent`, a tool run as one agent, and the commands `serve` lists:
#
# - every role ($tiers) is a subagent, one that leads a flow ($lead_roles)
#   mode `all`, on its tier's model or its spawner's, and a project's
#   opencode.json sets the lead's;
# - every skill ($skills) is there and is a command, and none of the user's
#   ~/.claude, ~/.agents or ~/.config/opencode is read;
# - subagent_depth is set, and every instructions path in the store exists;
# - a role that may only read ($read_only_role) cannot run a shell or edit,
#   and a skill that bars the model from it runs only as its command;
# - the plugin loads from the store: a shell gets the user's XDG dirs back,
#   keeps the moved state dir, and finds state, ctx and qa-node;
# - its hooks reach the kernel and the guards: a lead may not edit or patch
#   before its run exists, and a session's bash history and model calls reach
#   the wait and context guards;
# - it remembers the background children running, a rewrite replaces the
#   very args object OpenCode runs the call with, and queued context reaches
#   the next system prompt once;
# - an envelope names its tool call, and a task's names the tokens each child
#   spent on its own model calls; a shell names the root session;
# - a failing adapter lets the call go on, with a note saying so;
# - no config dir OpenCode scans is writable, so it npm-installs nowhere.
set -euo pipefail

export HOME=$PWD/home
project=$HOME/project
mkdir -p "$project"
cd "$project"

fail() {
  echo "opencode-check: $*" >&2
  exit 1
}

# What the user has and opencode-kategory must not read.
for dir in .claude/skills/leak-claude .agents/skills/leak-agents; do
  mkdir -p "$HOME/$dir"
  printf -- '---\nname: %s\ndescription: must not load\n---\n' "${dir##*/}" >"$HOME/$dir/SKILL.md"
done
mkdir -p "$HOME/.config/opencode/agents"
printf -- '---\ndescription: must not load\nmode: subagent\n---\n' >"$HOME/.config/opencode/agents/leak.md"

# The read-only role in the project's config dir, which is then made
# read-only: OpenCode installs its plugin SDK into a writable config dir, and
# offline that waits about a minute.
project_config=$project/.opencode
mkdir -p "$project_config/agents"
cp "$read_only_role" "$project_config/agents/read-only.md"
chmod -R a-w "$project_config"

# One dir the user set and two left to their defaults.
export XDG_CONFIG_HOME=$HOME/user-config
unset XDG_DATA_HOME XDG_CACHE_HOME XDG_STATE_HOME

"$kategory" debug config >config.json
jq -e '.subagent_depth >= 3' config.json >/dev/null || fail "subagent_depth is not set"
# /undo and revert need snapshots: only the review flavor turns them off.
jq -e '.snapshot != false' config.json >/dev/null || fail "snapshots are off"
jq -e '.instructions | map(select(startswith("/") | not)) == ["CLAUDE.md"]' config.json >/dev/null ||
  fail "instructions do not name the project's CLAUDE.md"
jq -r '.instructions[] | select(startswith("/"))' config.json >absolute
[ -s absolute ] || fail "instructions name no file in the store"
while read -r file; do
  [ -f "$file" ] || fail "instructions name $file, which does not exist"
done <absolute

"$kategory" debug skill >skills.json
missing=$(jq -c --argjson want "$skills" '$want - map(.name)' skills.json)
[ "$missing" = "[]" ] || fail "skills missing: $missing"
jq -e 'map(.name) | index("leak-claude") == null and index("leak-agents") == null' skills.json >/dev/null ||
  fail "a skill from ~/.claude or ~/.agents loaded"

# Each role as OpenCode resolved it.
model_of_tier() {
  case $1 in
    small | medium) echo deepseek/deepseek-flash ;;
    large) echo deepseek/deepseek-v4-pro ;;
    null) echo inherited ;;
    *) fail "unknown tier $1" ;;
  esac
}
for role in $(jq -r 'keys[]' <<<"$tiers"); do
  "$kategory" debug agent "$role" >role.json
  mode=$(jq -r --arg role "$role" 'if index($role) then "all" else "subagent" end' <<<"$lead_roles")
  jq -e --arg mode "$mode" '.mode == $mode' role.json >/dev/null || fail "$role is not mode $mode"
  want=$(model_of_tier "$(jq -r --arg role "$role" '.[$role]' <<<"$tiers")")
  got=$(jq -r '.model // empty | "\(.providerID)/\(.modelID)"' role.json)
  [ "${got:-inherited}" = "$want" ] || fail "$role runs on ${got:-inherited}, not $want"
done
"$kategory" debug agent leak >/dev/null 2>&1 && fail "the agent from ~/.config/opencode loaded"
[ "$(jq -r .model config.json)" = deepseek/deepseek-v4-pro ] || fail "the lead is not on deepseek-v4-pro"

# A project's own opencode.json picks the lead's model over the harness's.
own_model=$HOME/own-model
mkdir -p "$own_model"
echo '{"model": "deepseek/deepseek-flash"}' >"$own_model/opencode.json"
(cd "$own_model" && "$kategory" debug config) >own-model.json
[ "$(jq -r .model own-model.json)" = deepseek/deepseek-flash ] ||
  fail "a project's opencode.json does not set the lead's model"

# A tool run as an agent prints the result as JSON, or a line saying why not.
run_tool() {
  "$kategory" debug agent "$1" --tool "$2" --params "$3" 2>&1 || true
}
for tool in bash edit write task spawn_agents; do
  [[ "$(run_tool read-only "$tool" '{}')" == *"Tool $tool is disabled"* ]] ||
    fail "the read-only role may use $tool"
done
[[ "$(run_tool reviewer edit '{}')" == *"Tool edit is disabled"* ]] || fail "the reviewer may edit"

# No role has the skill tool, so the lead (OpenCode's `build` agent) loads it.
run_tool build skill '{"name": "engineer"}' | jq -e '.result.title == "Loaded skill: engineer"' >/dev/null ||
  fail "the lead cannot load the engineer skill"

# What a shell sees, and whether `state` writes under the moved state dir.
# shellcheck disable=SC2016 # expanded by the shell OpenCode runs
probe='printf "%s\n" "$XDG_CONFIG_HOME" "$XDG_DATA_HOME" "$XDG_CACHE_HOME" "$XDG_STATE_HOME"
for program in state ctx qa-node; do command -v "$program" >/dev/null && echo "$program"; done
state dump probe >/dev/null 2>&1 || true'
run_tool implementer bash "$(jq -n --arg command "$probe" '{description: "probe", command: $command}')" >shell.json
jq -j .result.output shell.json >shell.out || fail "the shell did not run: $(cat shell.json)"
printf '%s\n' "$HOME/user-config" "$HOME/.local/share" "$HOME/.cache" "$HOME/.opencode-kategory/state" \
  state ctx qa-node >want.out
diff want.out shell.out || fail "a shell sees the XDG dirs or PATH above"
[ -f "$HOME/.opencode-kategory/state/state/kernel-v2.db" ] || fail "state did not use the moved state dir"
[ ! -e "$HOME/.local/state" ] || fail "something wrote the user's state dir"

# The plugin's hooks reach the kernel through the adapter. No hook fires
# offline: `debug agent --tool` skips them, and a prompt needs a model. So the
# plugin is imported by OpenCode's own runtime (BUN_BE_BUN makes its binary
# bun), under the wrapper's env, and its hooks called as OpenCode calls them.
# A failing adapter would let every call go.
cat >hooks.mjs <<'EOF'
const [plugin, directory] = process.argv.slice(2);
const { Kategory } = await import(plugin);
const hooks = await Kategory({ directory });
const lead = "ses_lead";
const child = "ses_child";
let calls = 0;
const created = (info) =>
  hooks.event({ event: { type: "session.created", properties: { info } } });
const modelCall = (id, input) =>
  hooks.event({
    event: {
      type: "message.updated",
      properties: {
        info: {
          id,
          sessionID: lead,
          role: "assistant",
          tokens: { input, output: 0, reasoning: 0, cache: { read: 0, write: 0 } },
        },
      },
    },
  });
// A call's error, or "allowed".
const before = async (sessionID, tool, args) => {
  try {
    await hooks["tool.execute.before"]({ tool, sessionID, callID: `call_${++calls}` }, { args });
    return "allowed";
  } catch (error) {
    return error.message;
  }
};
// A tool's output once its after-hooks ran.
const after = async (sessionID, tool, args) => {
  const output = { title: "", output: "ran", metadata: {} };
  await hooks["tool.execute.after"]({ tool, sessionID, callID: `call_${++calls}`, args }, output);
  return output.output;
};
const status = { command: "gh run view 1", description: "CI status" };

await created({ id: lead });
await created({ id: child, parentID: lead, agent: "implementer" });
await hooks["command.execute.before"]({ command: "engineer", sessionID: lead, arguments: "" }, { parts: [] });
const said = {
  edit: await before(lead, "edit", { filePath: `${directory}/a`, oldString: "a", newString: "b" }),
  patch: await before(lead, "apply_patch", { patchText: "*** Begin Patch\n*** Add File: a\n+b\n*** End Patch" }),
  status: await before(child, "bash", status),
  statusAgain: await before(child, "bash", status),
};
await modelCall("msg_1", 305000);
said.crossed = await after(lead, "glob", { pattern: "*" });
await modelCall("msg_2", 306000);
said.past = await after(lead, "glob", { pattern: "*" });
console.log(JSON.stringify(said));
EOF
BUN_BE_BUN=1 "$kategory" hooks.mjs "$plugin" "$project" >hooks.out 2>&1 || fail "the plugin did not run: $(cat hooks.out)"
said() {
  jq -r --arg key "$1" '.[$key]' hooks.out
}
# A lead that typed a flow's command may not edit before its run exists, by
# edit or by apply_patch, the edit of gpt- models.
[[ "$(said edit)" == *"this lead has no run"* ]] || fail "a lead edited before its run: $(cat hooks.out)"
[[ "$(said patch)" == *"this lead has no run"* ]] || fail "a lead patched before its run: $(cat hooks.out)"
# The session's bash history reaches the wait guard: a subagent reads CI once.
[ "$(said status)" = allowed ] || fail "a subagent's first CI read was denied: $(cat hooks.out)"
[[ "$(said statusAgain)" == *"a subagent never waits on CI"* ]] ||
  fail "a subagent read CI twice: $(cat hooks.out)"
# The session's model calls reach the context guard: it speaks as the context
# crosses 300k, not again while it stays past.
[[ "$(said crossed)" == *"Context 305k"* ]] || fail "crossing 300k told the lead nothing: $(cat hooks.out)"
[ "$(said past)" = ran ] || fail "the lead was told again past 300k: $(cat hooks.out)"

# The rest of the plugin's memory, read through a stub adapter: it answers each
# envelope with the envelope itself, and rewrites every read to read b.
stub=$PWD/stub-adapter
{
  echo "#!$BASH"
  cat <<'EOF'
envelope=$(cat)
case $(jq -r '.hook + ":" + (.tool // "")' <<<"$envelope") in
  before:read) echo '{"args": {"filePath": "b"}}' ;;
  *) jq -c '{context: tojson}' <<<"$envelope" ;;
esac
EOF
} >"$stub"
chmod +x "$stub"
sed "s|^const adapter = .*|const adapter = \"$stub\";|" "$plugin" >stub-plugin.mjs
grep -q "\"$stub\"" stub-plugin.mjs || fail "the stub did not replace the plugin's adapter"
cat >memory.mjs <<'EOF'
import { readFileSync } from "node:fs";
import { join } from "node:path";
const [plugin, directory] = process.argv.slice(2);
const { Kategory } = await import(plugin);
const hooks = await Kategory({ directory });
const lead = "ses_lead";
const child = "ses_child";
const grandchild = "ses_grandchild";
const created = (info) =>
  hooks.event({ event: { type: "session.created", properties: { info } } });
const modelCall = (sessionID, id, input) =>
  hooks.event({
    event: {
      type: "message.updated",
      properties: {
        info: {
          id,
          sessionID,
          role: "assistant",
          tokens: { input, output: 1, reasoning: 2, cache: { read: 3, write: 4 } },
        },
      },
    },
  });
// The envelope a task's after-hook sent: the stub's answer ends its output.
const sent = async (metadata) => {
  const output = { title: "", output: "ran", metadata };
  await hooks["tool.execute.after"]({ tool: "task", sessionID: lead, callID: "call", args: {} }, output);
  return JSON.parse(output.output.split("\n\n").at(-1));
};

await created({ id: lead });
await created({ id: child, parentID: lead, agent: "implementer" });
await created({ id: grandchild, parentID: child, agent: "researcher" });
// A call's message updates as it streams: its newest tokens count, once.
await modelCall(child, "msg_1", 1);
await modelCall(child, "msg_1", 10);
await modelCall(child, "msg_2", 5);
await modelCall(grandchild, "msg_3", 100);
const shell = { env: {} };
await hooks["shell.env"]({ cwd: directory, sessionID: grandchild }, shell);
const started = await sent({ background: true, sessionId: child });
await hooks.event({ event: { type: "session.idle", properties: { sessionID: child } } });
const ended = await sent({});
// OpenCode runs the call with the args object it passed the hook.
const args = { filePath: "a", limit: 10 };
await hooks["tool.execute.before"]({ tool: "read", sessionID: lead, callID: "read" }, { args });
// The child's idle queued its context for its next system prompt, once.
const system = async (sessionID) => {
  const output = { system: [] };
  await hooks["experimental.chat.system.transform"]({ sessionID }, output);
  return output.system;
};
const transform = async () => (await system(child)).map((note) => JSON.parse(note).hook);
const prompts = [await transform(), await transform()];
// The lead's instructions reach the root's system prompt alone.
const leadProse = readFileSync(join(process.env.OPENCODE_CONFIG_DIR, "lead.md"), "utf8");
const leadSystem = await system(lead);
console.log(
  JSON.stringify({
    started: started.running,
    ended: ended.running,
    args,
    prompts,
    call: ended.callID,
    spent: ended.spent,
    session: shell.env.STATE_SESSION,
    spawner: shell.env.STATE_SPAWNER,
    leadProse: leadSystem.length === 1 && leadSystem[0] === leadProse && leadProse.length > 0,
    childProse: (await system(child)).includes(leadProse),
  }),
);
EOF
BUN_BE_BUN=1 "$kategory" memory.mjs "$PWD/stub-plugin.mjs" "$project" >memory.out 2>&1 ||
  fail "the stubbed plugin did not run: $(cat memory.out)"
# A background child runs until it goes idle, a rewrite replaces the args, and
# a session's queued context reaches its next system prompt only. A task's
# envelope names its call and what the child spent, its grandchild aside, and
# a shell of any session names the root and the spawner tool. The lead's
# instructions reach the root's system prompt, never a child's.
jq -e '. == {
  started: ["ses_child"], ended: [], args: {filePath: "b"}, prompts: [["idle"], []],
  call: "call",
  spent: {ses_child: {input: 15, output: 2, reasoning: 4, cache: {read: 6, write: 8}}},
  session: "ses_lead", spawner: "spawn_agents", leadProse: true, childProse: false
}' memory.out >/dev/null ||
  fail "the plugin forgot a running child, kept args the hooks dropped, lost queued context, a call or the tokens spent, named no root session or spawner, or put the lead's prose in the wrong session: $(cat memory.out)"

# The spawner tool, run against a fake OpenCode client and a fake kernel: a
# `state` that prints the ready list the test keeps in $READY_FILE, or fails
# where it holds `fail`, and an adapter that logs each envelope to $SPAWN_LOG,
# denies the slot `denied` and fails on the end of the slot `ok`. The fake
# client logs to the same file. The slot `nostart` never gets a session: the
# fake `state` lists it while fewer than its two attempts' ends were told, as
# the kernel counts them from the envelopes alone.
spawn_state=$PWD/spawn-state
{
  echo "#!$BASH"
  cat <<'EOF'
ready=$(<"$READY_FILE")
[ "$ready" != fail ] || { echo "no run here" >&2 && exit 1; }
jq -c --slurpfile log "$SPAWN_LOG" '
  [$log[] | select(.hook == "after" and (.args.prompt | startswith("Reviewer: nostart")))] as $told
  | .spawns |= map(select(.assignment.id != "nostart" or ($told | length) < 2))' <<<"$ready"
EOF
} >"$spawn_state"
spawn_adapter=$PWD/spawn-adapter
{
  echo "#!$BASH"
  cat <<'EOF'
envelope=$(cat)
printf '%s\n' "$envelope" >>"$SPAWN_LOG"
case $(jq -r '[.hook, (.args.prompt // "" | split("\n")[0])] | join(" ")' <<<"$envelope") in
  "before Reviewer: denied") echo '{"deny": "not on the ready list"}' ;;
  "after Reviewer: ok") echo boom >&2 && exit 1 ;;
  *) echo '{}' ;;
esac
EOF
} >"$spawn_adapter"
chmod +x "$spawn_state" "$spawn_adapter"
sed -e "s|^const adapter = .*|const adapter = \"$spawn_adapter\";|" \
  -e "s|^const stateCommand = .*|const stateCommand = \"$spawn_state\";|" "$plugin" >spawn-plugin.mjs
[ "$(grep -cF -e "\"$spawn_adapter\"" -e "\"$spawn_state\"" spawn-plugin.mjs)" = 2 ] ||
  fail "the fakes did not replace the plugin's adapter and state"
cat >spawner.mjs <<'EOF'
import { appendFileSync, readFileSync, writeFileSync } from "node:fs";
const [plugin, directory] = process.argv.slice(2);
const { SPAWN_LOG: log, READY_FILE: readyFile } = process.env;
const record = (entry) => appendFileSync(log, `${JSON.stringify(entry)}\n`);

// The fake kernel: what each slot's attempts ended as, and the ready list it
// makes of them. A slot is listed until an attempt completes or it has used
// its attempts; `denied` never starts, so it stays listed. The fake `state`
// counts `nostart`'s.
const attempts = { ok: 1, fail: 2, hang: 1, denied: 1, stuck: 1 };
const ends = new Map();
const researchers = { started: 0 };
let scene;
const reviewer = (slot) => ({
  role: "reviewer",
  assignment: { kind: "reviewer", id: slot },
  brief: `Reviewer: ${slot}\nthe kernel's brief`,
});
const listed = (slot) =>
  !(ends.get(slot) ?? []).includes("completed") && (ends.get(slot) ?? []).length < attempts[slot];
const publish = () => {
  const ready = {
    review: () => ({
      spawning: "spawner",
      deadline: scene.deadline,
      spawns: [...["ok", "fail", "hang", "denied"].filter(listed), "nostart"].map(reviewer),
    }),
    gather: () => ({
      spawning: "spawner",
      deadline: null,
      spawns: [{ role: "researcher", assignment: null, allowed: 1 - researchers.started, brief: "## research ..." }],
    }),
    aborted: () => ({ spawning: "spawner", deadline: null, spawns: ["stuck"].filter(listed).map(reviewer) }),
    lead: () => ({ spawning: "lead", deadline: null, spawns: [reviewer("ok")] }),
    unready: () => null,
  }[scene.name]();
  writeFileSync(readyFile, ready === null ? "fail" : JSON.stringify({ version: 1, strict: true, ...ready }));
};

// The fake client: a reviewer's slot, from its brief, picks how its prompt
// ends. `fail` fails its first attempt, `hang` and `stuck` end only when
// aborted, `stuck` aborting the lead's call as it starts.
let ids = 0;
const hung = new Map();
const aborted = { data: { info: { error: { name: "MessageAbortedError", data: { message: "aborted" } } }, parts: [] } };
const done = (text) => ({
  data: {
    info: {},
    parts: [
      { type: "tool", state: { status: "completed" } },
      { type: "text", text },
    ],
  },
});
const client = {
  session: {
    create: async ({ body }) => {
      if (body.title.startsWith("reviewer nostart ")) {
        return { error: { message: "no session for nostart" } };
      }
      const id = `ses_${++ids}`;
      record({ event: "create", id, agent: body.agent, parentID: body.parentID });
      researchers.started += body.agent === "researcher" ? 1 : 0;
      publish();
      return { data: { id } };
    },
    prompt: ({ path: { id }, body }) => {
      record({ event: "prompt", id, agent: body.agent, text: body.parts[0].text });
      const slot = body.parts[0].text.match(/^Reviewer: (\w+)/)?.[1];
      const ended = (reply, state) => {
        ends.set(slot, [...(ends.get(slot) ?? []), state]);
        publish();
        return reply;
      };
      switch (slot) {
        case "fail":
          return Promise.resolve(
            (ends.get(slot) ?? []).length === 0
              ? ended({ data: { info: { error: { name: "APIError", data: { message: "the model said no" } } }, parts: [] } }, "error")
              : ended(done("fail's hand-back"), "completed"),
          );
        case "hang":
        case "stuck":
          return new Promise((resolve) => {
            hung.set(id, () => resolve(ended(aborted, "error")));
            if (slot === "stuck") scene.abort();
          });
        default:
          return Promise.resolve(slot === undefined ? done("research notes") : ended(done(`${slot}'s hand-back`), "completed"));
      }
    },
    abort: async ({ path: { id } }) => {
      record({ event: "abort", id });
      hung.get(id)?.();
      hung.delete(id);
      return { data: true };
    },
  },
};

const { Kategory } = await import(plugin);
const hooks = await Kategory({ directory, client });
const lead = "ses_lead";
await hooks.event({ event: { type: "session.created", properties: { info: { id: lead } } } });
const call = async (name, agents, extra = {}) => {
  const controller = new AbortController();
  scene = { name, abort: () => controller.abort(), ...extra };
  writeFileSync(log, "");
  publish();
  const started = Date.now();
  let result;
  try {
    result = await hooks.tool.spawn_agents.execute(agents === undefined ? {} : { agents }, { sessionID: lead, callID: "call", abort: controller.signal });
  } catch (error) {
    result = `threw: ${error.message}`;
  }
  // Each child's steps in order, from the fake client and the envelopes.
  const steps = {};
  for (const entry of readFileSync(log, "utf8").trim().split("\n").filter(Boolean).map((line) => JSON.parse(line))) {
    const id = entry.id ?? entry.callID;
    const step =
      entry.event === "create"
        ? `create ${entry.agent} under ${entry.parentID}`
        : entry.event === "prompt"
          ? `prompt ${entry.agent}: ${entry.text}`
          : entry.event === "abort"
            ? "abort"
            : entry.hook === "before"
              ? `before ${entry.tool} by ${entry.origin}`
              : `after ${entry.output.output.match(/state="(\w+)"/)[1]} of ${entry.output.metadata.sessionId}`;
    steps[id] = [...(steps[id] ?? []), step];
  }
  return { result, steps, seconds: Math.round((Date.now() - started) / 1000) };
};

const review = await call("review", undefined, { deadline: new Date(Date.now() + 1500).toISOString() });
const gather = await call("gather", [
  { role: "researcher", prompt: "topic A" },
  { role: "researcher", prompt: "topic B" },
  { role: "reviewer", prompt: "not now" },
]);
const abortedCall = await call("aborted", []);
const leadSpawns = await call("lead", []);
const unready = await call("unready", [{ role: "researcher", prompt: "topic A" }]);
console.log(JSON.stringify({ review, gather, aborted: abortedCall, lead: leadSpawns, unready }));
EOF
SPAWN_LOG=$PWD/spawn.log READY_FILE=$PWD/ready.json BUN_BE_BUN=1 "$kategory" spawner.mjs "$PWD/spawn-plugin.mjs" "$project" \
  >spawner.out 2>&1 || fail "the spawner test did not run: $(cat spawner.out)"
spawned() {
  jq -e "$1" spawner.out >/dev/null || fail "$2: $(jq -c "$3" spawner.out)"
}
# At review every listed slot starts at once, each child as: created under
# the lead, its start told the hooks as a task by the spawner, keyed on its
# own session, then prompted with the kernel's brief, then its end told them.
# A failed attempt is respawned as a new session; a hung one is aborted at the
# deadline; a denied one never runs nor starts again.
ok_steps='["create reviewer under ses_lead", "before task by spawner",
  "prompt reviewer: Reviewer: ok\nthe kernel'"'"'s brief", "after completed of ses_1"]'
spawned ".review.steps.ses_1 == $ok_steps" "the ok slot did not run in order" .review.steps
spawned '.review.steps.ses_2[-1] == "after error of ses_2" and .review.steps.ses_5[-1] == "after completed of ses_5"' \
  "a failed attempt was not respawned as a new session" .review.steps
spawned '.review.steps.ses_3[-2:] == ["abort", "after error of ses_3"]' "the hung child was not aborted" .review.steps
spawned '.review.steps.ses_4 == ["create reviewer under ses_lead", "before task by spawner"]' \
  "the denied child ran" .review.steps
spawned '.review.steps | keys | map(select(startswith("ses_"))) == ["ses_1", "ses_2", "ses_3", "ses_4", "ses_5"]' \
  "a child started twice" .review.steps
# A child whose session is never created still has its start and failed end
# told, each attempt under its own id, until the kernel lists it no more.
spawned '[.review.steps | to_entries[] | select(.key | startswith("unstarted_"))
  | .value == ["before task by spawner", "after error of " + .key]] == [true, true]' \
  "a child that never started was not told as a failed attempt, twice" .review.steps
# Its result holds each end as a task's, the denial, and the adapter's
# failure on one end: never dropped.
for part in '<task id=\"ses_5\" state=\"completed\">\n<task_result>\nfail'"'"'s hand-back' \
  'Denied: reviewer denied: not on the ready list' \
  'agent-hook-opencode failed, so no hook judged this: boom' \
  '<task_error>\nsession.create failed: {\"message\":\"no session for nostart\"}' \
  '<task id=\"ses_3\" state=\"error\">\n<task_error>\naborted'; do
  spawned ".review.result | contains(\"$part\")" "the review's result lacks $part" .review.result
done
# At a research step, the lead's agents of the step's role start, as many as
# it allows, each with the step's brief and its topic; the rest are reported.
spawned '.gather.steps | [.[] | .[2]] == ["prompt researcher: ## research ...\n\ntopic A"]' \
  "the research step did not start one researcher on its brief and topic" .gather
for part in 'researcher, agent 2: the ready list allowed no more' 'reviewer, agent 3: the ready list allowed no more'; do
  spawned ".gather.result | contains(\"$part\")" "the research result lacks $part" .gather.result
done
# The lead's call aborted: its child is aborted and its end told, at once.
spawned '.aborted.steps.ses_7[-2:] == ["abort", "after error of ses_7"] and .aborted.seconds < 1' \
  "an aborted call left its child running" .aborted
# A ready list that fails: the call says so, and only that.
spawned '.unready.steps == {} and .unready.result == "threw: state next --json failed: no run here"' \
  "a failed ready list was not reported alone" .unready
# A run whose lead spawns: nothing starts, and the call says so.
spawned '.lead.steps == {} and (.lead.result | contains("use the task tool"))' \
  "the spawner started agents in a run whose lead spawns" .lead

# An adapter that fails lets the call go on, with a note saying so.
broken=$PWD/broken-adapter
printf '#!%s\necho boom >&2\nexit 1\n' "$BASH" >"$broken"
chmod +x "$broken"
sed "s|^const adapter = .*|const adapter = \"$broken\";|" "$plugin" >broken-plugin.mjs
grep -q "\"$broken\"" broken-plugin.mjs || fail "the broken stub did not replace the plugin's adapter"
cat >broken.mjs <<'EOF'
const [plugin, directory] = process.argv.slice(2);
const { Kategory } = await import(plugin);
const hooks = await Kategory({ directory });
const call = { tool: "bash", sessionID: "ses_lead", callID: "call" };
const args = { command: "ls", description: "list" };
await hooks["tool.execute.before"](call, { args });
const output = { title: "", output: "ran", metadata: {} };
await hooks["tool.execute.after"]({ ...call, args }, output);
console.log(output.output);
EOF
BUN_BE_BUN=1 "$kategory" broken.mjs "$PWD/broken-plugin.mjs" "$project" >broken.out 2>&1 ||
  fail "a failing adapter stopped the call: $(cat broken.out)"
[[ "$(cat broken.out)" == *"agent-hook-opencode failed, so no hook judged this: boom"* ]] ||
  fail "a failing adapter left no note: $(cat broken.out)"

# Every skill is a command too: `serve` lists them over HTTP.
"$kategory" serve --port 0 >serve.log 2>&1 &
server=$!
trap 'kill "$server" 2>/dev/null || true' EXIT
for _ in $(seq 600); do
  url=$(sed -n 's|^opencode server listening on \(http://[^ ]*\)$|\1|p' serve.log)
  [ -z "$url" ] || break
  sleep 0.1
done
[ -n "$url" ] || fail "serve did not start: $(cat serve.log)"
curl -sf "$url/command" >commands.json
missing=$(jq -c --argjson want "$skills" '$want - map(select(.source == "skill") | .name)' commands.json)
[ "$missing" = "[]" ] || fail "skills with no command: $missing"

# OpenCode writes a .gitignore into each config dir it can write, then runs
# npm install there. So none in HOME means no launch above waited on npm.
written=$(find "$HOME" -name .gitignore)
[ -z "$written" ] || fail "OpenCode wrote a config dir, so it npm-installs there: $written"

echo "opencode-check: all good"
