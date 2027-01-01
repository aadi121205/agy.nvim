---@module 'agy.watcher'
---Real-time buffer auto-reload watcher while `agy` is active.
---Combines debounced terminal output settles + libuv directory fs_event watchers
---so files edited on disk by `agy` (in accept-edits / auto mode or background tasks)
---reload live in open Neovim splits even while cursor focus stays in the `agy` terminal.
local M = {}

local uv = vim.uv or vim.loop

local state = {
  active = false,
  debounce_ms = 200,
  timer = nil,
  fs_handles = {}, ---@type table<string, uv_fs_event_t>
  augroup = nil,
  attached_bufs = {}, ---@type table<integer, boolean>
}

local function stop_timer()
  if state.timer then
    local t = state.timer
    state.timer = nil
    pcall(function()
      t:stop()
      t:close()
    end)
  end
end

local function close_fs_handles()
  for dir, h in pairs(state.fs_handles) do
    state.fs_handles[dir] = nil
    pcall(function()
      h:stop()
      h:close()
    end)
  end
end

---Check if Neovim is in a safe state to execute `silent! checktime` without disrupting input.
---@return boolean
local function can_run_checktime()
  if vim.fn.getcmdwintype() ~= "" then
    return false
  end
  local mode = vim.api.nvim_get_mode()
  -- Skip while user is typing an Ex command (`:`) or search (`/`, `?`)
  if mode and mode.mode == "c" then
    return false
  end
  return true
end

---Trigger `checktime` for unmodified file buffers.
local function trigger_checktime()
  if not can_run_checktime() then
    return
  end
  -- Ensure autoread is respected on normal file buffers
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    if
      vim.api.nvim_buf_is_loaded(buf)
      and vim.bo[buf].buftype == ""
      and not vim.bo[buf].modified
      and not vim.b[buf].agy_diff_proposed
    then
      local name = vim.api.nvim_buf_get_name(buf)
      if name ~= "" and vim.fn.filereadable(name) == 1 then
        pcall(vim.cmd, "silent! checktime " .. tostring(buf))
      end
    end
  end
end

---Schedule a debounced `checktime` pass.
function M.schedule_reload()
  if not state.active then
    return
  end
  if not state.timer then
    state.timer = uv.new_timer()
  end
  if not state.timer then
    return
  end
  state.timer:stop()
  state.timer:start(state.debounce_ms, 0, function()
    vim.schedule(trigger_checktime)
  end)
end

---Refresh `uv_fs_event` watchers for parent directories of loaded file buffers.
function M.refresh_watched_dirs()
  if not state.active then
    return
  end

  local needed_dirs = {}
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_loaded(buf) and vim.bo[buf].buftype == "" then
      local name = vim.api.nvim_buf_get_name(buf)
      if name ~= "" then
        local dir = vim.fn.fnamemodify(name, ":p:h")
        if dir ~= "" and vim.fn.isdirectory(dir) == 1 then
          needed_dirs[dir] = true
        end
      end
    end
  end

  -- Remove stale dir watchers
  for dir, h in pairs(state.fs_handles) do
    if not needed_dirs[dir] then
      state.fs_handles[dir] = nil
      pcall(function()
        h:stop()
        h:close()
      end)
    end
  end

  -- Add new dir watchers
  for dir, _ in pairs(needed_dirs) do
    if not state.fs_handles[dir] then
      local h = uv.new_fs_event()
      if h then
        local ok = pcall(function()
          h:start(dir, {}, function(err)
            if not err then
              M.schedule_reload()
            end
          end)
        end)
        if ok then
          state.fs_handles[dir] = h
        else
          pcall(function()
            h:close()
          end)
        end
      end
    end
  end
end

---Attach output listener to an `agy` terminal buffer so every TUI step settle triggers a reload check.
---@param term_buf integer
function M.attach_terminal(term_buf)
  if not state.active or not (term_buf and vim.api.nvim_buf_is_valid(term_buf)) then
    return
  end
  if state.attached_bufs[term_buf] then
    return
  end
  state.attached_bufs[term_buf] = true

  vim.api.nvim_buf_attach(term_buf, false, {
    on_lines = function()
      if not state.active then
        state.attached_bufs[term_buf] = nil
        return true
      end
      M.schedule_reload()
    end,
    on_detach = function()
      state.attached_bufs[term_buf] = nil
    end,
  })
end

---Start the live buffer auto-reload watcher.
---@param opts? { debounce_ms?: integer, term_buf?: integer }
function M.start(opts)
  opts = opts or {}
  if type(opts.debounce_ms) == "number" and opts.debounce_ms >= 20 then
    state.debounce_ms = opts.debounce_ms
  end

  if not state.active then
    state.active = true
    vim.o.autoread = true
    state.augroup = vim.api.nvim_create_augroup("AgyLiveAutoReload", { clear = true })
    vim.api.nvim_create_autocmd({ "BufReadPost", "BufFilePost", "BufDelete", "BufWipeout" }, {
      group = state.augroup,
      callback = function()
        vim.schedule(M.refresh_watched_dirs)
      end,
    })
  end

  M.refresh_watched_dirs()
  if opts.term_buf then
    M.attach_terminal(opts.term_buf)
  end
end

---Stop all live file watchers and timers.
function M.stop()
  state.active = false
  state.attached_bufs = {}
  stop_timer()
  close_fs_handles()
  if state.augroup then
    pcall(vim.api.nvim_del_augroup_by_id, state.augroup)
    state.augroup = nil
  end
end

---@return boolean
function M.is_active()
  return state.active
end

-- Expose for tests
M._trigger_checktime = trigger_checktime

return M
