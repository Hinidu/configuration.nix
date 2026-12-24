-- Review the supplied commits in order, comparing each to its own parent.
local api = vim.api
local script = debug.getinfo(1, "S").source:sub(2)
local ask = dofile(vim.fn.fnamemodify(script, ":h") .. "/question.lua")
local namespace = api.nvim_create_namespace("BranchMessages")

local function git(root, args)
  local command = { "git", "-C", root }
  vim.list_extend(command, args)
  local result = vim.system(command):wait()
  assert(result.code == 0, result.stderr)
  return vim.split(result.stdout, "\0", { plain = true, trimempty = true })
end

local function history(root, revisions)
  -- Read the messages in one process, even on a long branch.
  local args = { "log", "--no-walk=unsorted", "-z", "--format=%H %P%n%B" }
  vim.list_extend(args, revisions)
  table.insert(args, "--")
  local records = git(root, args)
  local commits = {}
  for index, record in ipairs(records) do
    local header, message = record:match("^([^\n]+)\n(.*)$")
    local hash, parent = header:match("^(%x+) (%x*)")
    local commit = {
      hash = hash, parent = parent, index = index,
      message = vim.split(vim.trim(message), "\n"),
    }
    assert(hash == revisions[index], "Git returned a different commit")
    commits[index] = commit
  end
  assert(#commits == #revisions and #commits > 0, "Missing review commits")
  return commits
end

local function changes(root, older, newer)
  local args = older == ""
    and { "diff-tree", "--root", "--no-commit-id", "-r", newer }
    or { "diff", older, newer }
  vim.list_extend(args, { "--name-status", "-z", "--no-renames", "--" })
  local fields = git(root, args)
  local files = {}
  for index = 1, #fields, 2 do
    local status, path = fields[index], fields[index + 1]
    assert(path and status:match("^[MADT]$"), "Invalid Git change: " .. status)
    table.insert(files, { status = status, path = path })
  end
  return files
end

local function open(root, branch, resume)
  local commits = history(root, branch.commits)
  local tab = api.nvim_get_current_tabpage()
  local window, list = api.nvim_get_current_win(), api.nvim_get_current_buf()
  vim.bo.buftype = "nofile"
  vim.bo.bufhidden = "wipe"
  vim.bo.swapfile = false
  vim.wo.cursorline = true
  local label = (branch.target or "session") .. "..."
    .. commits[#commits].hash:sub(1, 7)
  api.nvim_buf_set_name(list, "review://" .. list .. "/" .. label)

  local panes = {}
  local selected, files, chosen, older, newer
  local expanded = not resume or resume.expanded

  local function render(row)
    vim.t[tab].review_position = {
      index = selected.index, row = chosen or 0, expanded = expanded,
    }
    local lines, highlights = {}, {}
    for _, file in ipairs(files) do
      table.insert(lines, file.status .. "\t" .. vim.fn.strtrans(file.path))
    end
    if #files == 0 then table.insert(lines, "No changes") end
    table.insert(lines, "")
    local title = ("Commit %d/%d"):format(selected.index, #commits)
    if chosen then
      title = title .. " · " .. vim.fn.strtrans(files[chosen].path)
    end
    local toggle = expanded and "   m collapse" or "   m expand"
    table.insert(lines, title .. toggle
      .. "   Ctrl-p/n files   [ ] commits   Space q ask")
    highlights[#lines] = "Title"
    local subject = selected.message[1] or ""
    table.insert(lines, selected.hash:sub(1, 7) .. " " .. subject)
    highlights[#lines] = "Function"
    if expanded then
      for index = 2, #selected.message do
        local text = selected.message[index]
        if not text:match("^Co%-authored%-by:") then
          table.insert(lines, "    " .. text)
        end
      end
    end
    local target = row or api.nvim_win_get_cursor(window)[1]
    vim.bo[list].modifiable = true
    api.nvim_buf_set_lines(list, 0, -1, false, lines)
    vim.bo[list].modifiable = false
    vim.bo[list].modified = false
    api.nvim_buf_clear_namespace(list, namespace, 0, -1)
    for number, group in pairs(highlights) do
      api.nvim_buf_set_extmark(list, namespace, number - 1, 0, {
        end_col = #lines[number], hl_group = group,
      })
    end
    if chosen then
      local limit = math.floor(vim.o.lines * 0.45)
      api.nvim_win_set_height(window, math.min(#lines, limit))
    end
    api.nvim_win_set_cursor(window, { math.min(target, #lines), 0 })
    api.nvim_win_call(window, function()
      if target <= api.nvim_win_get_height(window) then
        vim.fn.winrestview({ topline = 1 })
      end
    end)
  end

  local function clear()
    for pane, buffer in pairs(panes) do
      if api.nvim_win_is_valid(pane)
          and api.nvim_win_get_buf(pane) == buffer then
        api.nvim_win_close(pane, false)
      end
    end
    panes, chosen = {}, nil
    api.nvim_set_current_win(window)
  end

  local open_file
  local function select_commit(commit, row)
    clear()
    selected = commit
    older, newer = commit.parent, commit.hash
    files = changes(root, older, newer)
    if files[row] then
      open_file(row)
    else
      render(1)
    end
  end

  local function hint(message)
    api.nvim_echo({ { message, "WarningMsg" } }, false, {})
  end

  local function move_file(step)
    if #files == 0 then return hint("No files in this commit") end
    local row = chosen
    if api.nvim_get_current_win() == window then
      row = vim.fn.line(".")
      if row > #files then row = step > 0 and 0 or #files + 1 end
    end
    if not files[row + step] then
      return hint(step > 0 and "Already at the last file"
        or "Already at the first file")
    end
    open_file(row + step)
  end

  local function move_commit(step)
    local next_commit = commits[selected.index + step]
    if not next_commit then
      return hint(step > 0 and "Already at the last commit"
        or "Already at the first commit")
    end
    select_commit(next_commit, 1)
  end

  local function navigation(buffer)
    local function map(key, action)
      vim.keymap.set("n", key, action, { buffer = buffer })
    end
    map("<C-n>", function() move_file(1) end)
    map("<C-p>", function() move_file(-1) end)
    map("]", function() move_commit(1) end)
    map("[", function() move_commit(-1) end)
    map("m", function()
      expanded = not expanded
      render()
    end)
  end

  local function remember(pane, revision)
    local buffer = api.nvim_win_get_buf(pane)
    panes[pane] = buffer
    navigation(buffer)
    local commit, path = selected.hash, files[chosen].path
    vim.keymap.set("x", "<leader>q", function()
      ask(root, commit, revision, path)
    end, { buffer = buffer, desc = "Ask Codex about selection" })
    vim.keymap.set("n", "q", function()
      clear()
      render()
    end, { buffer = buffer })
  end

  open_file = function(row)
    local file = files[row]
    if not file then return end
    clear()
    chosen = row
    vim.cmd("belowright new")
    local revision = file.status == "D" and older or newer
    vim.cmd("Gedit " .. vim.fn.fnameescape(revision .. ":" .. file.path))
    local right = api.nvim_get_current_win()
    remember(right, revision)
    if file.status == "M" or file.status == "T" then
      vim.cmd("leftabove vertical Gdiffsplit! " .. older)
      vim.cmd("wincmd h")
      remember(api.nvim_get_current_win(), older)
      api.nvim_set_current_win(right)
    end
    render(row)
  end

  navigation(list)
  local function open_selected()
    open_file(vim.fn.line("."))
  end
  vim.keymap.set("n", "dd", open_selected, { buffer = list })
  vim.keymap.set("n", "<CR>", open_selected, { buffer = list })
  local index = resume and resume.index or branch.start or 1
  select_commit(assert(commits[index], "Invalid review index"),
                resume and resume.row or 1)
end

return open
