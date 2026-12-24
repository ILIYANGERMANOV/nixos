# Build-time tests for the Neovim config, wired into `nix flake check` (and
# therefore `just check` in CI) as the `checks.nvim-*`. Returns an attrset so
# they all share the one real editor derivation rather than building it again.
# Only the tap cases of `checks.nvim-lean` run a second one, with touch.nix.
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
# answers are the point of it. `checks.nvim-lean` attaches a fake one instead,
# in further editors it runs in ptys. Elsewhere nothing is `:edit`ed, no
# filetype is set, and the `root_dir` hooks are called directly on named
# buffers. That keeps them hermetic and fast, and is also their limit - the
# TypeScript one proves which server claims a root, not that the server then
# starts.
{
  pkgs,
  inputs,
  root,
  # Expert as adapters/elixir.nix picks it, kotlin_lsp from adapters/kotlin.nix
  # and the typos program from adapters/typos.nix. Passed in: a program never
  # imports an adapter.
  expert,
  kotlinLsp,
  typos,
}:

let
  inherit (pkgs) lib;
  inherit (pkgs.stdenv.hostPlatform) system;

  nvim = inputs.nixvim.legacyPackages.${system}.makeNixvimWithModule {
    inherit pkgs;
    module = import "${root}/programs/nvim";
    extraSpecialArgs = { inherit root typos; };
  };

  # The editor of a host that takes taps. default.nix never imports touch.nix.
  touchNvim = nvim.extend ./touch.nix;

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

        -- The output of `:messages` from its first error on, or nil without one.
        local function first_error(messages)
          return messages:match("E%d+:.*") or messages:lower():match("error.*")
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
          if first_error(messages) then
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

  # What Lean needs from this config only shows in a terminal UI of a given
  # size: where the infoview sits, what a resize leaves of the code, whether
  # `:q` really exits. So each such case runs a real editor of its own in a pty
  # and types into it. The server is a fake: Lean with Mathlib is 6 GB.
  lean =
    let
      # A Mathlib file as the store holds it, with the lakefile that would make
      # lean.nvim start a second server.
      storePackage = pkgs.runCommand "lean-store-package" { } ''
        mkdir -p $out/Mathlib
        touch $out/lakefile.toml
        echo 'theorem stored : True := trivial' > $out/Mathlib/Stored.lean
      '';
    in
    mkCheck {
      name = "lean";
      timeoutSeconds = 120;

      fixtures = ''
        export LEAN_DEFINITION=${storePackage}/Mathlib/Stored.lean
        mkdir -p plain repo/.git
        for f in plain/a.lean plain/{q,wq,x,ZZ}.lean repo/a.lean; do
          printf 'example (n : Nat) : n = n := by\n  rfl\n' > $f
        done
        echo hello > plain/a.txt
        echo 'value_one value_two value_three' > plain/words.txt
        printf 'item_%02d\n' {1..40} > plain/long.txt
      '';

      body = ''
        -- `program`, an editor, in a pty of `columns` x `rows`, driven by keys and
        -- taps and asked over RPC.
        local function open(program, file, columns, rows)
          local socket = vim.fn.tempname()
          local job = vim.fn.jobstart(
            { program, "--listen", socket, "--cmd", "luafile ${./fixtures/lean-server.lua}", file },
            {
              pty = true,
              width = columns,
              height = rows,
              env = { TERM = "xterm-256color" },
              -- Answers "what is your background colour", which a real terminal
              -- does and Neovim warns about when nothing comes.
              on_stdout = function(id, data)
                if table.concat(data):find("\27]11;?", 1, true) then
                  vim.fn.chansend(id, "\27]11;rgb:0000/0000/0000\27\\\27[0n")
                end
              end,
            }
          )
          local channel
          vim.wait(10000, function()
            local ok, id = pcall(vim.fn.sockconnect, "pipe", socket, { rpc = true })
            channel = ok and id or nil
            return ok
          end)

          local editor = {}

          function editor.keys(keys)
            vim.fn.chansend(job, vim.keycode(keys))
          end

          -- Where the screen shows `text`, a row and a column. The lowest place, so
          -- the infoview and an open menu win over the code above them.
          function editor.find(text)
            local place
            vim.wait(5000, function()
              place = editor.lua(([[
                for row = vim.o.lines, 1, -1 do
                  local cells = {}
                  for column = 1, vim.o.columns do
                    cells[column] = vim.fn.screenstring(row, column)
                  end
                  local line = table.concat(cells)
                  local at = line:find(%q, 1, true)
                  if at then
                    return { row, vim.fn.strdisplaywidth(line:sub(1, at - 1)) + 1 }
                  end
                end
                return {}
              ]]):format(text))
              return #place == 2
            end, 20)
            expect(file .. ": shows " .. text, #place, 2)
            return place[1] or 1, place[2] or 1
          end

          -- A tap as a terminal sends it, an SGR mouse press and release, waited
          -- for. With `next_column` a second one follows in the same write. `key`
          -- is what a mapping made of the release, `typed` is empty when keys fed
          -- by the press are still running.
          function editor.tap(row, column, next_column)
            editor.lua([[
              _G.released = false
              vim.on_key(function(key, typed)
                _G.released = _G.released or vim.fn.keytrans(key .. typed):find("<LeftRelease>", 1, true) ~= nil
              end, vim.api.nvim_create_namespace("tap"))
            ]])
            vim.fn.chansend(job, vim.iter({ column, next_column }):map(function(at)
              return ("\27[<0;%d;%dM\27[<0;%d;%dm"):format(at, row, at, row)
            end):join(""))
            editor.expect("is tapped", "return _G.released", true)
          end

          function editor.resize(new_columns, new_rows)
            vim.fn.jobresize(job, new_columns, new_rows)
          end

          function editor.lua(code)
            return vim.rpcrequest(channel, "nvim_exec_lua", code, {})
          end

          -- Waits until `code` gives `wanted`, and records the last answer if it
          -- never does.
          function editor.expect(what, code, wanted)
            local actual
            vim.wait(5000, function()
              actual = editor.lua(code)
              return vim.deep_equal(actual, wanted)
            end, 20)
            expect(file .. ": " .. what, actual, wanted)
          end

          -- An unfolded phone's keyboard comes up: 113x18, waited for.
          function editor.shrink()
            editor.resize(113, 18)
            editor.expect("shrinks", "return { vim.o.columns, vim.o.lines }", { 113, 18 })
          end

          function editor.expect_no_error(what)
            local messages = editor.lua([[return vim.api.nvim_exec2("messages", { output = true }).output]])
            -- E1568 only says that the answer in `on_stdout` came after 100 ms,
            -- which a loaded machine can cause.
            expect(file .. ": " .. what, first_error((messages:gsub("E1568:[^\n]*", ""))), nil)
          end

          function editor.expect_mode(mode)
            editor.expect("mode", "return vim.api.nvim_get_mode().mode", mode)
          end

          -- Types `keys`, which must end the editor, and returns whether they did.
          function editor.expect_exit(what, keys)
            editor.keys(keys)
            local code = vim.fn.jobwait({ job }, 5000)[1]
            expect(file .. ": " .. what, code, 0)
            return code == 0
          end

          -- What `more` is at the very end, once every VimLeavePre has run.
          function editor.record_more(path)
            editor.lua(([[vim.api.nvim_create_autocmd("VimLeave", {
              callback = function() vim.fn.writefile({ tostring(vim.o.more) }, %q) end,
            })]]):format(path))
          end

          return editor
        end

        -- The filetype of each window, top to bottom.
        local stack = [[
          local windows = vim.tbl_filter(function(win)
            return vim.api.nvim_win_get_config(win).relative == ""
          end, vim.api.nvim_tabpage_list_wins(0))
          table.sort(windows, function(a, b)
            return vim.api.nvim_win_get_position(a)[1] < vim.api.nvim_win_get_position(b)[1]
          end)
          return vim.tbl_map(function(win) return vim.bo[vim.api.nvim_win_get_buf(win)].filetype end, windows)
        ]]

        local goal_shown = [[
          return vim.iter(vim.api.nvim_list_bufs()):any(function(buf)
            return vim.bo[buf].filetype == "leaninfo"
              and table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false)):find("⊢ n = n", 1, true) ~= nil
          end)
        ]]

        -- Whether the windows are stacked, the code keeps 8 rows and the infoview
        -- 7, on a screen of this size.
        local function readable_at(columns, rows)
          return ([[
            local rows = {}
            for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
              rows[vim.bo[vim.api.nvim_win_get_buf(win)].filetype] = vim.api.nvim_win_get_height(win)
            end
            return vim.o.columns == %d and vim.o.lines == %d and vim.fn.winlayout()[1] == "col"
              and (rows.lean or 0) >= 8 and (rows.leaninfo or 0) >= 7
          ]]):format(columns, rows)
        end

        -- Every window and buffer option of the top window, the text file's.
        local text_options = [[
          local win = vim.fn.win_getid(1)
          local target = { win = { win = win }, buf = { buf = vim.api.nvim_win_get_buf(win) } }
          local values = {}
          for name, option in pairs(vim.api.nvim_get_all_options_info()) do
            if target[option.scope] then
              values[name] = vim.api.nvim_get_option_value(name, target[option.scope])
            end
          end
          return values
        ]]

        -- The keys that mention Lean, in the same window.
        local text_lean_keys = [[
          local text = vim.api.nvim_win_get_buf(vim.fn.win_getid(1))
          local found = {}
          for _, mode in ipairs({ "n", "i", "x" }) do
            for _, map in ipairs(vim.list_extend(vim.api.nvim_get_keymap(mode), vim.api.nvim_buf_get_keymap(text, mode))) do
              if ((map.rhs or "") .. (map.desc or "")):lower():find("lean") then
                table.insert(found, map.lhs)
              end
            end
          end
          return found
        ]]

        local function open_lean(file, columns, rows, program)
          local editor = open(program or "nvim", file, columns, rows)
          editor.expect("shows the goal", goal_shown, true)
          return editor
        end

        local function open_text()
          local editor = open("nvim", "plain/a.txt", 113, 38)
          editor.expect("opens", "return vim.bo.filetype", "text")
          return editor
        end

        -- Then: the resolved config has no image probe.
        expect("graphics off", require("lean.config")().graphics.enabled, false)

        -- Then: no Lean came with the editor, where it would hide the user's own.
        expect("no lean on PATH", vim.fn.executable("lean"), 0)

        -- Given: a Lean file on each screen, a folded phone with its keyboard up,
        -- an unfolded one and a desktop. When: it changes to every other one.
        -- Then: the infoview is below the code, and both stay readable.
        local screens = { { 47, 31 }, { 113, 18 }, { 200, 50 } }
        for _, first in ipairs(screens) do
          local editor = open_lean("plain/a.lean", first[1], first[2])
          for _, screen in ipairs({ first, screens[1], screens[2], screens[3], screens[1], screens[3], screens[2] }) do
            editor.resize(screen[1], screen[2])
            local at = ("from %dx%d to %dx%d"):format(first[1], first[2], screen[1], screen[2])
            editor.expect("readable " .. at, readable_at(screen[1], screen[2]), true)
            editor.expect("infoview below " .. at, stack, { "lean", "leaninfo" })
          end
          editor.expect_no_error("resizing raises no error")
          editor.expect_exit("exits after resizing", ":qa!<CR>")
        end

        -- Given: a phone's keyboard comes up over a Lean file. When: the infoview
        -- is hidden and shown again. Then: both are readable.
        do
          local editor = open_lean("plain/a.lean", 113, 38)
          editor.shrink()
          editor.keys("<Space>i")
          editor.expect("infoview hides", stack, { "lean" })
          editor.keys("<Space>i")
          editor.expect("readable once shown again", readable_at(113, 18), true)
          editor.expect_exit("exits after hiding the infoview", ":qa!<CR>")
        end

        -- Given: the keyboard comes up while the infoview is hidden. When: it is
        -- shown. Then: both are readable.
        do
          local editor = open_lean("plain/a.lean", 113, 38)
          editor.keys("<Space>i")
          editor.expect("infoview hides", stack, { "lean" })
          editor.shrink()
          editor.keys("<Space>i")
          editor.expect("readable once shown on the smaller screen", readable_at(113, 18), true)
          editor.expect_exit("exits after shrinking without the infoview", ":qa!<CR>")
        end

        -- Given: the keyboard comes up over the diff view. When: that closes.
        -- Then: the code and the infoview are readable.
        do
          local editor = open_lean("plain/a.lean", 113, 38)
          editor.keys("<Space>dx")
          editor.expect("diff view opens", stack, { "lean", "leaninfo", "leaninfo" })
          editor.shrink()
          editor.keys("<Space>dc")
          editor.expect("diff view closes", stack, { "lean", "leaninfo" })
          editor.expect("readable without the diff view", readable_at(113, 18), true)
          editor.expect_exit("exits after the diff view", ":qa!<CR>")
        end

        -- Given: the keyboard comes up in another tab. When: `gt` goes back to the
        -- Lean file. Then: it is readable there too.
        do
          local editor = open_lean("plain/a.lean", 113, 38)
          editor.keys(":tabnew plain/a.txt<CR>")
          editor.expect("text tab opens", "return vim.bo.filetype", "text")
          editor.shrink()
          editor.keys("gt")
          editor.expect("readable back in its tab", readable_at(113, 18), true)
          editor.expect_exit("exits with a second tab", ":qa!<CR>")
        end

        -- Given: an infoview resized by hand. When: the tab is left and entered on
        -- the same screen. Then: it keeps its height.
        do
          local editor = open_lean("plain/a.lean", 113, 38)
          editor.keys(":resize 12<CR>")
          editor.expect("code is resized", "return vim.api.nvim_win_get_height(0)", 12)
          editor.keys(":tabnew plain/a.txt<CR>")
          editor.expect("text tab opens", "return vim.bo.filetype", "text")
          editor.keys("gt")
          editor.expect("Lean tab is back", "return vim.bo.filetype", "lean")
          editor.expect("keeps the height set by hand", "return vim.api.nvim_win_get_height(0)", 12)
          editor.expect_exit("exits after resizing by hand", ":qa!<CR>")
        end

        -- Given: the command-line window is open, where no window may move (E11).
        -- When: the screen changes and that window closes. Then: no error, and the
        -- code and the infoview are readable.
        do
          local editor = open_lean("plain/a.lean", 47, 31)
          editor.keys("q:")
          editor.expect("command-line window opens", "return vim.fn.getcmdwintype()", ":")
          editor.shrink()
          editor.keys(":q<CR>")
          editor.expect("command-line window closes", "return vim.fn.getcmdwintype()", "")
          editor.expect("readable after the command-line window", readable_at(113, 18), true)
          editor.expect_no_error("resizing in the command-line window raises no error")
          editor.expect_exit("exits after the command-line window", ":qa!<CR>")
        end

        -- Given: a small screen, where the command-line window takes rows from the
        -- infoview. When: it closes on the same screen. Then: the code and the
        -- infoview are readable.
        do
          local editor = open_lean("plain/a.lean", 113, 18)
          editor.keys("q:")
          editor.expect("command-line window opens", "return vim.fn.getcmdwintype()", ":")
          editor.keys(":q<CR>")
          editor.expect("command-line window closes", "return vim.fn.getcmdwintype()", "")
          editor.expect("readable after the command-line window, same screen", readable_at(113, 18), true)
          editor.expect_exit("exits after the command-line window, same screen", ":qa!<CR>")
        end

        -- When: symbols are typed. Then: each becomes its character.
        do
          local editor = open_lean("plain/a.lean", 113, 38)
          for keys, symbol in pairs({ ["\\to"] = "→", ["\\hom"] = "⟶", ["\\gg"] = "≫", ["\\b1"] = "𝟙" }) do
            editor.keys("o")
            editor.expect_mode("i")
            editor.keys(keys .. " ")
            editor.expect(keys, "return vim.trim(vim.api.nvim_get_current_line())", symbol)
            editor.keys("<Esc>")
            editor.expect_mode("n")
          end
          editor.expect_exit("exits after typing symbols", ":qa!<CR>")
        end

        -- When: Enter follows `:= by`. Then: the next line is indented.
        do
          local editor = open_lean("plain/a.lean", 113, 38)
          editor.keys("ggO")
          editor.expect_mode("i")
          editor.keys("example : True := by<CR>trivial")
          editor.expect("indents after := by", "return vim.api.nvim_buf_get_lines(0, 0, 2, false)", {
            "example : True := by",
            "  trivial",
          })
          editor.keys("<Esc>")
          editor.expect_mode("n")
          editor.expect_exit("exits after indenting", ":qa!<CR>")
        end

        -- When: the diff view opens a second infoview window. Then: no error,
        -- though Neovim allows one preview window per tab.
        do
          local editor = open_lean("plain/a.lean", 113, 38)
          editor.keys("<Space>dx")
          editor.expect("diff view opens", stack, { "lean", "leaninfo", "leaninfo" })
          editor.expect_no_error("the diff view raises no error")
          editor.expect_exit("exits with the diff view open", ":qa!<CR>")
        end

        -- Given: a folder with and without a `.git`, so a server with and without
        -- a root. When: <leader>gd lands in the store. Then: the same server
        -- serves both files.
        for _, file in ipairs({ "plain/a.lean", "repo/a.lean" }) do
          local editor = open_lean(file, 113, 38)
          editor.keys("<Space>gd")
          editor.expect("jumps into the store", "return vim.api.nvim_buf_get_name(0)", vim.env.LEAN_DEFINITION)
          editor.expect("the store file has a server", [[return #vim.lsp.get_clients({ bufnr = 0, name = "leanls" })]], 1)
          editor.expect("one server", [[return #vim.lsp.get_clients({ name = "leanls" })]], 1)
          editor.expect_exit("exits from a store file", ":qa!<CR>")
        end

        -- When: the last Lean window is left. Then: Neovim exits with `more` off,
        -- and the three that write have written.
        for name, case in pairs({
          q = { keys = ":q<CR>", first = "example (n : Nat) : n = n := by" },
          wq = { keys = "dd:wq<CR>", first = "  rfl" },
          x = { keys = "dd:x<CR>", first = "  rfl" },
          ZZ = { keys = "ddZZ", first = "  rfl" },
        }) do
          local file = "plain/" .. name .. ".lean"
          local editor = open_lean(file, 47, 31)
          editor.record_more(name .. ".more")
          if editor.expect_exit(name .. " exits", case.keys) then
            expect(name .. " leaves on disk", vim.fn.readfile(file)[1], case.first)
            expect(name .. " turns more off", vim.fn.readfile(name .. ".more"), { "false" })
          end
        end

        -- Given: unsaved edits. When: `:q`. Then: it is refused and all stays.
        do
          local editor = open_lean("plain/a.lean", 47, 31)
          editor.keys("dd")
          editor.expect("is edited", "return vim.bo.modified", true)
          -- The second <CR> dismisses the refusal.
          editor.keys(":q<CR><CR>")
          editor.expect("refuses to quit", "return vim.v.errmsg:match('^E%d+') ~= nil", true)
          editor.expect("code and infoview stay", stack, { "lean", "leaninfo" })
          editor.expect("the edit stays", "return vim.api.nvim_buf_get_lines(0, 0, -1, false)", { "  rfl" })
          editor.expect_exit("exits after the refusal", ":qa!<CR>")
        end

        -- Given: a session that never opens Lean. Then: its text file has no Lean
        -- key, and `more` stays on at exit.
        do
          local editor = open_text()
          editor.expect("no Lean key", text_lean_keys, {})
          editor.record_more("text.more")
          editor.expect_exit(":q exits", ":q<CR>")
          expect("a session without Lean keeps more", vim.fn.readfile("text.more"), { "true" })
        end

        -- When: a Lean file opens beside a text file. Then: the text file gains no
        -- Lean key, and its options do not change.
        do
          local editor = open_text()
          local before = editor.lua(text_options)
          editor.keys(":belowright split plain/a.lean<CR>")
          editor.expect("shows the goal", goal_shown, true)
          editor.expect("no Lean key beside a Lean file", text_lean_keys, {})
          local after = editor.lua(text_options)
          -- These two follow from the split: less height, and no focus.
          after.scroll, after.statusline = nil, nil
          for name, value in pairs(after) do
            expect("option beside a Lean file: " .. name, value, before[name])
          end
          editor.expect_exit("exits with a Lean file beside", ":qa!<CR>")
        end

        -- The rest is about taps, in the editor that takes them.
        local touch_nvim = "${lib.getExe touchNvim}"

        -- The lines of the top window, the file's.
        local text_lines = [[return vim.fn.getbufline(vim.fn.winbufnr(1), 1, "$")]]

        local menu_open = [[
          return vim.iter(vim.api.nvim_list_wins()):any(function(win)
            return vim.bo[vim.api.nvim_win_get_buf(win)].filetype == "cmp_menu"
          end)
        ]]

        local lean_lines = { "example (n : Nat) : n = n := by", "  rfl" }

        -- Lean's "Try this" on screen, the cursor on the `rfl` it would replace.
        local function open_suggestion()
          local editor = open_lean("plain/a.lean", 113, 38, touch_nvim)
          editor.keys("j")
          editor.find("[apply] trivial")
          return editor
        end

        -- The completion menu open over `val`, with no item selected, or over
        -- `text` in `file`.
        local function open_menu(file, text)
          local editor = open(touch_nvim, file or "plain/words.txt", 113, 38)
          editor.keys("o")
          editor.expect_mode("i")
          editor.keys(text or "val")
          -- Its last row, so all of it is drawn and an item is not found in the text.
          editor.find("╰")
          return editor
        end

        -- When: a completion item is tapped, with none selected and with one
        -- below it. Then: it is inserted, and typing goes on.
        for item, keys in pairs({ value_three = "", value_two = "<Tab><Tab><Tab>" }) do
          local editor = open_menu()
          editor.keys(keys)
          editor.tap(editor.find(item))
          editor.expect("inserts " .. item, "return vim.api.nvim_get_current_line()", item)
          editor.expect_mode("i")
          editor.expect_exit("exits after a tap on " .. item, "<Esc>:qa!<CR>")
        end

        -- When: an item is tapped twice in one go, on one cell and on two. Then: it
        -- is inserted once, and typing goes on.
        for _, step in ipairs({ 0, 1 }) do
          local editor = open_menu()
          local row, column = editor.find("value_two")
          editor.tap(row, column, column + step)
          editor.expect("menu closes", menu_open, false)
          editor.keys("!")
          editor.expect("inserts once, " .. step .. " apart", text_lines, { "value_one value_two value_three", "value_two!" })
          editor.expect_mode("i")
          editor.expect_exit("exits after a double tap", "<Esc>:qa!<CR>")
        end

        -- When: the text is tapped with the menu open. Then: the cursor goes
        -- there, as without touch.nix.
        do
          local editor = open_menu()
          editor.tap(editor.find("one value_two"))
          editor.expect("cursor moves", "return vim.api.nvim_win_get_cursor(0)", { 1, 6 })
          editor.expect("no item is inserted", text_lines, { "value_one value_two value_three", "val" })
          editor.expect_mode("i")
          editor.expect_exit("exits after a tap in the text", "<Esc>:qa!<CR>")
        end

        -- When: the menu's border is tapped, above and beside the items. Then:
        -- nothing is inserted and the menu stays.
        do
          local editor = open_menu()
          local row, column = editor.find("╭")
          for _, cell in ipairs({ { row, column + 2 }, { row + 2, column } }) do
            editor.tap(cell[1], cell[2])
            editor.expect("menu stays", menu_open, true)
            editor.expect("nothing is inserted", "return vim.api.nvim_get_current_line()", "val")
          end
          editor.expect_exit("exits after a tap on the border", "<Esc>:qa!<CR>")
        end

        -- Given: more items than the menu has rows. When: its right edge is tapped,
        -- where cmp would draw a scrollbar. Then: the cursor stays in the file.
        do
          local editor = open_menu("plain/long.txt", "item")
          local row, column = editor.find("╮")
          editor.tap(row + 1, column)
          editor.expect("menu stays", menu_open, true)
          editor.expect("cursor stays in the file", "return vim.api.nvim_get_current_line()", "item")
          editor.expect_exit("exits after a tap on the right edge", "<Esc>:qa!<CR>")
        end

        -- Given: a selected item. When: the menu's border is tapped. Then: it stays
        -- selected, so Enter applies it instead of adding a line.
        do
          local editor = open_menu()
          editor.keys("<Tab>")
          local row, column = editor.find("╭")
          editor.tap(row, column + 2)
          editor.keys("<CR>")
          editor.expect("menu closes", menu_open, false)
          editor.expect("no line is added", "return vim.api.nvim_buf_line_count(0)", 2)
          editor.expect_exit("exits after a tap on the border with a selection", "<Esc>:qa!<CR>")
        end

        -- When: "Try this" is tapped, from normal and from insert mode. Then: the
        -- file has the suggestion.
        for mode, keys in pairs({ n = "", i = "i" }) do
          local editor = open_suggestion()
          editor.keys(keys)
          editor.expect_mode(mode)
          editor.tap(editor.find("[apply]"))
          editor.expect("applies from mode " .. mode, text_lines, { lean_lines[1], "  trivial" })
          editor.expect_no_error("applying raises no error")
          editor.expect_exit("exits after applying from mode " .. mode, "<Esc>:qa!<CR>")
        end

        -- When: `[apply]` is tapped twice in one go. Then: it applies once.
        for _, step in ipairs({ 0, 1 }) do
          local editor = open_suggestion()
          local row, column = editor.find("[apply]")
          editor.tap(row, column + 2, column + 2 + step)
          editor.find("[apply] rfl")
          editor.expect("applies once, " .. step .. " apart", text_lines, { lean_lines[1], "  trivial" })
          editor.expect_no_error("a double tap raises no error")
          editor.expect_exit("exits after a double tap on the label", "<Esc>:qa!<CR>")
        end

        -- Given: a suggestion is applied. lean.nvim asks Lean for each edit and move
        -- of the cursor, so it drops the first answer and still shows the old
        -- suggestion. When: it is tapped again. Then: nothing changes, until Lean
        -- answers and the new one is tapped.
        do
          local editor = open_suggestion()
          local row, column = editor.find("[apply]")
          editor.lua("_G.lean_held = {}")
          editor.tap(row, column + 2)
          editor.expect("applies", text_lines, { lean_lines[1], "  trivial" })
          editor.expect("Lean is asked again", "return #_G.lean_held > 1", true)
          editor.lua([[
            _G.shown = require("lean.infoview").get_current_infoview().pin.__data_element
            table.remove(_G.lean_held, 1)()
          ]])
          editor.expect(
            "the first answer is in",
            [[return require("lean.infoview").get_current_infoview().pin.__data_element ~= _G.shown]],
            true
          )
          editor.tap(row, column + 3)
          editor.expect("an old suggestion edits nothing", text_lines, { lean_lines[1], "  trivial" })
          editor.lua([[
            local held = _G.lean_held
            _G.lean_held = nil
            for _, reply in ipairs(held) do
              reply()
            end
          ]])
          editor.tap(editor.find("[apply] rfl"))
          editor.expect("the new suggestion applies", text_lines, lean_lines)
          editor.expect_exit("exits after two suggestions", "<Esc>:qa!<CR>")
        end

        -- Given: a line typed above a suggestion, and no answer from Lean yet.
        -- When: the suggestion is tapped. Then: the file does not change.
        do
          local editor = open_suggestion()
          editor.lua("_G.lean_held = {}")
          editor.keys("ggO-- new<Esc>")
          local lines = { "-- new", lean_lines[1], lean_lines[2] }
          editor.expect("a line is typed", text_lines, lines)
          editor.expect_mode("n")
          editor.tap(editor.find("[apply]"))
          editor.expect("infoview is entered", "return vim.bo.filetype", "leaninfo")
          editor.expect("a suggestion from before the edit edits nothing", text_lines, lines)
          editor.expect_exit("exits after a tap before the answer", ":qa!<CR>")
        end

        -- Given: the goals moved to a tab of their own, which lean.nvim has no
        -- infoview for. When: they are tapped. Then: no error.
        do
          local editor = open_suggestion()
          editor.keys("<C-w>j<C-w>T")
          editor.expect("the goals have a tab", "return vim.fn.tabpagenr()", 2)
          editor.tap(editor.find("[apply]"))
          editor.expect_no_error("a tap in a tab without an infoview raises no error")
          editor.expect_exit("exits with the goals in a tab", ":qa!<CR>")
        end

        -- Given: the cursor on `[apply]`. When: the empty rows under it are
        -- tapped, or the status row. Then: the file does not change.
        for where, row in pairs({ ["below the text"] = 36, ["on the status row"] = 38 }) do
          local editor = open_suggestion()
          editor.keys("<C-w>jG^l")
          editor.expect("cursor is on the label", "return vim.fn.expand('<cword>')", "apply")
          local _, column = editor.find("[apply]")
          editor.tap(row, column)
          editor.expect("a tap " .. where .. " edits nothing", text_lines, lean_lines)
          editor.expect_exit("exits after a tap " .. where, ":qa!<CR>")
        end

        -- When: a variable in the goals is tapped. Then: the file does not change
        -- and no window opens.
        do
          local editor = open_suggestion()
          local row, column = editor.find("n : Nat")
          editor.tap(row, column + #"n : ")
          editor.expect("infoview is entered", "return vim.bo.filetype", "leaninfo")
          editor.expect("a tap on a variable edits nothing", text_lines, lean_lines)
          editor.expect("no window opens", "return #vim.api.nvim_list_wins()", 2)
          editor.expect_no_error("a tap on a variable raises no error")
          editor.expect_exit("exits after a tap on a variable", ":qa!<CR>")
        end

        -- When: the goals are tapped while typing. Then: insert mode ends.
        do
          local editor = open_lean("plain/a.lean", 113, 38, touch_nvim)
          editor.keys("i")
          editor.expect_mode("i")
          editor.tap(editor.find("⊢ n = n"))
          editor.expect("infoview is entered", "return vim.bo.filetype", "leaninfo")
          editor.expect_mode("n")
          editor.expect_no_error("leaving insert mode raises no error")
          editor.expect_exit("exits after a tap on the goals", ":qa!<CR>")
        end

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
# reason it replaced ElixirLS. Elixir is only used on the Mac.
// lib.optionalAttrs (pkgs.stdenv.hostPlatform.system == "aarch64-darwin") {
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

      fixtures = ''
        export PATH="${lib.getBin expert}/bin:${lib.getBin pkgs.elixir}/bin:$PATH"
        cp -r ${./fixtures/elixir-umbrella} umbrella
        chmod -R u+w umbrella
        export HEX_OFFLINE=1
      '';

      body = ''
        -- Then: Expert is on, runs the packaged binary, serves Elixir and its
        -- templates, and ElixirLS is gone.
        local config = vim.lsp.config.expert
        expect("expert enabled", vim.lsp.is_enabled("expert"), true)
        expect("expert cmd", config.cmd, { "expert", "--stdio" })
        expect("expert binary on PATH", vim.fn.executable(config.cmd[1]), 1)
        for _, filetype in ipairs({ "elixir", "eelixir", "heex" }) do
          expect("expert serves " .. filetype, vim.tbl_contains(config.filetypes, filetype), true)
        end
        expect("elixirls enabled", vim.lsp.is_enabled("elixirls"), false)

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

        -- Given: app b calls A.greet, opened for real so Expert starts.
        vim.cmd.cd(umbrella)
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
