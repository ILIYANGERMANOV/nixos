# The guards: hook programs on the neutral contract (agent_hook.py) that stop
# an agent's accidents before they cost context or leak a secret. Each is a
# Python script in its folder, its rules and hint in its docstring, its
# scenarios in its test. hooks.nix declares them, a hook module the base
# profile lists.
#
# A guard that reads a command's structure gets bash_commands.py, with the
# shfmt it runs substituted as a store path: `replaceVars` fails the build on
# one left over, and the path brings shfmt into the closure.
#
# The limits in limits.nix reach the scripts the same way, as `@name@`
# placeholders inside a Python string, so the source still parses.
{
  pkgs,
  # agent_hook.py as a Python library: the contract every guard reads and prints.
  agentHook,
}:

let
  inherit (pkgs) lib;

  limits = import ./limits.nix;

  # A script with each `@name@` of `values` replaced. A placeholder the file
  # lacks throws, so a value cannot stop reaching its guard unnoticed.
  substitute =
    file: values:
    let
      text = builtins.readFile file;
      names = lib.attrNames values;
      placeholder = name: "@${name}@";
      missing = lib.filter (name: !lib.hasInfix (placeholder name) text) names;
    in
    if missing == [ ] then
      builtins.replaceStrings (map placeholder names) (map (name: toString values.${name}) names) text
    else
      throw "guards: ${toString file} lacks ${lib.concatMapStringsSep ", " placeholder missing}";

  bashCommands = pkgs.python3Packages.toPythonModule (
    pkgs.runCommand "bash-commands" { } ''
      site=$out/${pkgs.python3.sitePackages}
      install -Dm644 ${
        pkgs.replaceVars ./shared/bash_commands.py { shfmt = lib.getExe pkgs.shfmt; }
      } $site/bash_commands.py
      # A guard pays for compiling on every tool call, and the store cannot hold
      # a cache written at run time. Unchecked: a store path never changes.
      ${pkgs.python3.interpreter} -m compileall -q --invalidation-mode unchecked-hash $site
    ''
  );

  # flake8 off: `python-lint` and `python-types` are the Python gate.
  guard =
    name:
    {
      script,
      parsesCommands ? false,
    }:
    pkgs.writers.writePython3Bin name {
      doCheck = false;
      libraries = [ agentHook ] ++ lib.optional parsesCommands bashCommands;
    } script;

  scripts = {
    read = substitute ./read-guard/read-guard.py {
      git = lib.getExe pkgs.git;
      inherit (limits) readBytes;
    };
    wait = substitute ./wait-guard/wait-guard.py {
      inherit (limits) checkHandbackTokens longCheckMinutes;
    };
  };
in
{
  read = guard "read-guard" {
    parsesCommands = true;
    script = scripts.read;
  };
  wait = guard "wait-guard" {
    parsesCommands = true;
    script = scripts.wait;
  };
  secret = guard "secret-guard" { script = builtins.readFile ./secret-guard/secret-guard.py; };
  # Its default limits, hooks/context.json, which the kernel's wrapper names too.
  context = guard "context-guard" {
    script = substitute ./context-guard/context-guard.py {
      inherit (limits) longCheckMinutes;
      context = "${../context.json}";
    };
  };

  # The command-parsing guards' scripts with their values in, for a test that
  # runs one on another shfmt.
  sources = lib.mapAttrs (name: text: pkgs.writeText "${name}-guard.py" text) scripts;

  # For the prose checks that name a limit.
  inherit limits;

  # The hook module declaring them, for a profile's `hooks`.
  hooks = ./hooks.nix;
}
