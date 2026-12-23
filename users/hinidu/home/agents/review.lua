-- This instance belongs to one Codex thread. Keep the user's splits and
-- selected tab when the agent adds another repository or refreshes a review.
local api = vim.api

local function add_tab(root, first)
  if not first then
    vim.cmd("tablast")
    vim.cmd("tabnew")
  end
  vim.cmd.tcd(vim.fn.fnameescape(root))
  vim.cmd.Git()
  vim.cmd.only()
  vim.t.review_root = root
end

local function sync()
  local state = vim.env.REVIEW_STATE
  local roots = {}
  if vim.fn.filereadable(state) == 1 then
    roots = vim.json.decode(vim.fn.readfile(state)[1])
  end

  local selected = api.nvim_get_current_tabpage()
  local opened, finished = {}, {}
  for _, tab in ipairs(api.nvim_list_tabpages()) do
    local root = vim.t[tab].review_root
    if root then
      opened[root] = true
      if not vim.tbl_contains(roots, root) then
        table.insert(finished, tab)
      end
    end
  end

  -- A hidden buffer might be the only copy of a user's changes.
  if #finished > 0 and #vim.fn.getbufinfo({ bufmodified = 1 }) > 0 then
    return "Unsaved changes, save them before finishing the review"
  end

  for _, root in ipairs(roots) do
    if not opened[root] then
      add_tab(root, not next(opened))
      opened[root] = true
    end
  end
  api.nvim_set_current_tabpage(selected)
  for _, tab in ipairs(finished) do
    if #api.nvim_list_tabpages() == 1 then
      -- Let the RPC reply reach the client before exiting.
      vim.schedule(function() vim.cmd("qall") end)
      return "ok"
    end
    vim.cmd("tabclose " .. api.nvim_tabpage_get_number(tab))
  end
  vim.cmd("checktime")
  vim.fn["fugitive#DidChange"]()
  return "ok"
end

_G.sync_review = sync
sync()
vim.fn.serverstart(vim.env.REVIEW_SOCKET)
