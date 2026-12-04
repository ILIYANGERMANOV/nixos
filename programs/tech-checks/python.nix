# Every .py in the repository against the root pyproject.toml.
{
  pkgs,
  claude,
  opencode,
  guards,
  state,
}:
let
  inherit (pkgs) lib;

  # A path literal, not the flake's `self`: fileset refuses a store path string.
  root = ../..;

  mutation = import ../mutation { inherit pkgs; };
  tools = import ./tools.nix { inherit pkgs; };

  pythonSource = lib.fileset.toSource {
    inherit root;
    fileset = lib.fileset.unions [
      (root + "/pyproject.toml")
      # test_cache_check.py runs the real denylist.
      (root + "/just/cache-check/expensive-builds.deny")
      # By name, not by path: a path into another program breaks Deslop's
      # programs-are-isolated. test_statusline.py holds the statusline to what
      # the old scripts printed.
      (lib.fileset.fileFilter (
        file:
        file.hasExt "py"
        || builtins.elem file.name [
          "statusline-corpus.json"
          # test_agent_hook.py holds the enums to the vocabulary Nix reads.
          "vocabulary.json"
          # test_guards.py shapes Claude's payloads as the contract recorded them.
          "snapshot.json"
          # test_live.py checks one recorded live probe run.
          "live-run.json"
          # test_claude.py reads two recorded dry-run results.
          "run-success.jsonl"
          "run-max-turns.jsonl"
          # test_first.py replays an answer through a fake Claude.
          "run-answer.jsonl"
          # test_flow.py puts the dry run's fake GitHub in its sandboxes.
          "gh.sh"
        ]
      ) root)
    ];
  };
in
{
  # The format half repeats `just format --ci`, so a miss shows in this job too.
  python-lint =
    pkgs.runCommand "python-lint"
      {
        nativeBuildInputs = [ tools.ruff ];
      }
      ''
        cd ${pythonSource}
        ruff check --no-cache .
        ruff format --no-cache --check .
        touch "$out"
      '';

  python-types =
    pkgs.runCommand "python-types"
      {
        nativeBuildInputs = [ tools.basedpyright ];
      }
      ''
        cd ${pythonSource}
        HOME=$TMPDIR basedpyright --pythonpath ${lib.getExe tools.python}
        touch "$out"
      '';

  python-tests = pkgs.runCommand "python-tests" (
    mutation.testEnv state
    // {
      nativeBuildInputs = [
        pkgs.git
        tools.python
      ];
      READ_GUARD = lib.getExe guards.read;
      WAIT_GUARD = lib.getExe guards.wait;
      SECRET_GUARD = lib.getExe guards.secret;
      CONTEXT_GUARD = lib.getExe guards.context;
      READ_GUARD_SOURCE = guards.sources.read;
      WAIT_GUARD_SOURCE = guards.sources.wait;
      AGENT_HOOK_CLAUDE = lib.getExe claude.hookAdapter.bin;
      # Each flavor's settings.json by name, as installed: test_guards.py runs
      # the hook commands they hold, as Claude Code does.
      CLAUDE_SETTINGS = builtins.toJSON (
        lib.listToAttrs (
          map (flavor: lib.nameValuePair flavor.name "${flavor.settingsFile}") (
            claude.packages ++ [ claude.factory.wrapper ]
          )
        )
      );
      AGENT_HOOK_CLAUDE_TOOLS = claude.hookAdapter.toolsFile;
      AGENT_HOOK_OPENCODE = lib.getExe opencode.hookAdapter.bin;
      AGENT_HOOK_OPENCODE_TOOLS = opencode.hookAdapter.toolsFile;
      # The opencode-kategory profile's hooks: test_guards.py runs the
      # real kernel and guards through them.
      AGENT_HOOK_OPENCODE_MANIFEST = opencode.hookAdapter.manifest;
      STATUSLINE = lib.getExe claude.statusline;
      # test_advice.py parses every advice golden's line 1: the kernel is the
      # trusted renderer.
      DRYRUN_GOLDENS = state.goldens;
      # test_first.py runs mode `first` on the branch's kernel and rendered
      # text, through a fake Claude.
      DRYRUN_STATE_BIN = "${state}/bin";
      DRYRUN_FILES = claude.kategory.files;
      PYTHON_SOURCE = pythonSource;
    }
  ) (builtins.readFile ./python-tests.sh);
}
