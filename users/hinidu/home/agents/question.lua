local api = vim.api

local function prompt(root, context)
  local buffer = api.nvim_create_buf(false, true)
  vim.b[buffer].review_question = true
  vim.bo[buffer].bufhidden = "wipe"
  local width = math.min(76, vim.o.columns - 4)
  local window = api.nvim_open_win(buffer, true, {
    relative = "editor", width = width, height = 3,
    row = math.floor((vim.o.lines - 5) / 2),
    col = math.floor((vim.o.columns - width) / 2),
    border = "rounded", title = " Ask Codex ", style = "minimal",
    footer = " Enter send · Esc cancel ",
  })
  vim.wo[window].winhighlight = "NormalFloat:Normal,FloatBorder:Normal"
  vim.wo[window].wrap = true
  local sending = false
  local function close()
    if api.nvim_get_current_win() == window then vim.cmd.stopinsert() end
    api.nvim_win_close(window, true)
  end

  local function submit()
    if sending then return end
    local lines = api.nvim_buf_get_lines(buffer, 0, -1, false)
    local question = vim.trim(table.concat(lines, "\n"))
    if question == "" then return end
    sending = true
    vim.bo[buffer].modifiable = false
    vim.cmd.stopinsert()
    api.nvim_win_set_config(window, { title = " Sending… " })
    local function done(result)
      if result.code == 0 then
        if api.nvim_win_is_valid(window) then close() end
        api.nvim_echo({ { "Question sent to Codex" } }, false, {})
      else
        if api.nvim_win_is_valid(window) then
          sending = false
          vim.bo[buffer].modifiable = true
          api.nvim_win_set_config(window, { title = " Ask Codex " })
          if api.nvim_get_current_win() == window then vim.cmd.startinsert() end
        end
        local reason = vim.trim(result.stderr or "")
        if reason == "" then reason = "Check Codex before retrying" end
        api.nvim_echo({ { reason, "ErrorMsg" } }, false, {})
      end
    end
    local ok, err = pcall(vim.system, { "agents-review", "ask" }, {
      cwd = root,
      stdin = question .. "\n\n" .. context, text = true, timeout = 10000,
    }, vim.schedule_wrap(done))
    if not ok then done({ code = 1, stderr = err }) end
  end

  local options = { buffer = buffer, nowait = true }
  vim.keymap.set({ "i", "n" }, "<CR>", submit, options)
  vim.keymap.set({ "i", "n" }, "<Esc>", function()
    if not sending then close() end
  end, options)
  vim.cmd.startinsert()
end

return function(root, commit, revision, path)
  local anchor, cursor = vim.fn.getpos("v"), vim.fn.getpos(".")
  local lines = vim.fn.getregion(anchor, cursor, {
    type = vim.fn.mode(), exclusive = vim.o.selection == "exclusive",
  })
  local first = math.min(anchor[2], cursor[2])
  local location = path .. ":" .. first
  if #lines > 1 then location = location .. "-" .. (first + #lines - 1) end
  local side = revision == commit and "commit" or "parent"
  local code = table.concat(lines, "\n")
  local fence = "```"
  while code:find(fence, 1, true) do fence = fence .. "`" end
  local context = {
    "Repository: " .. root, "Review commit: " .. commit,
    "Selection (" .. side .. " " .. revision .. "): " .. location,
    fence, code, fence,
  }
  vim.cmd("normal! " .. vim.keycode("<Esc>"))
  prompt(root, table.concat(context, "\n"))
end
