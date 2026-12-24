-- This instance belongs to one Codex thread. Keep the user's splits and
-- selected tab when the agent adds another repository or refreshes a review.
local api = vim.api

local script = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p")
local open_branch = dofile(vim.fn.fnamemodify(script, ":h") .. "/branch.lua")

local function add_tab(root, branch, first, resume)
  if not first then
    vim.cmd("tablast")
    vim.cmd("tabnew")
  end
  vim.cmd.tcd(vim.fn.fnameescape(root))
  if branch then
    open_branch(root, branch, resume)
    vim.t.review_branch = branch
  else
    vim.cmd.Git()
    vim.cmd.only()
  end
  vim.t.review_root = root
end

local function sync()
  local state = vim.env.REVIEW_STATE
  local roots, branches = {}, {}
  if vim.fn.filereadable(state) == 1 then
    local registry = vim.json.decode(vim.fn.readfile(state)[1])
    roots, branches = registry.roots, registry.branches
  end

  local selected = api.nvim_get_current_tabpage()
  local opened, finished, positions = {}, {}, {}
  for _, tab in ipairs(api.nvim_list_tabpages()) do
    local root = vim.t[tab].review_root
    if root then
      if vim.tbl_contains(roots, root)
          and vim.deep_equal(vim.t[tab].review_branch, branches[root]) then
        opened[root] = tab
      else
        local previous = vim.t[tab].review_branch
        local current = branches[root]
        -- Rebasing replaces hashes but keeps the order within a session.
        if previous and current and not previous.target and not current.target
            and #previous.commits == #current.commits then
          positions[root] = vim.t[tab].review_position
        end
        -- Scratch buffers are not reported as modified by getbufinfo().
        for _, window in ipairs(api.nvim_tabpage_list_wins(tab)) do
          if vim.b[api.nvim_win_get_buf(window)].review_question then
            return "Send or cancel the review question before refreshing"
          end
        end
        table.insert(finished, tab)
      end
    end
  end

  -- A hidden buffer might be the only copy of a user's changes.
  if #finished > 0 and #vim.fn.getbufinfo({ bufmodified = 1 }) > 0 then
    return "Unsaved changes, save them before finishing the review"
  end

  local selected_root = vim.t.review_root
  for _, root in ipairs(roots) do
    if not opened[root] then
      local first = not next(opened) and #finished == 0
      add_tab(root, branches[root], first, positions[root])
      opened[root] = api.nvim_get_current_tabpage()
    end
  end
  api.nvim_set_current_tabpage(opened[selected_root] or selected)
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
_G.sync_commit_review = sync
sync()
vim.fn.serverstart(vim.env.REVIEW_SOCKET)
