# Taps from a phone's terminal, which reach Neovim as mouse clicks. Not imported
# by default.nix: a host that wants them imports this file beside it, so the
# desktops' Neovim stays as it is.
let
  # A tap on a completion item applies it, as <CR> does on the selected one.
  applyItem = ''
    cmp.mapping(function(fallback)
      local mouse = vim.fn.getmousepos()
      if mouse.winid == 0 or vim.bo[vim.api.nvim_win_get_buf(mouse.winid)].filetype ~= "cmp_menu" then
        return fallback()
      end
      -- On the border around the items.
      if mouse.line == 0 then
        return
      end
      -- Once the keys that came with the tap are done: cmp inserts by feeding
      -- keys, and they would run after those of a second tap.
      vim.schedule(function()
        -- The first of two taps closed the menu.
        if not cmp.visible() then
          return
        end
        local select = { behavior = cmp.SelectBehavior.Select }
        if not cmp.get_selected_index() then
          cmp.select_next_item(select)
        end
        -- No move for a distance of 0: at an end of the list, cmp would wrap
        -- around to no selection.
        local distance = mouse.line - cmp.get_selected_index()
        select.count = math.abs(distance)
        if distance > 0 then
          cmp.select_next_item(select)
        elseif distance < 0 then
          cmp.select_prev_item(select)
        end
        cmp.confirm({ behavior = cmp.ConfirmBehavior.Replace })
      end)
    end, { "i" })
  '';
in
{
  plugins.cmp.settings = {
    mapping = {
      "<LeftMouse>" = applyItem;
      # The second of two quick taps on one cell.
      "<2-LeftMouse>" = applyItem;
    };
    # A window of its own, where a tap would take the cursor out of the file.
    window.completion.scrollbar = false;
  };

  autoCmd = [
    {
      # A tap on a "Try this" suggestion of Lean applies it. Drop this once
      # lean.nvim has a click of its own.
      #
      # On the release: at the press the current buffer is still the code.
      # And only for the tapped cell: a tap below the text or on the status row
      # leaves the cursor where it was, which may be on a suggestion.
      event = [ "FileType" ];
      pattern = [ "leaninfo" ];
      callback.__raw = ''
        function(args)
          vim.keymap.set("n", "<LeftRelease>", function()
            local mouse = vim.fn.getmousepos()
            local on_text = mouse.winid == vim.api.nvim_get_current_win()
              and vim.fn.screenpos(0, mouse.line, mouse.column).row == mouse.screenrow
            if not on_text then
              return
            end
            local line = vim.fn.getline(mouse.line)
            local label = line:find("[apply]", 1, true)
            -- None in a tab the goals were moved to.
            local infoview = require("lean.infoview").get_current_infoview()
            -- lean.nvim sets `loading` on every edit and clears it once it draws
            -- the new goals. Until then they show the old suggestion, whose range
            -- no longer fits the file.
            local up_to_date = infoview and not infoview.pin.loading
            if label and mouse.column >= label and mouse.column <= #line and up_to_date then
              -- Only the label takes lean.nvim's click, so the cursor goes there.
              -- The click is fed before the keys of a second tap, not after them.
              vim.api.nvim_win_set_cursor(0, { mouse.line, label })
              vim.api.nvim_feedkeys(vim.keycode("<Plug>(LeanInfoviewClick)"), "mi", false)
            end
          end, { buffer = args.buf, desc = "Apply the tapped suggestion" })
        end
      '';
    }
    {
      # A tap on the goals while typing would stay in insert mode, in a buffer
      # that cannot be edited.
      event = [ "BufEnter" ];
      callback.__raw = ''
        function(args)
          if vim.bo[args.buf].filetype == "leaninfo" then
            vim.cmd.stopinsert()
          end
        end
      '';
    }
  ];
}
