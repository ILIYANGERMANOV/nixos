{
  plugins.lean = {
    enable = true;

    settings = {
      # lean.nvim's own keys, buffer-local to Lean files.
      mappings = true;

      # The live view of the goals sits below the code on every screen. Upstream
      # rounds the height up: 0.4 would leave 7 rows of code at 113x18, a phone
      # with its keyboard up. 0.38 leaves 8.
      infoview = {
        orientation = "horizontal";
        height = 0.38;
      };

      # The image probe garbles the tmux pane title. Off means image widgets in
      # the infoview do not render.
      graphics.enabled = false;
    };
  };

  # nixvim would put nixpkgs' own Lean ahead of the user's PATH, hiding the one
  # that comes with Mathlib.
  dependencies.lean.enable = false;

  extraConfigLua = ''
    -- A Mathlib file in the Nix store has a lakefile above it, so lean.nvim
    -- would start a second server there (1.1 GB). Neovim reuses a client only
    -- for the same root, so a store file answers with the running client's own.
    do
      local upstream = vim.lsp.config.leanls.root_dir
      vim.lsp.config("leanls", {
        root_dir = function(bufnr, on_dir)
          if vim.startswith(vim.api.nvim_buf_get_name(bufnr), "/nix/store/") then
            local client = vim.lsp.get_clients({ name = "leanls" })[1]
            on_dir(client and client.root_dir)
          else
            upstream(bufnr, on_dir)
          end
        end,
      })
    end
  '';

  autoCmd = [
    {
      # The global treesitter indentexpr puts the cursor at column 0 after
      # `:= by`. Swap in lean.nvim's own once treesitter has attached.
      event = [ "FileType" ];
      pattern = [ "lean" ];
      callback.__raw = ''
        function(args)
          vim.schedule(function()
            if vim.api.nvim_buf_is_valid(args.buf) then
              vim.bo[args.buf].indentexpr = "v:lua.require('lean.indent').indentexpr()"
            end
          end)
        end
      '';
    }
    {
      # Neovim does not count a preview window when it decides whether `:q`
      # leaves, so `:q`, `:wq`, `:x` and `ZZ` quit as in any other file. Only one
      # window per tab may be one (E590), and lean.nvim's diff view opens a
      # second infoview window.
      event = [ "FileType" ];
      pattern = [ "leaninfo" ];
      callback.__raw = ''
        function()
          local taken = vim.iter(vim.api.nvim_tabpage_list_wins(0)):any(function(win)
            return vim.wo[win].previewwindow
          end)
          if not taken then
            vim.wo.previewwindow = true
          end
        end
      '';
    }
    {
      # lean.nvim fixes the infoview's height when a tab first opens it, and uses
      # it again on every toggle and diff view. On a screen that shrank since, a
      # phone with its keyboard up, that leaves the code 1 row. So its own
      # `__height` is kept in step with the screen, hidden infoview or not. One
      # already in step is left alone: the user may have resized it by hand.
      #
      # No window may move while the command-line window is open (E11). It is
      # still open at its CmdwinLeave, hence the schedule. On a small screen it
      # also takes rows from the infoview and does not give them back, so a
      # shorter infoview gets its height again there.
      event = [
        "VimResized"
        "TabEnter"
        "CmdwinLeave"
      ];
      callback.__raw = ''
        vim.schedule_wrap(function(args)
          local infoview = require("lean.infoview").get_current_infoview()
          if not infoview or vim.fn.getcmdwintype() ~= "" then
            return
          end
          -- Rounded up, as lean.nvim does.
          local height = math.ceil(require("lean.config")().infoview.height * vim.o.lines)
          local window = infoview.window
          local squeezed = args.event == "CmdwinLeave" and window and window:height() < height
          if infoview.__height ~= height or squeezed then
            infoview.__height = height
            if window then
              infoview:move_to_bottom()
            end
          end
        end)
      '';
    }
    {
      # A late lean.nvim error at exit is longer than a short screen. It opens a
      # "-- More --" prompt after the UI is gone, and Neovim hangs with Lean's
      # memory held. The buffer outlives a closed infoview and the client may
      # already be gone here, so either one means Lean was used.
      event = [ "VimLeavePre" ];
      callback.__raw = ''
        function()
          local has_infoview = vim.iter(vim.api.nvim_list_bufs()):any(function(buf)
            return vim.bo[buf].filetype == "leaninfo"
          end)
          if has_infoview or #vim.lsp.get_clients({ name = "leanls" }) > 0 then
            vim.o.more = false
          end
        end
      '';
    }
  ];
}
