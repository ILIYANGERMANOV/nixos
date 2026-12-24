-- An in-process stand-in for `lean --server`, loaded with `--cmd` so it is in
-- place before the first file opens. It answers what lean.nvim asks to show one
-- goal, the popup of a click on its variable, and a "Try this" suggestion when
-- the cursor is on line 2. It sends every "go to definition" to
-- $LEAN_DEFINITION. While `_G.lean_held` is a list, each answer about the
-- goals, the first thing lean.nvim asks to draw them, waits there as a function
-- to call, as Lean answers late while it elaborates.
local nat = { tag = { { info = { p = "2" }, subexprPos = "/" }, { text = "Nat" } } }
local goal = {
  mvarId = "m1",
  hyps = { { names = { "n" }, fvarIds = { "n1" }, type = nat } },
  type = { text = "n = n" },
  goalPrefix = "⊢ ",
  ctx = { p = "1" },
}

-- `exact?` over the tactic of line 2, `trivial` for `rfl` and back, with every
-- field Lean 4.35 sends.
local function try_this(tactic)
  local suggestion = tactic == "rfl" and "trivial" or "rfl"
  local range = { start = { line = 1, character = 2 }, ["end"] = { line = 1, character = 2 + #tactic } }
  local apply_link = {
    widget = {
      wi = {
        id = "Lean.Meta.Hint.textInsertionWidget",
        javascriptHash = "1",
        props = {
          acceptSuggestionProps = { kind = "text", hoverText = "Apply suggestion", linkText = "[apply]" },
          range = range,
          suggestion = suggestion,
        },
      },
      alt = { text = "[apply]" },
    },
  }
  return {
    range = range,
    severity = 3,
    message = {
      append = {
        { text = "Try this:\n  " },
        { tag = { apply_link, { text = "" } } },
        { text = " " .. suggestion },
      },
    },
  }
end

local rpc = {
  ["Lean.Widget.getInteractiveGoals"] = { goals = { goal } },
  -- `Nat` has no docstring here, which Lean sends as a null.
  ["Lean.Widget.InteractiveDiagnostics.infoToInteractive"] = {
    type = { text = "Type" },
    exprExplicit = { text = "Nat" },
    doc = vim.NIL,
  },
  ["Lean.Widget.getWidgets"] = { widgets = {} },
}

local function answer(method, params)
  if method == "initialize" then
    return {
      capabilities = { textDocumentSync = 1, definitionProvider = true },
      serverInfo = { name = "Lean 4 Server", version = "0.3.0" },
    }
  elseif method == "$/lean/rpc/connect" then
    return { sessionId = "1" }
  elseif params.method == "Lean.Widget.getInteractiveDiagnostics" then
    local buffer = vim.uri_to_bufnr(params.textDocument.uri)
    local line = vim.api.nvim_buf_get_lines(buffer, 1, 2, false)[1] or ""
    return { try_this(vim.trim(line)) }
  elseif method == "$/lean/rpc/call" then
    return rpc[params.method]
  elseif method == "textDocument/definition" then
    local start = { line = 0, character = 0 }
    return { uri = vim.uri_from_fname(vim.env.LEAN_DEFINITION), range = { start = start, ["end"] = start } }
  end
end

vim.lsp.config("leanls", {
  cmd = function(dispatchers)
    local last_id = 0
    local closing = false
    return {
      request = function(method, params, callback)
        last_id = last_id + 1
        local id = last_id
        local function reply()
          callback(nil, answer(method, params), id)
        end
        if _G.lean_held and params.method == "Lean.Widget.getInteractiveGoals" then
          table.insert(_G.lean_held, reply)
        else
          vim.schedule(reply)
        end
        return true, id
      end,
      notify = function(method, params)
        if method == "textDocument/didOpen" then
          -- The whole file, then nothing left, as Lean does. lean.nvim ignores a
          -- lone "nothing left", so an infoview drawn before it would stay on
          -- "Processing file..." for good.
          local start = { line = 0, character = 0 }
          local whole = { start = start, ["end"] = { line = 2, character = 0 } }
          for _, processing in ipairs({ { { range = whole, kind = 1 } }, {} }) do
            vim.schedule(function()
              dispatchers.notification("$/lean/fileProgress", {
                textDocument = { uri = params.textDocument.uri, version = 0 },
                processing = processing,
              })
            end)
          end
        elseif method == "exit" then
          closing = true
          dispatchers.on_exit(0, 0)
        end
        return true
      end,
      is_closing = function()
        return closing
      end,
      terminate = function()
        closing = true
      end,
    }
  end,
})
