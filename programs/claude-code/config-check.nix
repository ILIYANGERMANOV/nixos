# checks.claude-config: the real configuration, where checks.claude-code tests
# the logic against synthetic input. It fails when a catalog skill is hidden from
# the model, and when a size passes its ceiling. A rise in a ceiling is the
# visible diff that says a change costs every agent more start-up context.
# It also holds the rendered subagents to their contract: an allowlist of tools
# with no MCP, only fields that are known (fixtures/ proves an unknown one and a
# bad cacheTtl fail), every preload installed, and the factory section in the
# factory's render alone, and every flavor's settings to running the state
# hooks and the guards through the adapter, and nothing else but the lead's
# sleeper, to denying the picker, as every question is text, and to turning
# fork mode off, so a subagent's spawn runs in the foreground. Every flavor's
# lead instructions carry the engineering topic.
#
# Sizes are programs/agents' budget and budget/'s, each `<ceiling key> <subject>
# <bytes>` lines, against their ceilings in tokens merged. A size over its ceiling
# fails the check with an `OVER` line in its log. `.report` is the table
# (`just skill-budget`), and fails the same way.
{
  pkgs,
  lib ? pkgs.lib,
  frontmatter,
  hiddenSkills,
  skillNames,
  # Skills every flavor gets: the base profile's.
  baseProfileSkills,
  roleSkills,
  agentSources,
  factoryAgentSources,
  # Each flavor's settings.json as its wrapper writes it, by flavor name.
  flavorSettings,
  # Seconds the lead's sleeper (wake/) sleeps before its check.
  wakeSleep,
  # Each flavor's lead instructions (~/.claude/CLAUDE.md), by flavor name.
  flavorInstructions,
  # budget-compare, see budget/.
  compare,
  sizes,
  ceilings,
}:

let
  hiddenCatalogSkills = lib.intersectLists hiddenSkills skillNames;

  # A preload Claude Code cannot find is skipped with only a debug-log line.
  uninstalledPreloads = lib.subtractLists baseProfileSkills roleSkills;

  allSizes = pkgs.concatText "claude-config-all-sizes" sizes;
  # The ceilings of both, where one key in two files is an error.
  allCeilings = pkgs.runCommand "claude-config-ceilings.json" { nativeBuildInputs = [ pkgs.jq ]; } ''
    jq -s 'if (map(keys) | add | length) == (add | length) then add
      else error("a ceiling key in two files") end' \
      ${lib.concatMapStringsSep " " (file: lib.escapeShellArg "${file}") ceilings} >"$out"
  '';

  report = pkgs.runCommand "claude-config-report" { nativeBuildInputs = [ compare ]; } ''
    budget-compare ${allSizes} ${allCeilings} >"$out"
  '';
in
assert lib.assertMsg (
  hiddenCatalogSkills == [ ]
) "skillOverrides hides catalog skill(s): ${toString hiddenCatalogSkills}";
assert lib.assertMsg (
  uninstalledPreloads == [ ]
) "subagents preload skill(s) not in the base profile: ${toString uninstalledPreloads}";
pkgs.runCommand "claude-config-check"
  {
    nativeBuildInputs = [
      compare
      pkgs.jq
      pkgs.yq-go
    ];
    passthru = { inherit report; };
  }
  ''
    ${frontmatter}

    # Claude Code ignores a field it does not know, and a misspelled `tools`
    # would quietly widen what the agent may do, hence the allowlist of fields.
    die() {
      echo "subagent $1: $2" >&2
      exit 1
    }
    check_agent() {
      fm=$(frontmatter "$2")
      [ "$(yq -r '.name // ""' <<<"$fm")" = "$1" ] || die "$1" "name differs from the file name"
      [ -n "$(yq -r '.description // ""' <<<"$fm")" ] || die "$1" "no description"
      tools=$(yq -r '.tools // ""' <<<"$fm")
      [ -n "$tools" ] || die "$1" "no tools allowlist"
      case "$tools" in
        *mcp__*) die "$1" "an MCP tool in its allowlist" ;;
      esac
      [ "$(yq -r '.omitClaudeMd // false' <<<"$fm")" = true ] || die "$1" "keeps CLAUDE.md"
      # The fields we render, each in the doc's "Supported frontmatter fields":
      # https://code.claude.com/docs/en/sub-agents
      for field in $(yq -r 'keys | .[]' <<<"$fm"); do
        case "$field" in
          name | description | tools | omitClaudeMd | effort | model | experimental | skills) ;;
          *) die "$1" "unknown field $field" ;;
        esac
      done
      # The same doc's `experimental` honours `cacheTtl` alone, `5m` or `1h`.
      experimental=$(yq -o=json -I=0 '.experimental // {}' <<<"$fm")
      case "$experimental" in
        '{}' | '{"cacheTtl":"5m"}' | '{"cacheTtl":"1h"}') ;;
        *) die "$1" "experimental is not one cacheTtl of 5m or 1h: $experimental" ;;
      esac
    }
    # Each fixture breaks one rule, so check_agent must reject it for that rule.
    rejects_agent() {
      if error=$(check_agent "$1" "$2" 2>&1); then
        echo "check_agent accepted the fixture $1" >&2
        exit 1
      fi
      case "$error" in
        *"$3"*) ;;
        *) echo "check_agent rejected the fixture $1 for another reason: $error" >&2; exit 1 ;;
      esac
    }
    rejects_agent unknown-key ${./fixtures/unknown-key.md} "unknown field maxTurn"
    rejects_agent cache-ttl-2h ${./fixtures/cache-ttl-2h.md} "experimental is not one cacheTtl"
    ${lib.concatStrings (
      lib.mapAttrsToList (name: source: ''
        check_agent ${name} ${source}
        check_agent ${name} ${factoryAgentSources.${name}}
        if grep -q '^# Software factory$' ${source}; then
          die ${name} "the factory section reached another host"
        fi
        grep -q '^# Software factory$' ${factoryAgentSources.${name}} ||
          die ${name} "no factory section in the factory's render"
      '') agentSources
    )}

    # The base profile's hooks reach every flavor: one adapter entry per event,
    # matched on the hooks' tools, every tool after one (the context guard),
    # all running one manifest, and no hook beside them but the lead's
    # sleeper. The secret guard runs where a secret file is exported, which
    # its Read deny rules mark.
    all='.hooks | to_entries[] | .key as $event | .value[]'
    wakes="$all | select(any(.hooks[]; .asyncRewake))"
    entries="$all | select(any(.hooks[]; .asyncRewake) | not)"
    check_hooks() {
      # The sleeper: its own entry on each of the lead's turn ends, killed
      # only after its sleep.
      [ "$(jq -c --argjson sleep ${toString wakeSleep} "[$wakes | {event: \$event, matcher, hooks: (.hooks | map({type, wake: (.command | test(\"/bin/claude-wake$\")), asyncRewake, outlives: (.timeout > \$sleep)}))}]" "$2")" = \
        '[{"event":"Stop","matcher":null,"hooks":[{"type":"command","wake":true,"asyncRewake":true,"outlives":true}]},{"event":"StopFailure","matcher":null,"hooks":[{"type":"command","wake":true,"asyncRewake":true,"outlives":true}]}]' ] ||
        { echo "$1 settings: the sleeper's entries differ" >&2; exit 1; }
      [ "$(jq -c "[$entries | {event: \$event, matcher}]" "$2")" = \
        '[{"event":"PostToolUse","matcher":null},{"event":"PreToolUse","matcher":"Agent|Bash|Edit|Read|Skill|SubagentHandback|Write"},{"event":"SessionEnd","matcher":null},{"event":"SessionStart","matcher":"startup|resume|compact|clear"},{"event":"Stop","matcher":null},{"event":"StopFailure","matcher":null},{"event":"SubagentStart","matcher":null},{"event":"SubagentStop","matcher":null},{"event":"UserPromptExpansion","matcher":null}]' ] ||
        { echo "$1 settings: the hook entries differ" >&2; exit 1; }
      commands=$(jq -r "[$entries | .hooks[].command] | unique | .[]" "$2")
      case "$commands" in
        */bin/agent-hook-claude\ *\ *) ;;
        *) echo "$1 settings: a hook other than the adapter" >&2; exit 1 ;;
      esac
      [ "$(wc -l <<<"$commands")" = 1 ] ||
        { echo "$1 settings: more than one hook command" >&2; exit 1; }
      secret=
      if jq -e '.permissions.deny // [] | any(contains("/run/secrets/"))' "$2" >/dev/null; then
        secret='"secret-guard",'
      fi
      [ "$(jq -c 'map_values(map(.name))' "$(cut -d' ' -f3 <<<"$commands")")" = \
        '{"afterTool":["context-guard","state-bind","state-context","state-stop-call"],"agentError":["state-stop-error"],"agentStart":["state-begin-agent"],"agentStop":["state-stop"],"beforeTool":["state-begin-skill","state-handback","state-route","state-spawn",'"$secret"'"read-guard","wait-guard"],"promptExpansion":["state-begin-prompt"],"sessionEnded":["state-session-end"],"sessionStart":["state-resume"]}' ] ||
        { echo "$1 settings: the hooks differ" >&2; exit 1; }
      # Every question is text: no flavor may call the picker.
      jq -e '.permissions.deny | index("AskUserQuestion")' "$2" >/dev/null ||
        { echo "$1 settings: AskUserQuestion is not denied" >&2; exit 1; }
      # Fork mode stays off, so a subagent can spawn in the foreground.
      jq -e '.env.CLAUDE_CODE_FORK_SUBAGENT == "0"' "$2" >/dev/null ||
        { echo "$1 settings: fork mode is not off" >&2; exit 1; }
    }
    ${lib.concatStrings (
      lib.mapAttrsToList (name: file: ''
        check_hooks ${name} ${file}
      '') flavorSettings
    )}
    # The factory runs under Remote Control: its bridge's MCP tools are denied.
    jq -e '.permissions.deny | index("mcp__claude-code-remote__*")' ${flavorSettings.claude-factory} >/dev/null ||
      { echo "claude-factory settings: claude-code-remote is not denied" >&2; exit 1; }
    ${lib.concatStrings (
      lib.mapAttrsToList (name: file: ''
        grep -q '^# Engineering$' ${file} ||
          { echo "${name} instructions: no engineering topic" >&2; exit 1; }
      '') flavorInstructions
    )}

    # Given synthetic byte sizes against token ceilings, each way to break the
    # budget must fail and name the row on stderr, which reaches the build log.
    # 40 bytes is 10 tokens, 41 rounds up to 11.
    echo '{"a": 10, "b": 10}' >ceilings.json
    rejects() {
      printf '%s' "$1" >bad-sizes
      if budget-compare bad-sizes ceilings.json >/dev/null 2>err; then
        echo "budget-compare accepted: $1" >&2
        exit 1
      fi
      [ "$(cat err)" = "$2" ] ||
        { echo "budget-compare on $1 wrote to stderr: $(cat err)" >&2; exit 1; }
    }
    rejects $'a x 41\nb x 40\n' 'OVER a x 11 > 10'
    rejects $'a x 40\nb x 40\nc x 1\n' 'OVER c x 1 > none'
    rejects $'a x 40\n' 'b: a ceiling nothing measures'
    printf 'a x 40\nb x 40\n' >good-sizes
    budget-compare good-sizes ceilings.json >/dev/null 2>err
    [ ! -s err ] || { echo "budget-compare passed with stderr: $(cat err)" >&2; exit 1; }

    budget-compare ${allSizes} ${allCeilings} >"$out"
  ''
