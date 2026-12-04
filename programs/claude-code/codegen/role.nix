# Renders the agent-agnostic subagent records as the `<name>.md` files Claude Code
# reads from ~/.claude/agents. Everything Claude-specific about a role is here.
#
# Only documented fields, and every one is checked in config-check.nix: Claude
# Code ignores what it does not know.
#
# `operations` is not written: Claude Code has no per-agent list of what it may
# call. Spawning is the `delegate` tools, which come from a `spawn:` operation;
# asking, awaiting and notifying are the role's prose.
{
  pkgs,
  lib,
  renderRole,
}:

let
  # Named, because a role must never inherit every tool: that brings each MCP
  # server. Tools deferred behind ToolSearch, such as WebFetch, are dropped by a
  # `tools` list unless listed. Never deny ToolSearch: that inlines them all.
  # A role that may edit may also write.
  tools = {
    inherit (claudeTools)
      read
      shell
      web
      delegate
      skill
      ;
    edit = claudeTools.edit ++ claudeTools.write;
  };
  claudeTools = import ./tools.nix;

  models = {
    small = "haiku";
    medium = "sonnet";
    large = "opus";
  };

  # An attrset, so a cache with no entry aborts evaluation.
  caches = {
    default = [ ];
    long = [ "experimental: { cacheTtl: 1h }" ];
  };

  render =
    instructions: agent:
    let
      header = [
        "name: ${agent.name}"
        "description: ${builtins.toJSON agent.description}"
        "tools: ${
          lib.concatStringsSep ", " (lib.concatMap (capability: tools.${capability}) agent.capabilities)
        }"
        "omitClaudeMd: true"
      ]
      ++ lib.optional (agent.effort != null) "effort: ${agent.effort}"
      ++ lib.optional (agent.tier != null) "model: ${models.${agent.tier}}"
      ++ caches.${agent.cache}
      ++ lib.optionals (agent.skills != [ ]) ([ "skills:" ] ++ map (skill: "  - ${skill}") agent.skills);
    in
    pkgs.concatText "${agent.name}.md" (
      [
        (pkgs.writeText "${agent.name}-header" ''
          ---
          ${lib.concatStringsSep "\n" header}
          ---

        '')
      ]
      ++ renderRole instructions agent.instructions
    );
in
# The roles' files, by name, each given `instructions`' forAll and forRole on top
# of its own.
agents: instructions: lib.mapAttrs (_: render instructions) agents
