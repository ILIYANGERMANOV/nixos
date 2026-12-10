# OpenCode 1.19.5's tools by their vendor-free name (programs/agents/hooks'
# vocabulary.json, every name but `other`): the one table a role's
# `permission`, the AGENTS.md glossary and the hook adapter read.
#
#   tools      - the tool ids a hook sees
#   permission - the V1 permission keys a role with that capability is
#                allowed. write and edit share `edit`. glob and grep search
#                what `read` reads, so a role that may read may search.
#   spawner    - delegate's alone: the plugin's tool that starts the
#                kernel's ready list (plugin/kategory.js). One name for its
#                key, its permission and the STATE_SPAWNER the kernel reads.
#                Not among `tools`: its own call spawns nothing a hook should
#                see; its children's task envelopes do.
#
# null: OpenCode has no such tool. A subagent's last reply is its hand-back,
# and no agent can stop another.
let
  spawner = "spawn_agents";
in
{
  shell = {
    tools = [ "bash" ];
    permission = [ "bash" ];
  };
  read = {
    tools = [ "read" ];
    permission = [
      "read"
      "glob"
      "grep"
    ];
  };
  # apply_patch replaces edit and write on gpt- models.
  edit = {
    tools = [
      "edit"
      "apply_patch"
    ];
    permission = [ "edit" ];
  };
  write = {
    tools = [ "write" ];
    permission = [ "edit" ];
  };
  web = {
    tools = [
      "webfetch"
      "websearch"
    ];
    permission = [
      "webfetch"
      "websearch"
    ];
  };
  delegate = {
    tools = [ "task" ];
    permission = [
      "task"
      spawner
    ];
    inherit spawner;
  };
  skill = {
    tools = [ "skill" ];
    permission = [ "skill" ];
  };
  handback = null;
  stopAgent = null;
}
