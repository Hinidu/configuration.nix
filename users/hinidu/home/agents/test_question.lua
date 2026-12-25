-- Drive the visual mapping against real Fugitive buffers, without contacting
-- any running Codex session.
return function(press)
  local api = vim.api
  local original = api.nvim_get_current_win()
  local sent, complete
  local system = vim.system
  vim.system = function(command, options, callback)
    assert(vim.deep_equal(command, { "agents-review", "ask" }))
    sent, complete = options.stdin, callback
  end
  local function prompt(keys)
    press(keys .. "<Space>q")
    assert(api.nvim_win_get_config(0).relative == "editor")
    assert(vim.wo.winhighlight:find("NormalFloat:Normal", 1, true))
    assert(vim.wo.winhighlight:find("FloatBorder:Normal", 1, true))
    vim.cmd.stopinsert()
  end
  prompt("gg0v2l")
  press("<Esc>")
  assert(not sent and api.nvim_get_current_win() == original)

  prompt("gg0v2l")
  api.nvim_set_current_line("Зачем?")
  local state = vim.env.REVIEW_STATE
  vim.env.REVIEW_STATE = state .. ".absent"
  assert(sync_commit_review():find("question"))
  vim.env.REVIEW_STATE = state
  press("<CR>")
  assert(sent:find("Зачем?", 1, true))
  assert(sent:find(vim.t.review_branch.commits[1], 1, true))
  assert(sent:find(vim.t.review_root, 1, true))
  assert(sent:find("a file:1", 1, true))
  assert(sent:find("\naft\n", 1, true))
  complete({ code = 1, stderr = "Offline" })
  complete = nil
  assert(vim.wait(500, function()
    return vim.bo.modifiable
  end), "Question did not become editable after a failed send")
  assert(api.nvim_get_current_line() == "Зачем?")
  press("<CR>")
  assert(complete, "Retry did not send the question")
  complete({ code = 0 })
  assert(vim.wait(500, function()
    return api.nvim_get_current_win() == original
  end))

  vim.cmd("wincmd h")
  prompt("ggV")
  api.nvim_set_current_line("Before?")
  press("<CR>")
  assert(sent:find("\nbefore\n", 1, true))
  assert(sent:find("parent", 1, true))
  complete({ code = 0 })
  assert(vim.wait(500, function()
    return api.nvim_win_get_config(0).relative == ""
  end))
  vim.cmd("wincmd l")
  vim.system = system
end
