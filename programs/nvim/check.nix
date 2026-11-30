# Build-time tests for the Neovim config, wired into `nix flake check` (and
# therefore `just check` in CI) as the `checks.nvim-*`. Returns an attrset so
# they all share the one real editor derivation rather than building it again.
#
# What prompts a check here: a config that Nix is perfectly happy with but
# that is wrong at runtime. Two shapes of that have bitten this config.
#
# TypeScript 7 removed lib/tsserver.js, so the server that had been serving
# every project could no longer start - the failure only appeared as a Lua
# error in a buffer.
#
# And `plugins.snacks.settings` and `plugins.fff.settings` are freeform in
# nixvim: no `settingsOptions` for the keys this config actually sets, so a
# misspelled one is dropped silently and the plugin runs on its defaults with
# nothing to show that it happened.
#
# And a picker key that does the wrong thing only shows up when the keys are
# actually pressed, so `checks.nvim-search` presses them.
#
# Only `checks.nvim-python` and `checks.nvim-elixir` start a language server:
# basedpyright, because what it asserts (the client capabilities sent at
# initialize) exists only on an attached client, and Expert, whose cross-app
# answers are the point of it. Elsewhere nothing is `:edit`ed, no filetype is
# set, and the `root_dir` hooks are called directly on named buffers. That
# keeps them hermetic and fast, and is also their limit - the TypeScript one
# proves which server claims a root, not that the server then starts.
{
  pkgs,
  inputs,
  root,
  # Expert, as adapters/elixir.nix picks it. Passed in: a program never
  # imports an adapter.
  expert,
}:

let
  inherit (pkgs) lib;
  inherit (pkgs.stdenv.hostPlatform) system;

  kotlinLsp = (import "${root}/programs/kotlin" { inherit pkgs; }).lsp;

  # Expert comes from nixpkgs-unstable, which has no x86_64-darwin: 26.11
  # dropped the platform and throws on any package it is asked for there, so
  # `tryEval` turns that throw into the same "not available" answer.
  expertBuilds = (builtins.tryEval (lib.meta.availableOn pkgs.stdenv.hostPlatform expert)).value;

  nvim = inputs.nixvim.legacyPackages.${system}.makeNixvimWithModule {
    inherit pkgs;
    module = import "${root}/programs/nvim";
    extraSpecialArgs = { inherit root; };
  };

  # Runs `body` in a real headless Neovim and fails the build on any
  # assertion it recorded.
  #
  # A Lua error inside `-c luafile` aborts the chunk but leaves Neovim's exit
  # code at 0, so no check here can rely on that alone: `finish()` writes a
  # sentinel as its last act and the builder fails when it is missing.
  # Reaching it is the only proof the assertions all ran.
  #
  # `body` must call `finish()` exactly once. That is what lets a check drive
  # the editor with real keystrokes: feedkeys only run once the script has
  # returned to the event loop, so a body that needs them schedules its
  # assertions and calls `finish()` from the last step, rather than running
  # top to bottom and being quit before anything happened. A body that never
  # finishes is failed by the timeout instead of hanging the build.
  mkCheck =
    {
      name,
      body,
      fixtures ? "",
      timeoutSeconds ? 30,
    }:
    let
      script = pkgs.writeText "nvim-${name}-assertions.lua" ''
        local failures = {}

        local function expect(what, actual, wanted)
          if not vim.deep_equal(actual, wanted) then
            table.insert(failures, string.format("%s: expected %s, got %s", what, vim.inspect(wanted), vim.inspect(actual)))
          end
        end

        local finished = false

        local function finish()
          if finished then
            return
          end
          finished = true

          -- Then: nothing raised an error along the way. This catches a broken
          -- Lua chunk, not a server that fails to start.
          local messages = vim.api.nvim_exec2("messages", { output = true }).output
          if messages:match("E%d+:") or messages:lower():match("error") then
            table.insert(failures, "messages: " .. messages)
          end

          if #failures > 0 then
            io.stderr:write("nvim-${name}: " .. #failures .. " assertion(s) failed\n")
            for _, failure in ipairs(failures) do
              io.stderr:write("  - " .. failure .. "\n")
            end
            vim.cmd("cquit 1")
          end

          vim.fn.writefile({ "ok" }, vim.env.NVIM_CHECK_SENTINEL)
          io.stdout:write("nvim-${name}: OK\n")
          vim.cmd("qa!")
        end

        vim.defer_fn(function()
          table.insert(failures, "timed out: the check never called finish()")
          finish()
        end, ${toString (timeoutSeconds * 1000)})

        ${body}
      '';
    in
    pkgs.runCommand "nvim-${name}-check" { nativeBuildInputs = [ nvim ]; } ''
      export HOME="$TMPDIR/home"
      mkdir -p "$HOME"
      cd "$TMPDIR"

      ${fixtures}

      export NVIM_CHECK_SENTINEL="$TMPDIR/passed"
      nvim --headless -c 'luafile ${script}'

      if [ ! -f "$NVIM_CHECK_SENTINEL" ]; then
        echo "nvim-${name}: the assertions did not run to completion" >&2
        exit 1
      fi

      touch $out
    '';
in
{
  typescript = mkCheck {
    name = "typescript";

    fixtures = ''
      # A classic root: the era probe looks for exactly this file, and nothing
      # reads its contents.
      mkdir -p classic/node_modules/typescript/lib
      touch classic/pnpm-lock.yaml classic/node_modules/typescript/lib/tsserver.js
      touch classic/a.ts

      # A native root: TypeScript 7 ships no tsserver.js, only the tsc binary.
      mkdir -p native/node_modules/.bin
      touch native/pnpm-lock.yaml
      printf '#!/bin/sh\nexit 0\n' > native/node_modules/.bin/tsc
      chmod +x native/node_modules/.bin/tsc
      touch native/a.ts

      # Belongs to no project: no lockfile and no .git above it.
      touch loose.ts
    '';

    body = ''
      local servers = { "vtsls", "tsc" }

      -- What each server claims for one file: its root, or nil where it
      -- declines. Both are asked about the same buffer, which is the situation
      -- being tested.
      --
      -- The buffer is unlisted but NOT scratch: `vim.fs.root` returns nil for
      -- any buffer whose buftype is not "", so a scratch buffer would make every
      -- root_dir fall through to its cwd fallback and the whole check pass
      -- vacuously. Nothing is `:edit`ed and no filetype is set, so no language
      -- server attaches inside the sandbox.
      local function claimedRoots(file)
        local bufnr = vim.api.nvim_create_buf(false, false)
        vim.api.nvim_buf_set_name(bufnr, file)

        local claimed = {}
        for _, server in ipairs(servers) do
          vim.lsp.config[server].root_dir(bufnr, function(dir)
            claimed[server] = dir
          end)
        end

        return claimed
      end

      -- Given: one project root per era, plus a file belonging to neither.
      local cwd = vim.fn.getcwd()
      local classic = cwd .. "/classic"
      local native = cwd .. "/native"

      local routing = {
        { file = classic .. "/a.ts", server = "vtsls", root = classic },
        { file = native .. "/a.ts", server = "tsc", root = native },
        -- No lockfile and no .git anywhere above it: the era probe falls back to
        -- the working directory, finds no classic service, and the native server
        -- takes it. This is the loose-scratch-file path.
        { file = cwd .. "/loose.ts", server = "tsc", root = cwd },
      }

      -- Then: the expected server claims the root and the other one declines.
      -- Asserting both directions is the point - two servers claiming the same
      -- root means duplicate diagnostics and duplicate completions.
      for _, case in ipairs(routing) do
        local claimed = claimedRoots(case.file)
        for _, server in ipairs(servers) do
          local wanted = (server == case.server) and case.root or nil
          expect(string.format("%s claims %s", server, case.file), claimed[server], wanted)
        end
      end

      -- Then: the native server prefers the project's own tsc, and falls back to
      -- the one on PATH for a root that has none.
      local binaries = {
        { root = native, wanted = native .. "/node_modules/.bin/tsc" },
        { root = classic, wanted = "tsc" },
      }

      for _, case in ipairs(binaries) do
        expect("tsc binary for " .. case.root, _G.TsNativeBinary(case.root), case.wanted)
      end

      finish()
    '';
  };

  search = mkCheck {
    name = "search";

    # One file with "target N" on every 10th line, so there are several
    # matches to move between and each one's line number is known.
    fixtures = ''
      for i in $(seq 1 120); do
        if [ $((i % 10)) -eq 0 ]; then echo "target $((i / 10))"; else echo "filler line $i"; fi
      done > fixture.txt
    '';

    body = ''
      local config = require("snacks.picker.config")

      -- Then: telescope still owns `vim.ui.select`, and therefore every
      -- code-action dialog. snacks defaults this to `true`, so a misspelled
      -- key in the freeform `settings.picker` would silently hand it over.
      expect("ui_select", config.get({}).ui_select, false)

      -- Then: live searches stop at 1000 matches rather than upstream's
      -- 10000, which is what made live grep lag. `lines` is not live, so it
      -- is unaffected by construction.
      expect("limit_live", config.get({}).limit_live, 1000)

      -- Then: everything else about the grep sources is stock. These are not
      -- set anywhere; asserting them means a plugin bump that changes one
      -- fails the build instead of silently changing the DX.
      local stock = {
        { source = "grep", key = "live", want = true },
        { source = "git_grep", key = "live", want = true },
        { source = "grep_word", key = "live", want = false },
        { source = "grep", key = "hidden", want = nil },
        { source = "git_grep", key = "untracked", want = false },
      }
      for _, case in ipairs(stock) do
        expect(
          string.format("%s.%s (stock)", case.source, case.key),
          config.get({ source = case.source })[case.key],
          case.want
        )
      end

      -- `lines` keeps its own preview-in-the-editor-window layout.
      local lines_layout = config.get({ source = "lines" }).layout
      expect("lines.layout.preset", lines_layout.preset, "ivy")
      expect("lines.layout.preview", lines_layout.preview, "main")

      -- Then: every content-search key dispatches to its snacks source. The
      -- leader is a space, so that is what the stored lhs looks like.
      local keymaps = {
        { key = " fd", mode = "n", want = "Snacks.picker.grep()" },
        { key = " fg", mode = "n", want = "Snacks.picker.git_grep()" },
        { key = " fw", mode = "n", want = "Snacks.picker.grep_word()" },
        { key = " fw", mode = "x", want = "Snacks.picker.grep_word()" },
        { key = " ss", mode = "n", want = "Snacks.picker.lines()" },
        { key = " fl", mode = "n", want = "Snacks.picker.resume()" },
      }
      for _, case in ipairs(keymaps) do
        local rhs = (vim.fn.maparg(case.key, case.mode, false, true) or {}).rhs or ""
        expect(
          string.format("%q (%s) dispatches to %s", case.key, case.mode, case.want),
          rhs:find(case.want, 1, true) ~= nil,
          true
        )
      end

      -- Then: enabling the picker did not drag the rest of the snacks suite
      -- in with it.
      expect("picker enabled", Snacks.config.picker.enabled, true)
      for _, snack in ipairs({ "dashboard", "explorer", "notifier", "input", "scroll" }) do
        expect(snack .. " enabled", (Snacks.config[snack] or {}).enabled, nil)
      end

      -- The bug this guards: in stock snacks <Tab> is `select_and_next`, so
      -- tabbing down to the 5th match of <leader>ss selected matches 1-4 on
      -- the way and <CR> jumped to the FIRST of them. Driven with real
      -- keystrokes through the real keymap, because a config assertion alone
      -- would not show that the jump lands on the right line.
      --
      -- Each scenario: open fixture.txt at line 1, run its keys with a pause
      -- between each so the picker can open and match, then assert.
      local function feed(keys)
        vim.api.nvim_feedkeys(vim.keycode(keys), "mt", false)
      end

      local function scenario(keys, assert_fn, done)
        vim.cmd("silent! %bwipeout!")
        vim.cmd("edit fixture.txt")
        vim.api.nvim_win_set_cursor(0, { 1, 0 })
        vim.fn.setqflist({})

        local i = 0
        local function step()
          i = i + 1
          if keys[i] then
            feed(keys[i])
            vim.defer_fn(step, 250)
          else
            vim.defer_fn(function()
              assert_fn()
              done()
            end, 400)
          end
        end
        step()
      end

      local function cursor_line()
        return vim.api.nvim_win_get_cursor(0)[1]
      end

      -- Given the matches on lines 10, 20, 30, 40, 50, ...
      local open = { " ss", "target" }
      local scenarios = {
        -- When <Tab> moves four times and <CR> confirms,
        -- Then the cursor is on the 5th match, not the 1st.
        {
          keys = vim.list_extend(vim.deepcopy(open), { "<Tab>", "<Tab>", "<Tab>", "<Tab>", "<CR>" }),
          check = function() expect("<Tab> x4 then <CR> lands on", cursor_line(), 50) end,
        },
        -- When <S-Tab> walks back up from there,
        -- Then it moves too, rather than deselecting.
        {
          keys = vim.list_extend(vim.deepcopy(open), { "<Tab>", "<Tab>", "<Tab>", "<S-Tab>", "<CR>" }),
          check = function() expect("<Tab> x3, <S-Tab>, <CR> lands on", cursor_line(), 30) end,
        },
        -- When <C-Space> selects two matches and <C-q> sends them,
        -- Then selection still works on its new key and reaches the quickfix list.
        {
          keys = vim.list_extend(vim.deepcopy(open), { "<C-Space>", "<C-Space>", "<C-q>" }),
          check = function()
            local lines = vim.tbl_map(function(e) return e.lnum end, vim.fn.getqflist())
            expect("<C-Space> x2 then <C-q> quickfix lines", lines, { 10, 20 })
          end,
        },
      }

      local function run(n)
        local s = scenarios[n]
        if not s then
          return finish()
        end
        scenario(s.keys, s.check, function() run(n + 1) end)
      end

      -- Start once startup has settled, so <leader>ss is mapped and snacks is up.
      vim.defer_fn(function() run(1) end, 200)
    '';
  };

  # basedpyright and ruff run nixpkgs binaries under the names lspconfig picks,
  # and their overlap (hover, organize imports) is split by settings no build
  # step reads, so a rename or a dropped key only shows once a .py is open.
  python = mkCheck {
    name = "python";

    fixtures = ''
      export PATH="${lib.getBin pkgs.basedpyright}/bin:${lib.getBin pkgs.ruff}/bin:$PATH"
      # A Python project that also has a package.json, so the TypeScript runner
      # would claim it if the Python one did not come first.
      mkdir -p mixed-project/tests
      touch mixed-project/pyproject.toml mixed-project/package.json mixed-project/tests/test_app.py
    '';

    body = ''
      -- Then: both servers are on, run binaries that exist, and serve Python.
      local basedpyright = vim.lsp.config.basedpyright
      expect("basedpyright enabled", vim.lsp.is_enabled("basedpyright"), true)
      expect("basedpyright cmd", basedpyright.cmd, { "basedpyright-langserver", "--stdio" })
      expect("basedpyright binary on PATH", vim.fn.executable(basedpyright.cmd[1]), 1)
      expect("basedpyright filetypes", basedpyright.filetypes, { "python" })

      local ruff = vim.lsp.config.ruff
      expect("ruff enabled", vim.lsp.is_enabled("ruff"), true)
      expect("ruff cmd", ruff.cmd, { "ruff", "server" })
      expect("ruff binary on PATH", vim.fn.executable(ruff.cmd[1]), 1)
      expect("ruff filetypes", ruff.filetypes, { "python" })

      -- Then: ruff alone organizes imports, and basedpyright alone hovers.
      expect(
        "basedpyright organize imports off",
        vim.tbl_get(basedpyright, "settings", "basedpyright", "disableOrganizeImports"),
        true
      )
      local client = { server_capabilities = { hoverProvider = true } }
      ruff.on_attach(client, 0)
      expect("ruff hover off", client.server_capabilities.hoverProvider, false)

      -- Then: ruff sorts imports, then formats; treesitter has the grammar.
      expect(
        "python formatters",
        require("conform").formatters_by_ft.python,
        { "ruff_organize_imports", "ruff_format" }
      )
      expect("python treesitter grammar", vim.treesitter.language.add("python"), true)

      -- Given: a test file open in a project root that has a package.json too.
      -- When: <leader>tt's runner is asked to test.
      -- Then: it runs pytest on that file, relative to the root, in the test
      -- terminal.
      local ran = {}
      require("toggleterm").exec = function(cmd, term)
        table.insert(ran, { cmd, term })
      end
      vim.cmd.cd("mixed-project")
      local buffer = vim.api.nvim_create_buf(true, false)
      vim.api.nvim_buf_set_name(buffer, vim.fn.getcwd() .. "/tests/test_app.py")
      vim.api.nvim_set_current_buf(buffer)
      _G.SmartRun("test")
      expect("pytest command", ran, { { "pytest 'tests/test_app.py'", 1 } })

      -- Given: the same file opened for real, so basedpyright starts and
      -- attaches. Then: it was told the client takes no work-done progress,
      -- so it sends no `$/progress` for noice to pop up on every edit; it
      -- still got the shared completion capabilities; and edits are
      -- debounced 500 ms by both clients on the buffer, since Neovim uses the
      -- smallest.
      vim.cmd.edit("tests/test_app.py")
      local function attached(name)
        return vim.lsp.get_clients({ bufnr = 0, name = name })[1]
      end
      local both = vim.wait(20000, function()
        local pyright, typos = attached("basedpyright"), attached("typos_lsp")
        return pyright ~= nil and pyright.initialized and typos ~= nil and typos.initialized
      end)
      expect("basedpyright and typos_lsp attached", both, true)
      local pyright = attached("basedpyright") or {}
      expect("basedpyright no work-done progress", vim.tbl_get(pyright, "capabilities", "window", "workDoneProgress"), false)
      expect(
        "basedpyright keeps shared capabilities",
        vim.tbl_get(pyright, "capabilities", "textDocument", "completion", "completionItem", "preselectSupport"),
        true
      )
      expect("basedpyright debounce", vim.tbl_get(pyright, "flags", "debounce_text_changes"), 500)
      expect("typos_lsp debounce", vim.tbl_get(attached("typos_lsp") or {}, "flags", "debounce_text_changes"), 500)

      finish()
    '';
  };
}
# kotlin_lsp runs a binary this repository packages, under the name lspconfig
# picks, so a rename on either side breaks it with no error until a .kt file
# is opened.
// lib.optionalAttrs (lib.meta.availableOn pkgs.stdenv.hostPlatform kotlinLsp) {
  kotlin = mkCheck {
    name = "kotlin";

    fixtures = ''
      export PATH="${lib.getBin kotlinLsp}/bin:$PATH"
      mkdir -p gradle-project
      touch gradle-project/settings.gradle.kts
    '';

    body = ''
      -- Then: the server is on, runs the packaged binary, and serves Kotlin.
      local config = vim.lsp.config.kotlin_lsp
      expect("kotlin_lsp enabled", vim.lsp.is_enabled("kotlin_lsp"), true)
      expect("kotlin_lsp cmd", config.cmd, { "intellij-server", "--stdio" })
      expect("kotlin_lsp binary on PATH", vim.fn.executable(config.cmd[1]), 1)
      expect("kotlin_lsp filetypes", config.filetypes, { "kotlin" })

      -- Then: ktlint formats Kotlin.
      expect("kotlin formatters", require("conform").formatters_by_ft.kotlin, { "ktlint" })

      -- Given: a Gradle project. When: <leader>tt's runner is asked to test.
      -- Then: it runs the project's wrapper, in the test terminal.
      local ran = {}
      require("toggleterm").exec = function(cmd, term)
        table.insert(ran, { cmd, term })
      end
      vim.cmd.cd("gradle-project")
      _G.SmartRun("test")
      expect("gradle test command", ran, { { "./gradlew test", 1 } })

      finish()
    '';
  };
}
# Expert runs under the name lspconfig picks and must claim the umbrella root,
# not the app a file sits in, or nothing resolves across apps. It is also the
# one server here driven to a real answer: its cross-app definitions are the
# reason it replaced ElixirLS.
// lib.optionalAttrs expertBuilds {
  elixir =
    let
      # Each wait below, in seconds. A cold start builds Expert's engine and
      # compiles the fixture: about 20s on an M-series Mac, so `index` is
      # generous. A `request_sync` blocks inside a wait's predicate, so a
      # wait can overrun its own limit by one request.
      wait = {
        index = 150;
        jump = 10;
        references = 30;
        request = 5;
      };
      ms = seconds: toString (seconds * 1000);
    in
    mkCheck {
      name = "elixir";
      # Every inner wait ends before the outer timeout, so a slow run reports
      # the step that failed, never "timed out". The 20s is the margin for
      # the steps between them.
      timeoutSeconds = wait.index + wait.jump + wait.references + 2 * wait.request + 20;

      # Expert looks for the project's `erl` and `elixir` on PATH, as a dev
      # shell puts them there. On Linux elixir's bin has no `erl`, so both
      # come from one BEAM set, which built that elixir with that erlang.
      # Without a UTF-8 locale the VM falls back to latin1 file names.
      fixtures = ''
        export LANG=C.UTF-8
        export PATH="${lib.getBin expert}/bin:${lib.getBin pkgs.beamPackages.elixir}/bin:${lib.getBin pkgs.beamPackages.erlang}/bin:$PATH"
        cp -r ${./fixtures/elixir-umbrella} umbrella
        chmod -R u+w umbrella
      '';

      body = ''
        -- Then: Expert is on, runs the packaged binary, serves Elixir and its
        -- templates, and ElixirLS is gone.
        local config = vim.lsp.config.expert
        local elixir_filetypes = { "elixir", "eelixir", "heex" }
        expect("expert enabled", vim.lsp.is_enabled("expert"), true)
        expect("expert cmd", config.cmd, { "expert", "--stdio" })
        expect("expert binary on PATH", vim.fn.executable(config.cmd[1]), 1)
        for _, filetype in ipairs(elixir_filetypes) do
          expect("expert serves " .. filetype, vim.tbl_contains(config.filetypes, filetype), true)
        end
        expect("elixirls enabled", vim.lsp.is_enabled("elixirls"), false)

        -- Then: mix formats Elixir and its templates.
        local formatters = require("conform").formatters_by_ft
        for _, filetype in ipairs(elixir_filetypes) do
          expect(filetype .. " formatters", formatters[filetype], { "mix" })
        end

        -- Then: each navigation key opens its Telescope LSP picker. The leader
        -- is a space, so that is what the stored lhs looks like.
        local keymaps = {
          { key = " gd", picker = "lsp_definitions" },
          { key = " gr", picker = "lsp_references" },
          { key = " gi", picker = "lsp_implementations" },
          { key = " fs", picker = "lsp_document_symbols" },
          { key = " fS", picker = "lsp_dynamic_workspace_symbols" },
          { key = " gc", picker = "lsp_incoming_calls" },
          { key = " gC", picker = "lsp_outgoing_calls" },
        }
        for _, case in ipairs(keymaps) do
          expect(case.key, vim.fn.maparg(case.key, "n"), "<Cmd>Telescope " .. case.picker .. "<CR>")
        end

        -- Given: a test file in one app of an umbrella. Then: Expert's root is
        -- the umbrella, so every app and its tests are one project. The probe
        -- buffer is never loaded, so it names a file nothing below opens.
        local umbrella = vim.fn.getcwd() .. "/umbrella"
        local probe = vim.api.nvim_create_buf(false, false)
        vim.api.nvim_buf_set_name(probe, umbrella .. "/apps/a/test/a_test.exs")
        local claimed
        config.root_dir(probe, function(dir)
          claimed = dir
        end)
        expect("expert root for an umbrella app", claimed, umbrella)

        -- Given: the umbrella. When: <leader>tt's runner is asked to test.
        -- Then: it runs mix test, in the test terminal.
        local ran = {}
        require("toggleterm").exec = function(cmd, term)
          table.insert(ran, { cmd, term })
        end
        vim.cmd.cd(umbrella)
        _G.SmartRun("test")
        expect("mix test command", ran, { { "mix test", 1 } })

        -- Given: app b calls A.greet, opened for real so Expert starts.
        vim.cmd.edit("apps/b/lib/b.ex")
        local b = vim.api.nvim_get_current_buf()
        vim.api.nvim_win_set_cursor(0, { 2, 17 })
        local params = vim.lsp.util.make_position_params(0, "utf-16")

        -- Expert answers null until it has built its engine and indexed the
        -- project, so ask until it answers.
        local client
        local ready = vim.wait(${ms wait.index}, function()
          client = vim.lsp.get_clients({ bufnr = b, name = "expert" })[1]
          if client == nil or not client.initialized then
            return false
          end
          local response = client:request_sync("textDocument/definition", params, ${ms wait.request}, b)
          return response ~= nil and response.result ~= nil and not vim.tbl_isempty(response.result)
        end, 1000)
        expect("expert indexed the umbrella", ready, true)
        if not ready then
          -- The builder sandbox is gone once this fails, so print why: Expert
          -- logs under its root, and Neovim keeps the server's stderr. Debug
          -- lines and the lines each poll above logs would bury the cause.
          local logs = { umbrella .. "/.expert/expert.log", umbrella .. "/.expert/project.log", vim.lsp.log.get_filename() }
          for _, log in ipairs(logs) do
            local lines = vim.fn.filereadable(log) == 1 and vim.fn.readfile(log) or { "(absent)" }
            lines = vim.tbl_filter(function(line)
              return line ~= "" and not line:find("[debug]", 1, true) and not line:find("textDocument/definition", 1, true)
            end, lines)
            io.stderr:write("==> " .. log .. "\n" .. table.concat(lines, "\n", math.max(1, #lines - 59)) .. "\n")
          end
          return finish()
        end

        -- When: <leader>gd on A.greet. Then: it lands on its definition in app a.
        vim.api.nvim_feedkeys(vim.keycode("<Space>gd"), "x", false)
        local jumped = vim.wait(${ms wait.jump}, function()
          return vim.api.nvim_buf_get_name(0) == umbrella .. "/apps/a/lib/a.ex"
        end)
        expect("<leader>gd lands in app a", jumped, true)
        expect("<leader>gd lands on greet", vim.api.nvim_win_get_cursor(0), { 2, 6 })

        -- When: references to A.greet are asked from its definition. Then: the
        -- one call, in app b, is found. Expert answers empty until it has read
        -- the file the jump just opened, so ask until it answers.
        local request = vim.lsp.util.make_position_params(0, "utf-16")
        request.context = { includeDeclaration = false }
        local references = {}
        vim.wait(${ms wait.references}, function()
          local response = client:request_sync("textDocument/references", request, ${ms wait.request}, 0)
          references = vim.tbl_get(response or {}, "result") or {}
          return not vim.tbl_isempty(references)
        end, 500)
        local files = vim.tbl_map(function(location)
          return vim.uri_to_fname(location.uri)
        end, references)
        expect("references to A.greet", files, { umbrella .. "/apps/b/lib/b.ex" })

        finish()
      '';
    };
}
