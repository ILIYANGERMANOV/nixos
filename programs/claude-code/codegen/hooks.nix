# A folded profile's hooks as Claude Code settings: one entry per Claude event
# an event that has hooks covers, each running the adapter (hooks/adapter),
# which hands the event to the frontend's dispatcher. Claude never sees the hooks themselves, so their order
# and the threading of rewritten input are the frontend's, not Claude's
# parallel run. Appended to what the flavor sets, as withSecretFileGuard is,
# so a flavor's own hooks stay. Values only, no files.
{
  lib,
  # How a session can start, from the vocabulary. Claude's SessionStart sources
  # carry the same names.
  sources,
}:

let
  tools = import ./tools.nix;

  claudeTools = lib.concatMap (
    tool: tools.${tool} or (throw "claude-code: the hook tool ${tool} has no Claude tool")
  );
  # A hook with no tools sees every Claude tool, an MCP tool or Grep too, which
  # the adapter hands it as `other`: no matcher. Otherwise the tools' union.
  toolMatcher =
    hooks:
    if lib.any (hook: hook.tools == null) hooks then
      null
    else
      lib.concatStringsSep "|" (
        lib.unique (lib.sort lib.lessThan (lib.concatMap (hook: claudeTools hook.tools) hooks))
      );

  # Each vendor-free event as the Claude events it covers: one, but for an
  # agent stopping, which Claude splits into a subagent's and the lead's.
  events = {
    sessionStart = [
      {
        name = "SessionStart";
        matcher = _: lib.concatStringsSep "|" sources;
      }
    ];
    beforeTool = [
      {
        name = "PreToolUse";
        matcher = toolMatcher;
      }
    ];
    afterTool = [
      {
        name = "PostToolUse";
        matcher = toolMatcher;
      }
    ];
    # None takes a matcher the hooks need: every subagent starts and stops,
    # every typed command expands, and Stop takes no matcher at all.
    agentStart = [ (unmatched "SubagentStart") ];
    promptExpansion = [ (unmatched "UserPromptExpansion") ];
    agentStop = [
      (unmatched "SubagentStop")
      (unmatched "Stop")
    ];
    # Every error ends its agent, a subagent's too, which gets no SubagentStop.
    agentError = [ (unmatched "StopFailure") ];
    # Claude gives a SessionEnd hook 1.5 s by default; the run store's write
    # needs more on a busy box. Claude ignores its output and never waits on it.
    sessionEnded = [ (unmatched "SessionEnd" // { timeout = 5; }) ];
  };
  unmatched = name: {
    inherit name;
    matcher = _: null;
  };

  # `hook` is the adapter's settings entry, `hooks` event -> [hook], as
  # agents.fold leaves them.
  withHooks =
    hook: hooks: settings:
    let
      used = lib.filterAttrs (_: declared: declared != [ ]) hooks;
      entries =
        event: declared:
        map (
          claude:
          lib.nameValuePair claude.name (
            settings.hooks.${claude.name} or [ ]
            ++ [
              (lib.filterAttrs (_: value: value != null) {
                matcher = claude.matcher declared;
                # A Claude event's own timeout in seconds, where its default is too short.
                hooks = [ (hook // lib.optionalAttrs (claude ? timeout) { inherit (claude) timeout; }) ];
              })
            ]
          )
        ) (events.${event} or (throw "claude-code: the hook event ${event} has no Claude event"));
    in
    if used == { } then
      settings
    else
      lib.recursiveUpdate settings {
        hooks = lib.listToAttrs (lib.concatLists (lib.mapAttrsToList entries used));
      };

  # The lead's sleeper (wake/), on Claude's own entry: asyncRewake is Claude's,
  # so the vendor-free adapter cannot carry it, and an entry of its own keeps
  # the adapter's sync. Both of the lead's turn ends arm it; Stop takes no
  # matcher and StopFailure needs none. `wake` is its command and timeout.
  withWake =
    wake: settings:
    lib.recursiveUpdate settings {
      hooks = lib.genAttrs [ "Stop" "StopFailure" ] (
        event:
        settings.hooks.${event} or [ ]
        ++ [
          {
            hooks = [
              {
                type = "command";
                inherit (wake) command timeout;
                asyncRewake = true;
              }
            ];
          }
        ]
      );
    };
in
{
  inherit tools withHooks withWake;
}
