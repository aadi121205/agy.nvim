---@module 'agy.integrations'
local M = {}

local SUPPORTED_TREE_FTS = {
  snacks_picker_list = true,
  ["neo-tree"] = true,
  NvimTree = true,
  oil = true,
  minifiles = true,
  netrw = true,
}

---@param ft? string
---@return boolean
function M.is_tree_filetype(ft)
  return SUPPORTED_TREE_FTS[ft or vim.bo.filetype] == true
end

---Extract selected file(s) from Snacks explorer / picker (`snacks_picker_list`).
---@return string[] files
---@return string|nil err
local function get_snacks_selection()
  local ok, Snacks = pcall(require, "snacks")
  if not ok or not Snacks then
    return {}, "snacks.nvim not available"
  end
  local probe_ok, picker_mod, util_path = pcall(function()
    return Snacks.picker, Snacks.picker.util.path
  end)
  if not probe_ok or not picker_mod then
    return {}, "snacks.picker not available"
  end

  local pickers = picker_mod.get({ tab = true })
  if not pickers or #pickers == 0 then
    return {}, "No active Snacks picker found"
  end

  local cur_win = vim.api.nvim_get_current_win()
  local picker = pickers[#pickers]
  for _, p in ipairs(pickers) do
    local lw = p.list and p.list.win and p.list.win.win
    if lw == cur_win then
      picker = p
      break
    end
  end

  local ok_sel, items = pcall(function()
    return picker:selected({ fallback = true })
  end)
  if not ok_sel or type(items) ~= "table" then
    return {}, "Failed to read Snacks selection"
  end

  local files = {}
  for _, item in ipairs(items) do
    if item and type(item.file) == "string" then
      local path
      if type(util_path) == "function" then
        local pok, resolved = pcall(util_path, item)
        if pok and resolved then
          path = resolved
        end
      end
      if not path then
        path = (type(item.cwd) == "string" and item.cwd ~= "") and (item.cwd .. "/" .. item.file) or item.file
      end
      if path and (vim.fn.filereadable(path) == 1 or vim.fn.isdirectory(path) == 1) then
        files[#files + 1] = path
      end
    end
  end

  if #files == 0 then
    return {}, "No file found in Snacks picker selection"
  end
  return files, nil
end

---Extract selected file(s) from neo-tree.
---@param line1? integer
---@param line2? integer
---@return string[] files
---@return string|nil err
local function get_neotree_selection(line1, line2)
  local ok, manager = pcall(require, "neo-tree.sources.manager")
  if not ok then
    return {}, "neo-tree not available"
  end
  local state = manager.get_state("filesystem")
  if not state or not state.tree then
    return {}, "neo-tree filesystem state unavailable"
  end

  local files = {}
  if line1 and line2 and line2 >= line1 then
    local seen = {}
    for lnum = line1, line2 do
      local nok, node = pcall(function()
        return state.tree:get_node(lnum)
      end)
      if nok and node and node.path and not seen[node.path] and node.type ~= "message" then
        seen[node.path] = true
        files[#files + 1] = node.path
      end
    end
    if #files > 0 then
      return files, nil
    end
  end

  local nok, node = pcall(function()
    return state.tree:get_node()
  end)
  if nok and node and node.path and node.type ~= "message" then
    return { node.path }, nil
  end
  return {}, "No neo-tree node under cursor"
end

---Extract selected file(s) from nvim-tree.
---@return string[] files
---@return string|nil err
local function get_nvim_tree_selection()
  local ok, api = pcall(require, "nvim-tree.api")
  if not ok then
    return {}, "nvim-tree not available"
  end

  local files = {}
  local marks = api.marks and api.marks.list and api.marks.list() or nil
  if type(marks) == "table" and #marks > 0 then
    for _, mark in ipairs(marks) do
      if mark.absolute_path and mark.absolute_path ~= "" then
        files[#files + 1] = mark.absolute_path
      end
    end
    if #files > 0 then
      return files, nil
    end
  end

  local node = api.tree.get_node_under_cursor()
  if node and node.absolute_path and node.absolute_path ~= "" then
    return { node.absolute_path }, nil
  end
  return {}, "No nvim-tree node under cursor"
end

---Extract selected file(s) from oil.nvim.
---@param line1? integer
---@param line2? integer
---@return string[] files
---@return string|nil err
local function get_oil_selection(line1, line2)
  local ok, oil = pcall(require, "oil")
  if not ok then
    return {}, "oil.nvim not available"
  end
  local dir = oil.get_current_dir()
  if not dir then
    return {}, "Could not resolve oil directory"
  end

  local s = line1 or vim.fn.line(".")
  local e = line2 or s
  local files = {}
  for lnum = s, e do
    local entry = oil.get_entry_on_line(0, lnum)
    if entry and entry.name and entry.name ~= ".." then
      files[#files + 1] = dir .. entry.name
    end
  end
  if #files == 0 then
    return {}, "No oil entry selected"
  end
  return files, nil
end

---Extract selected file(s) from mini.files.
---@param line1? integer
---@param line2? integer
---@return string[] files
---@return string|nil err
local function get_minifiles_selection(line1, line2)
  local ok, MiniFiles = pcall(require, "mini.files")
  if not ok then
    return {}, "mini.files not available"
  end
  local s = line1 or vim.fn.line(".")
  local e = line2 or s
  local files = {}
  for lnum = s, e do
    local entry = MiniFiles.get_fs_entry(0, lnum)
    if entry and entry.path then
      files[#files + 1] = entry.path
    end
  end
  if #files == 0 then
    return {}, "No mini.files entry under cursor"
  end
  return files, nil
end

---Extract file under cursor from netrw.
---@return string[] files
---@return string|nil err
local function get_netrw_selection()
  local dir = vim.b.netrw_curdir or vim.fn.getcwd()
  local cfile = vim.fn.expand("<cfile>")
  if not cfile or cfile == "" or cfile == "./" or cfile == "../" then
    return {}, "No netrw entry under cursor"
  end
  local full = vim.fn.fnamemodify(dir .. "/" .. cfile, ":p")
  return { full }, nil
end

---Get selected file path(s) from the active explorer/picker buffer.
---@param line1? integer
---@param line2? integer
---@return string[]|nil files
---@return string|nil err
function M.get_selected_files_from_tree(line1, line2)
  local ft = vim.bo.filetype
  if ft == "snacks_picker_list" then
    return get_snacks_selection()
  elseif ft == "neo-tree" then
    return get_neotree_selection(line1, line2)
  elseif ft == "NvimTree" then
    return get_nvim_tree_selection()
  elseif ft == "oil" then
    return get_oil_selection(line1, line2)
  elseif ft == "minifiles" then
    return get_minifiles_selection(line1, line2)
  elseif ft == "netrw" then
    return get_netrw_selection()
  end
  return nil, "Not in a supported file explorer buffer (filetype: " .. tostring(ft) .. ")"
end

return M
