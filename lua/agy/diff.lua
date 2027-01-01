---@module 'agy.diff'
local M = {}

local logger = require("agy.logger")
local terminal = require("agy.terminal")

---@class AgyDiffSession
---@field id string
---@field file_path string
---@field is_new_file boolean
---@field orig_buf integer
---@field orig_win integer
---@field prop_buf integer
---@field prop_win integer
---@field tabpage integer|nil
---@field opened_new_tab boolean
---@field resolved boolean
---@field on_resolve fun(result: { accepted: boolean, content?: string, message: string })

---@type AgyDiffSession[]
local sessions = {}
local diff_counter = 0

local IGNORED_EDITOR_FTS = {
  agy = true,
  claudecode = true,
  snacks_terminal = true,
  snacks_picker_list = true,
  snacks_layout_box = true,
  snacks_dashboard = true,
  ["neo-tree"] = true,
  NvimTree = true,
  oil = true,
  minifiles = true,
  qf = true,
}

---@param name string
---@param data table
local function fire_event(name, data)
  pcall(vim.api.nvim_exec_autocmds, "User", { pattern = name, data = data, modeline = false })
end

---Find a suitable main code editing window in the active tabpage.
---@return integer|nil
local function find_editor_window()
  local cur_tab = vim.api.nvim_get_current_tabpage()
  for _, win in ipairs(vim.api.nvim_tabpage_list_wins(cur_tab)) do
    local wcfg = vim.api.nvim_win_get_config(win)
    local is_float = wcfg.relative and wcfg.relative ~= ""
    if not is_float then
      local buf = vim.api.nvim_win_get_buf(win)
      local bt = vim.bo[buf].buftype
      local ft = vim.bo[buf].filetype
      if bt == "" and not IGNORED_EDITOR_FTS[ft] and not vim.b[buf].agy_diff_proposed then
        return win
      end
    end
  end
  return nil
end

---@param text string
---@return string[]
local function split_lines(text)
  if text == "" then
    return { "" }
  end
  local normalized = text:gsub("\r\n", "\n")
  -- Preserve exact lines without adding an extra trailing blank line when file ends with \n
  if normalized:sub(-1) == "\n" then
    normalized = normalized:sub(1, -2)
  end
  return vim.split(normalized, "\n", { plain = true })
end

---@param buf integer
---@return string
local function get_buffer_text(buf)
  local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  local eol = vim.bo[buf].endofline ~= false
  local body = table.concat(lines, "\n")
  if eol and #lines > 0 and not (#lines == 1 and lines[1] == "") then
    body = body .. "\n"
  end
  return body
end

---@param session AgyDiffSession
---@param agy_state table
---@param accepted boolean
---@param reason? string
local function finalize_session(session, agy_state, accepted, reason)
  if session.resolved then
    return
  end
  session.resolved = true

  for i, s in ipairs(sessions) do
    if s.id == session.id then
      table.remove(sessions, i)
      break
    end
  end

  local final_content = nil
  if accepted and vim.api.nvim_buf_is_valid(session.prop_buf) then
    final_content = get_buffer_text(session.prop_buf)
    local dir = vim.fn.fnamemodify(session.file_path, ":h")
    pcall(vim.fn.mkdir, dir, "p")
    local f, err = io.open(session.file_path, "wb")
    if f then
      f:write(final_content)
      f:close()
    else
      logger.error("diff", "Failed to write accepted diff to " .. session.file_path .. ": " .. tostring(err))
    end
  end

  -- Turn off diff mode on original window/buffer
  if session.orig_win and vim.api.nvim_win_is_valid(session.orig_win) then
    vim.api.nvim_win_call(session.orig_win, function()
      pcall(vim.cmd, "diffoff")
    end)
  end

  -- Update or reload original buffer if accepted
  if accepted then
    if session.is_new_file then
      if session.orig_win and vim.api.nvim_win_is_valid(session.orig_win) then
        vim.api.nvim_win_call(session.orig_win, function()
          pcall(vim.cmd, "edit! " .. vim.fn.fnameescape(session.file_path))
        end)
      end
      if session.orig_buf and vim.api.nvim_buf_is_valid(session.orig_buf) and vim.bo[session.orig_buf].buftype ~= "" then
        pcall(vim.api.nvim_buf_delete, session.orig_buf, { force = true })
      end
    elseif session.orig_buf and vim.api.nvim_buf_is_valid(session.orig_buf) then
      pcall(function()
        vim.api.nvim_buf_call(session.orig_buf, function()
          vim.cmd("edit!")
        end)
      end)
    end
  end

  -- Close proposed diff window and wipe scratch buffer
  if session.prop_win and vim.api.nvim_win_is_valid(session.prop_win) then
    if #vim.api.nvim_list_wins() > 1 then
      pcall(vim.api.nvim_win_close, session.prop_win, true)
    end
  end
  if session.prop_buf and vim.api.nvim_buf_is_valid(session.prop_buf) then
    pcall(vim.api.nvim_buf_delete, session.prop_buf, { force = true })
  end

  -- Handle rejected new-file placeholder cleanup
  if not accepted and session.is_new_file then
    local reject_policy = (agy_state.config.diff_opts and agy_state.config.diff_opts.on_new_file_reject) or "keep_empty"
    if reject_policy == "close_window" and session.orig_win and vim.api.nvim_win_is_valid(session.orig_win) then
      if #vim.api.nvim_list_wins() > 1 then
        pcall(vim.api.nvim_win_close, session.orig_win, true)
      end
    end
    if session.orig_buf and vim.api.nvim_buf_is_valid(session.orig_buf) and vim.bo[session.orig_buf].buftype ~= "" then
      pcall(vim.api.nvim_buf_delete, session.orig_buf, { force = true })
    end
  end

  if session.opened_new_tab and session.tabpage and vim.api.nvim_tabpage_is_valid(session.tabpage) then
    if #vim.api.nvim_list_tabpages() > 1 then
      local tabnr = vim.api.nvim_tabpage_get_number(session.tabpage)
      pcall(vim.cmd, tostring(tabnr) .. "tabclose")
    end
  end

  terminal.resize_for_diff(agy_state, "idle")
  fire_event("AgyDiffClosed", {
    file_path = session.file_path,
    accepted = accepted,
    reason = reason or (accepted and "accepted" or "rejected"),
  })

  local rel = vim.fn.fnamemodify(session.file_path, ":~:.")
  if accepted then
    logger.info("diff", "Accepted diff for " .. rel)
    session.on_resolve({
      accepted = true,
      content = final_content,
      message = "User accepted proposed changes for " .. session.file_path,
    })
  else
    logger.info("diff", "Rejected diff for " .. rel)
    session.on_resolve({
      accepted = false,
      message = "User rejected proposed changes for " .. session.file_path,
    })
  end
end

---Open a native Neovim diff view for `file_path` vs `new_contents` and invoke `on_resolve`
---once the user accepts (`<leader>aa` / `:AgyDiffAccept` / `:w`) or denies (`<leader>ad` / `:AgyDiffDeny` / `:q`).
---@param agy_state table
---@param params { file_path: string, new_contents: string, tab_name?: string }
---@param on_resolve fun(result: { accepted: boolean, content?: string, message: string })
function M.open_diff(agy_state, params, on_resolve)
  local abs_path = vim.fn.fnamemodify(params.file_path, ":p")
  local new_contents = params.new_contents or ""
  local dcfg = agy_state.config.diff_opts or {}

  -- Close any existing pending diff for the exact same file first
  for i = #sessions, 1, -1 do
    if sessions[i].file_path == abs_path then
      finalize_session(sessions[i], agy_state, false, "superseded")
    end
  end

  diff_counter = diff_counter + 1
  local session_id = string.format("diff-%d", diff_counter)
  local term_win = terminal.get_active_winid()
  local was_in_term = term_win ~= nil and vim.api.nvim_get_current_win() == term_win

  local opened_new_tab = false
  local target_tab = nil
  local orig_win = nil

  if dcfg.open_in_new_tab then
    vim.cmd("tabnew")
    opened_new_tab = true
    target_tab = vim.api.nvim_get_current_tabpage()
    orig_win = vim.api.nvim_get_current_win()
  else
    orig_win = find_editor_window()
    if orig_win then
      vim.api.nvim_set_current_win(orig_win)
    else
      -- Only terminal/sidebar windows exist; create an editor split to the left of Agy
      vim.cmd("topleft vsplit")
      orig_win = vim.api.nvim_get_current_win()
    end
  end

  local is_new_file = vim.fn.filereadable(abs_path) ~= 1
  local orig_buf
  local ft = vim.filetype.match({ filename = abs_path }) or ""

  if is_new_file then
    orig_buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_lines(orig_buf, 0, -1, false, {})
    vim.bo[orig_buf].buftype = "nofile"
    vim.bo[orig_buf].modifiable = false
    vim.bo[orig_buf].bufhidden = "wipe"
    if ft ~= "" then
      vim.bo[orig_buf].filetype = ft
    end
    pcall(vim.api.nvim_buf_set_name, orig_buf, string.format("agy-diff://original/%s/%s", session_id, abs_path))
    vim.api.nvim_win_set_buf(orig_win, orig_buf)
  else
    vim.cmd("edit " .. vim.fn.fnameescape(abs_path))
    orig_buf = vim.api.nvim_get_current_buf()
    if ft == "" then
      ft = vim.bo[orig_buf].filetype
    end
  end

  vim.cmd("diffthis")

  -- Create proposed split
  local split_cmd = (dcfg.layout == "horizontal") and "rightbelow split" or "rightbelow vsplit"
  vim.cmd(split_cmd)
  local prop_win = vim.api.nvim_get_current_win()
  local prop_buf = vim.api.nvim_create_buf(false, true)

  local rel_label = vim.fn.fnamemodify(abs_path, ":~:.")
  local buf_name = string.format("agy-diff://proposed/%s/%s", session_id, rel_label)
  pcall(vim.api.nvim_buf_set_name, prop_buf, buf_name)

  vim.api.nvim_buf_set_lines(prop_buf, 0, -1, false, split_lines(new_contents))
  vim.bo[prop_buf].buftype = "acwrite"
  vim.bo[prop_buf].bufhidden = "hide"
  vim.bo[prop_buf].swapfile = false
  vim.bo[prop_buf].modified = false
  if ft ~= "" then
    vim.bo[prop_buf].filetype = ft
  end
  vim.b[prop_buf].agy_diff_proposed = true
  vim.b[prop_buf].agy_diff_id = session_id

  vim.api.nvim_win_set_buf(prop_win, prop_buf)
  vim.cmd("diffthis")

  ---@type AgyDiffSession
  local session = {
    id = session_id,
    file_path = abs_path,
    is_new_file = is_new_file,
    orig_buf = orig_buf,
    orig_win = orig_win,
    prop_buf = prop_buf,
    prop_win = prop_win,
    tabpage = target_tab,
    opened_new_tab = opened_new_tab,
    resolved = false,
    on_resolve = on_resolve,
  }
  sessions[#sessions + 1] = session

  local aug = vim.api.nvim_create_augroup("AgyDiff_" .. session_id, { clear = true })

  -- Saving (:w) the proposed buffer accepts the diff (including any hand-edits!)
  vim.api.nvim_create_autocmd("BufWriteCmd", {
    group = aug,
    buffer = prop_buf,
    callback = function()
      vim.bo[prop_buf].modified = false
      vim.schedule(function()
        pcall(vim.api.nvim_del_augroup_by_id, aug)
        finalize_session(session, agy_state, true, "write")
      end)
    end,
  })

  -- Closing/wiping the proposed buffer without accepting denies the diff
  vim.api.nvim_create_autocmd({ "BufWipeout", "BufUnload" }, {
    group = aug,
    buffer = prop_buf,
    callback = function()
      if not session.resolved then
        vim.schedule(function()
          pcall(vim.api.nvim_del_augroup_by_id, aug)
          finalize_session(session, agy_state, false, "closed")
        end)
      end
    end,
  })

  vim.api.nvim_create_autocmd("WinClosed", {
    group = aug,
    pattern = tostring(prop_win),
    callback = function()
      if not session.resolved then
        vim.schedule(function()
          pcall(vim.api.nvim_del_augroup_by_id, aug)
          finalize_session(session, agy_state, false, "window_closed")
        end)
      end
    end,
  })

  -- Preserve Agy terminal split width & optional terminal cursor focus
  terminal.resize_for_diff(agy_state, "diff")

  local refreshed_term_win = terminal.get_active_winid()
  if dcfg.keep_terminal_focus and refreshed_term_win and (was_in_term or terminal.is_visible()) then
    if not opened_new_tab then
      vim.api.nvim_set_current_win(refreshed_term_win)
      if agy_state.config.terminal.auto_insert ~= false then
        vim.cmd("startinsert")
      end
    end
  end

  fire_event("AgyDiffOpened", {
    file_path = abs_path,
    is_new_file = is_new_file,
    orig_win = orig_win,
    prop_win = prop_win,
  })
end

---Resolve the active diff session (prefers the diff focused under cursor, else most recent).
---@return AgyDiffSession|nil
local function current_session()
  if #sessions == 0 then
    return nil
  end
  local cur_win = vim.api.nvim_get_current_win()
  local cur_buf = vim.api.nvim_get_current_buf()
  for i = #sessions, 1, -1 do
    local s = sessions[i]
    if s.prop_win == cur_win or s.orig_win == cur_win or s.prop_buf == cur_buf or s.orig_buf == cur_buf then
      return s
    end
  end
  return sessions[#sessions]
end

---@param agy_state table
---@return boolean
function M.accept_current_diff(agy_state)
  local s = current_session()
  if not s then
    logger.warn("diff", "No pending Agy diff to accept")
    return false
  end
  finalize_session(s, agy_state, true, "command")
  return true
end

---@param agy_state table
---@return boolean
function M.deny_current_diff(agy_state)
  local s = current_session()
  if not s then
    logger.warn("diff", "No pending Agy diff to deny")
    return false
  end
  finalize_session(s, agy_state, false, "command")
  return true
end

---@param agy_state table
---@return integer closed_count
function M.close_all_diffs(agy_state)
  local count = #sessions
  for i = #sessions, 1, -1 do
    finalize_session(sessions[i], agy_state, false, "close_all")
  end
  return count
end

---@return integer
function M.pending_count()
  return #sessions
end

return M
