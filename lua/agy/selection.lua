---@module 'agy.selection'
local M = {}

---@class AgySelectionPayload
---@field text string
---@field filePath string
---@field fileUrl string
---@field selection { start: { line: integer, character: integer }, ["end"]: { line: integer, character: integer }, isEmpty: boolean }

local state = {
  enabled = false,
  augroup = nil,
  current = nil, ---@type AgySelectionPayload|nil
  latest = nil, ---@type AgySelectionPayload|nil
}

---@param buf integer
---@return boolean
local function is_trackable_buffer(buf)
  if not (buf and vim.api.nvim_buf_is_valid(buf)) then
    return false
  end
  if vim.bo[buf].buftype ~= "" then
    return false
  end
  local name = vim.api.nvim_buf_get_name(buf)
  return name ~= nil and name ~= ""
end

---@return AgySelectionPayload|nil
local function snapshot_selection()
  local buf = vim.api.nvim_get_current_buf()
  if not is_trackable_buffer(buf) then
    return nil
  end
  local file_path = vim.api.nvim_buf_get_name(buf)
  local mode = vim.fn.mode()
  local is_visual = (mode == "v" or mode == "V" or mode == "\22")

  if is_visual then
    local vpos = vim.fn.getpos("v")
    local cpos = vim.fn.getpos(".")
    local s_line, s_col = vpos[2], vpos[3]
    local e_line, e_col = cpos[2], cpos[3]
    if s_line > e_line or (s_line == e_line and s_col > e_col) then
      s_line, e_line = e_line, s_line
      s_col, e_col = e_col, s_col
    end

    local lines = vim.api.nvim_buf_get_lines(buf, s_line - 1, e_line, false)
    local text = ""
    if #lines > 0 then
      if mode == "V" then
        text = table.concat(lines, "\n")
      else
        if #lines == 1 then
          text = lines[1]:sub(s_col, e_col)
        else
          lines[1] = lines[1]:sub(s_col)
          lines[#lines] = lines[#lines]:sub(1, e_col)
          text = table.concat(lines, "\n")
        end
      end
    end

    return {
      text = text,
      filePath = file_path,
      fileUrl = "file://" .. file_path,
      selection = {
        start = { line = s_line - 1, character = math.max(0, s_col - 1) },
        ["end"] = { line = e_line - 1, character = math.max(0, e_col) },
        isEmpty = text == "",
      },
    }
  end

  local cursor = vim.api.nvim_win_get_cursor(0)
  local line0 = cursor[1] - 1
  local col0 = cursor[2]
  return {
    text = "",
    filePath = file_path,
    fileUrl = "file://" .. file_path,
    selection = {
      start = { line = line0, character = col0 },
      ["end"] = { line = line0, character = col0 },
      isEmpty = true,
    },
  }
end

local function update()
  local snap = snapshot_selection()
  if snap then
    state.current = snap
    state.latest = snap
  end
end

function M.enable()
  if state.enabled then
    return
  end
  state.enabled = true
  state.augroup = vim.api.nvim_create_augroup("AgySelectionTracker", { clear = true })
  vim.api.nvim_create_autocmd({ "CursorMoved", "CursorMovedI", "ModeChanged", "BufEnter" }, {
    group = state.augroup,
    callback = function()
      pcall(update)
    end,
  })
  pcall(update)
end

function M.disable()
  state.enabled = false
  if state.augroup then
    pcall(vim.api.nvim_del_augroup_by_id, state.augroup)
    state.augroup = nil
  end
end

---@return AgySelectionPayload
function M.get_current_selection()
  local live = snapshot_selection()
  if live then
    state.current = live
    state.latest = live
    return live
  end
  return state.current
    or {
      text = "",
      filePath = "",
      fileUrl = "",
      selection = {
        start = { line = 0, character = 0 },
        ["end"] = { line = 0, character = 0 },
        isEmpty = true,
      },
    }
end

---@return AgySelectionPayload
function M.get_latest_selection()
  if state.latest then
    return state.latest
  end
  return M.get_current_selection()
end

---Resolve the current buffer path and 1-based start/end line range for `:AgySend`.
---@param line1? integer
---@param line2? integer
---@return string|nil file_path
---@return integer|nil start_line
---@return integer|nil end_line
---@return string|nil err
function M.resolve_visual_range(line1, line2)
  local buf = vim.api.nvim_get_current_buf()
  local file_path = vim.api.nvim_buf_get_name(buf)
  if not file_path or file_path == "" or vim.bo[buf].buftype ~= "" then
    return nil, nil, nil, "Current buffer is not a file on disk"
  end

  if line1 and line2 and line1 > 0 and line2 >= line1 then
    return file_path, line1, line2, nil
  end

  local mode = vim.fn.mode()
  if mode == "v" or mode == "V" or mode == "\22" then
    local l1 = vim.fn.line("v")
    local l2 = vim.fn.line(".")
    if l1 > l2 then
      l1, l2 = l2, l1
    end
    return file_path, l1, l2, nil
  end

  local m1 = vim.fn.line("'<")
  local m2 = vim.fn.line("'>")
  if m1 > 0 and m2 >= m1 then
    return file_path, m1, m2, nil
  end

  local cur = vim.fn.line(".")
  return file_path, cur, cur, nil
end

return M
