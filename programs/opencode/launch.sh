# shellcheck shell=bash disable=SC2154 # set by default.nix: the assembled script is checked whole
# opencode-kategory's effect: OpenCode gets its own data, state and cache dirs
# under ~/$kategory_dir and its config dir in the read-only $config_home, so it
# reads and writes nothing of the user's own ~/.config/opencode. The user's
# dirs ride along in $user_xdg_var as one JSON object, for plugin/kategory.js
# to hand back to every shell OpenCode runs.
#
# Untouched: ~/$kategory_dir and the user's dirs. OpenCode and `state` create
# what they need under the moved dirs; nothing here writes a file.
#
# An unset or empty dir is saved as its spec default, the dir gh and git use
# then. On macOS a tool that reads ~/Library unless XDG_CONFIG_HOME is set would
# move to ~/.config in OpenCode's shells; gh and git read ~/.config either way.
#
# KATEGORY_LEAD_MODEL and KATEGORY_WORKER_MODEL, each provider/model, pick the
# models for this launch: the lead's sets the top-level model and every lead
# role's in $role_rungs, the worker's every other role's. Each applies alone,
# and an empty one is unset. They reach OpenCode as OPENCODE_CONFIG_CONTENT,
# which it merges after every config file, deep-merged into any content the
# caller already set. Checked before anything is exported.

for var in KATEGORY_LEAD_MODEL KATEGORY_WORKER_MODEL; do
  # A model ID may hold a `/` itself (openrouter/vendor/model): only the
  # provider ends at the first one.
  if ! [[ ${!var:-} =~ ^([^/[:space:]]+/[^[:space:]]+)?$ ]]; then
    echo "$var=${!var} is not provider/model, such as deepseek/deepseek-v4-pro" >&2
    exit 2
  fi
done

if [[ -n ${KATEGORY_LEAD_MODEL:-}${KATEGORY_WORKER_MODEL:-} ]]; then
  rungs=()
  for role in "${!role_rungs[@]}"; do
    rungs+=(--arg "$role" "${role_rungs[$role]}")
  done
  rungs_json=$(jq -cn '$ARGS.named' "${rungs[@]}")
  OPENCODE_CONFIG_CONTENT=$(jq -cn --argjson rungs "$rungs_json" \
    --arg lead "${KATEGORY_LEAD_MODEL:-}" --arg worker "${KATEGORY_WORKER_MODEL:-}" '
      ({lead: $lead, worker: $worker} | with_entries(select(.value != ""))) as $models
      | ($rungs | with_entries(select($models[.value]) | .value = {model: $models[.value]})) as $agents
      | (env.OPENCODE_CONFIG_CONTENT // "" | if . == "" then {} else fromjson end)
        * (if $models.lead then {model: $models.lead} else {} end)
        * {agent: $agents}')
  export OPENCODE_CONFIG_CONTENT
fi

user_xdg=()
for var in "${!user_xdg_defaults[@]}"; do
  user_xdg+=(--arg "$var" "${!var:-$HOME/${user_xdg_defaults[$var]}}")
done
saved=$(jq -cn '$ARGS.named' "${user_xdg[@]}")
export "$user_xdg_var=$saved"

for var in "${!moved_xdg[@]}"; do
  export "$var=$HOME/$kategory_dir/${moved_xdg[$var]}"
done
export XDG_CONFIG_HOME=$config_home

exec opencode "$@"
