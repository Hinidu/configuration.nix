-- Render an immutable pair of revisions in the current repository tab.
local api = vim.api
local namespace = api.nvim_create_namespace("BranchMessages")

local function git(root, args)
  local command = { "git", "-C", root }
  vim.list_extend(command, args)
  local result = vim.system(command):wait()
  assert(result.code == 0, result.stderr)
  return vim.split(result.stdout, "\0", { plain = true, trimempty = true })
end

local function history(root, range)
  -- Read the messages in one process, even on a long branch.
  local records = git(root, {
    "log", "--reverse", "-z", "--format=%H %P%n%B", range, "--",
  })
  local commits, by_hash = {}, {}
  for index, record in ipairs(records) do
    local header, message = record:match("^([^\n]+)\n(.*)$")
    local hash, parent = header:match("^(%x+) (%x*)")
    local commit = {
      hash = hash, parent = parent, index = index,
      message = vim.split(vim.trim(message), "\n"),
    }
    commits[index], by_hash[hash] = commit, commit
  end
  return commits, by_hash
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

local function open(root, branch)
  local range = branch.base .. ".." .. branch.tip
  local commits, by_hash = history(root, range)
  local window, list = api.nvim_get_current_win(), api.nvim_get_current_buf()
  vim.bo.buftype = "nofile"
  vim.bo.bufhidden = "wipe"
  vim.bo.swapfile = false
  vim.wo.cursorline = true
  local label = branch.target .. "..." .. branch.tip:sub(1, 7)
  api.nvim_buf_set_name(list, "review://" .. list .. "/" .. label)

  local panes, commit_at = {}, {}
  local selected, files, chosen, older, newer
  local expanded, branch_line, branch_commit = true, 1, nil

  local function visible_commits()
    if selected then return { selected } end
    if not chosen then return commits end
    local hashes = git(root, {
      "--literal-pathspecs", "log", "-z", "--reverse", "--format=%H",
      range, "--", files[chosen].path,
    })
    local relevant = {}
    for _, hash in ipairs(hashes) do
      local commit = assert(by_hash[hash], "Unknown commit " .. hash)
      table.insert(relevant, commit)
    end
    return relevant
  end

  local function render(row)
    local lines, highlights = {}, {}
    commit_at = {}
    for _, file in ipairs(files) do
      table.insert(lines, file.status .. "\t" .. vim.fn.strtrans(file.path))
    end
    if #files == 0 then table.insert(lines, "Нет изменений") end
    table.insert(lines, "")
    local title = selected
      and ("Коммит %d/%d"):format(selected.index, #commits)
      or "Вся ветка"
    if chosen then
      title = title .. " · " .. vim.fn.strtrans(files[chosen].path)
    end
    local toggle = expanded and "   m свернуть" or "   m раскрыть"
    table.insert(lines, title .. toggle
      .. "   Ctrl-p/n файлы   [ ] коммиты   BS вся ветка")
    highlights[#lines] = "Title"
    for _, commit in ipairs(visible_commits()) do
      local subject = commit.message[1] or ""
      table.insert(lines, commit.hash:sub(1, 7) .. " " .. subject)
      highlights[#lines] = "Function"
      commit_at[#lines] = commit
      if not selected and branch_commit == commit then
        row, branch_commit = #lines, nil
      end
      if expanded then
        for index = 2, #commit.message do
          local text = commit.message[index]
          if not text:match("^Co%-authored%-by:") then
            table.insert(lines, "    " .. text)
            commit_at[#lines] = commit
          end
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
    panes, chosen, expanded = {}, nil, true
    api.nvim_set_current_win(window)
  end

  local open_file
  local function select_commit(commit)
    if files and selected == commit then return end
    if files and not selected then
      branch_line = api.nvim_win_get_cursor(window)[1]
      branch_commit = commit_at[branch_line]
    end
    clear()
    selected = commit
    older = commit and commit.parent or branch.base
    newer = commit and commit.hash or branch.tip
    files = changes(root, older, newer)
    if commit and files[1] then
      open_file(1)
    else
      render(commit and 1 or branch_line)
    end
  end

  local function move_file(step)
    local row = chosen
    if api.nvim_get_current_win() == window then
      row = vim.fn.line(".")
      if row > #files then row = step > 0 and 0 or #files + 1 end
    end
    open_file(row + step)
  end

  local function move_commit(step)
    local start = step > 0 and 0 or #commits + 1
    local index = selected and selected.index or start
    local next_commit = commits[index + step]
    if next_commit then select_commit(next_commit) end
  end

  local function navigation(buffer)
    local function map(key, action)
      vim.keymap.set("n", key, action, { buffer = buffer })
    end
    map("<C-n>", function() move_file(1) end)
    map("<C-p>", function() move_file(-1) end)
    map("]", function() move_commit(1) end)
    map("[", function() move_commit(-1) end)
    map("<BS>", function() select_commit(nil) end)
    map("m", function()
      expanded = not expanded
      render()
    end)
  end

  local function remember(pane)
    local buffer = api.nvim_win_get_buf(pane)
    panes[pane] = buffer
    navigation(buffer)
    vim.keymap.set("n", "q", function()
      clear()
      render()
    end, { buffer = buffer })
  end

  open_file = function(row)
    local file = files[row]
    if not file then return end
    clear()
    chosen, expanded = row, false
    vim.cmd("belowright new")
    local revision = file.status == "D" and older or newer
    vim.cmd("Gedit " .. vim.fn.fnameescape(revision .. ":" .. file.path))
    local right = api.nvim_get_current_win()
    remember(right)
    if file.status == "M" or file.status == "T" then
      vim.cmd("leftabove vertical Gdiffsplit! " .. older)
      vim.cmd("wincmd h")
      remember(api.nvim_get_current_win())
      api.nvim_set_current_win(right)
    end
    render(row)
  end

  navigation(list)
  vim.keymap.set("n", "dd", function()
    open_file(vim.fn.line("."))
  end, { buffer = list })
  vim.keymap.set("n", "<CR>", function()
    local row = vim.fn.line(".")
    if commit_at[row] then select_commit(commit_at[row]) else open_file(row) end
  end, { buffer = list })
  select_commit(commits[1])
end

return open
