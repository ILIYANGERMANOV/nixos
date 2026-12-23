-- An in-process stand-in for `lean --server`, loaded with `--cmd` so it is in
-- place before the first file opens. It answers what lean.nvim asks to show one
-- goal, and sends every "go to definition" to $LEAN_DEFINITION.
local goal = {
  mvarId = "m1",
  hyps = { { names = { "n" }, fvarIds = { "n1" }, type = { text = "Nat" } } },
  type = { text = "n = n" },
  goalPrefix = "⊢ ",
  ctx = { p = "1" },
}

local rpc = {
  ["Lean.Widget.getInteractiveGoals"] = { goals = { goal } },
  ["Lean.Widget.getInteractiveDiagnostics"] = {},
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
        vim.schedule(function()
          callback(nil, answer(method, params), id)
        end)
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
