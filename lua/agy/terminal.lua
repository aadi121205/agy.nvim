---@module 'agy.terminal'
local M = {}

local logger = require("agy.logger")
local utils = require("agy.utils")
local watcher = require("agy.watcher")

---@class AgyTerminalState
local state = {
  buf = nil,
  win = nil,
  job_id = nil,
  snacks_term = nil,
  provider_kind = nil, -- "snacks" | "native"
  ready = false,
  closing = false,
  paste_queue = {},
  settle_timer = nil,
  fallback_timer = nil,
  last_cwd = nil,
  last_cmd = nil,
  agentview_buf = nil,
  agentview_win = nil,
}

local closing_jobs = {}

local OWNED_VAR = "agy_terminal"

local function stop_timer(key)
  local t = state[key]
  if t then
    state[key] = nil
    pcall(function()
      t:stop()
      t:close()
    end)
  end
end

local function clear_timers()
  stop_timer("settle_timer")
  stop_timer("fallback_timer")
end

---@return boolean
local function has_snacks()
  local ok, Snacks = pcall(require, "snacks")
  return ok and Snacks ~= nil and Snacks.terminal ~= nil
end

---@param config table
---@return "snacks"|"native"
local function resolve_provider(config)
  local pref = (config and config.terminal and config.terminal.provider) or "auto"
  if pref == "snacks" then
    if has_snacks() then
      return "snacks"
    end
    logger.warn("terminal", "'snacks' provider requested, but snacks.nvim is unavailable; falling back to 'native'")
    return "native"
  elseif pref == "auto" then
    return has_snacks() and "snacks" or "native"
  end
  return "native"
end

---Adopt an already-running agy terminal buffer if the module was reloaded.
local function adopt_existing_buffer()
  if state.buf and vim.api.nvim_buf_is_valid(state.buf) then
    return
  end
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_valid(buf) and vim.bo[buf].buftype == "terminal" and vim.b[buf][OWNED_VAR] == true then
      local chan = vim.bo[buf].channel
      if type(chan) == "number" and chan > 0 then
        state.buf = buf
        state.job_id = chan
        state.ready = true
        for _, win in ipairs(vim.api.nvim_list_wins()) do
          if vim.api.nvim_win_get_buf(win) == buf then
            state.win = win
            break
          end
        end
        return
      end
    end
  end
end

---@return integer|nil
function M.get_active_bufnr()
  adopt_existing_buffer()
  if state.buf and vim.api.nvim_buf_is_valid(state.buf) then
    return state.buf
  end
  return nil
end

---@return integer|nil
function M.get_active_winid()
  local buf = M.get_active_bufnr()
  if not buf then
    return nil
  end
  if state.win and vim.api.nvim_win_is_valid(state.win) and vim.api.nvim_win_get_buf(state.win) == buf then
    local cfg = vim.api.nvim_win_get_config(state.win)
    if not cfg.hide then
      return state.win
    end
  end
  for _, win in ipairs(vim.api.nvim_list_wins()) do
    if vim.api.nvim_win_is_valid(win) and vim.api.nvim_win_get_buf(win) == buf then
      local cfg = vim.api.nvim_win_get_config(win)
      if not cfg.hide then
        state.win = win
        return win
      end
    end
  end
  return nil
end

---@return boolean
function M.is_running()
  local buf = M.get_active_bufnr()
  if not buf then
    return false
  end
  local chan = state.job_id or vim.bo[buf].channel
  if type(chan) ~= "number" or chan <= 0 then
    return false
  end
  local ok, pid = pcall(vim.fn.jobpid, chan)
  return ok and type(pid) == "number" and pid > 0
end

---@return boolean
function M.is_visible()
  return M.get_active_winid() ~= nil
end

---@return string|nil
function M.get_cwd()
  return state.last_cwd
end

---@param config table
---@return integer
local function compute_split_width(config)
  local pct = (config and config.terminal and config.terminal.split_width_percentage) or 0.18
  if type(pct) ~= "number" or pct <= 0 or pct >= 1 then
    pct = 0.18
  end
  return math.max(20, math.floor(vim.o.columns * pct))
end

---@param dir "h"|"j"|"k"|"l"
local function nav_from_terminal(dir)
  vim.cmd("stopinsert")
  local ok, smart_splits = pcall(require, "smart-splits")
  if ok and smart_splits then
    local fn_name = ({
      h = "move_cursor_left",
      j = "move_cursor_down",
      k = "move_cursor_up",
      l = "move_cursor_right",
    })[dir]
    if fn_name and type(smart_splits[fn_name]) == "function" then
      smart_splits[fn_name]()
      return
    end
  end
  vim.cmd("wincmd " .. dir)
end

---@param buf integer
---@param config? table
local function attach_terminal_keymaps_and_marks(buf, config)
  if not (buf and vim.api.nvim_buf_is_valid(buf)) then
    return
  end
  vim.b[buf][OWNED_VAR] = true
  pcall(vim.api.nvim_set_option_value, "filetype", "agy", { buf = buf })

  -- Map Shift+Enter to CSI-u Shift+Enter so multi-line prompts work in agy
  -- without colliding with <C-j> window navigation.
  vim.keymap.set("t", "<S-CR>", function()
    local chan = vim.bo[buf].channel
    if type(chan) == "number" and chan > 0 then
      pcall(vim.api.nvim_chan_send, chan, "\27[13;2u")
    end
  end, { buffer = buf, silent = true, desc = "Insert newline in Agy prompt" })

  -- Direct 1-keystroke pane navigation out of Agy terminal (both Ctrl-hjkl and Alt-Arrows)
  if not config or not config.terminal or config.terminal.nav_keys ~= false then
    local nav_maps = {
      { "<C-h>", "h", "Go to left window" },
      { "<C-j>", "j", "Go to lower window" },
      { "<C-k>", "k", "Go to upper window" },
      { "<C-l>", "l", "Go to right window" },
      { "<A-Left>", "h", "Go to left window" },
      { "<A-Down>", "j", "Go to lower window" },
      { "<A-Up>", "k", "Go to upper window" },
      { "<A-Right>", "l", "Go to right window" },
    }
    for _, m in ipairs(nav_maps) do
      vim.keymap.set("t", m[1], function()
        nav_from_terminal(m[2])
      end, { buffer = buf, silent = true, desc = m[3] })
    end
  end
end

---@param win integer
---@param width integer
local function configure_split_window(win, width)
  if not (win and vim.api.nvim_win_is_valid(win)) then
    return
  end
  local cfg = vim.api.nvim_win_get_config(win)
  local is_float = cfg.relative and cfg.relative ~= ""
  if not is_float then
    pcall(vim.api.nvim_win_set_width, win, width)
    pcall(vim.api.nvim_set_option_value, "winfixwidth", true, { win = win })
  end
  pcall(vim.api.nvim_set_option_value, "number", false, { win = win })
  pcall(vim.api.nvim_set_option_value, "relativenumber", false, { win = win })
  pcall(vim.api.nvim_set_option_value, "signcolumn", "no", { win = win })
  pcall(vim.api.nvim_set_option_value, "winbar", "", { win = win })
end

local function flush_paste_queue()
  clear_timers()
  state.ready = true
  if #state.paste_queue == 0 then
    return
  end
  local buf = M.get_active_bufnr()
  if not buf then
    state.paste_queue = {}
    return
  end
  local chan = state.job_id or vim.bo[buf].channel
  if type(chan) ~= "number" or chan <= 0 then
    state.paste_queue = {}
    return
  end

  local items = state.paste_queue
  state.paste_queue = {}

  for i, item in ipairs(items) do
    vim.defer_fn(function()
      if vim.api.nvim_buf_is_valid(buf) then
        local payload = "\27[200~" .. item.text .. "\27[201~"
        pcall(vim.api.nvim_chan_send, chan, payload)
        if item.submit then
          vim.defer_fn(function()
            pcall(vim.api.nvim_chan_send, chan, "\r")
          end, 30)
        end
      end
    end, (i - 1) * 35)
  end
end

---@param buf integer
---@param config table
local function arm_readiness_watcher(buf, config)
  clear_timers()
  state.ready = false
  local uv = vim.uv or vim.loop
  local settle_ms = (config.terminal and config.terminal.startup_settle_ms) or 400
  local max_wait_ms = (config.terminal and config.terminal.startup_max_wait_ms) or 1600
  local detached = false

  local fallback = uv.new_timer()
  state.fallback_timer = fallback
  fallback:start(max_wait_ms, 0, function()
    detached = true
    vim.schedule(flush_paste_queue)
  end)

  vim.api.nvim_buf_attach(buf, false, {
    on_lines = function()
      if detached or state.ready then
        return true
      end
      detached = true
      local settle = uv.new_timer()
      stop_timer("settle_timer")
      state.settle_timer = settle
      settle:start(settle_ms, 0, function()
        vim.schedule(flush_paste_queue)
      end)
      return true
    end,
    on_detach = function()
      detached = true
    end,
  })
end

---Build full command string and environment table for spawning `agy`.
---@param agy_state table Main module state
---@param extra_args? string
---@return string cmd_string
---@return table<string, string> env_table
---@return string cwd
local function build_launch_spec(agy_state, extra_args)
  local cfg = agy_state.config
  local parts = { cfg.terminal_cmd or "agy" }

  for _, arg in ipairs(cfg.default_args or {}) do
    if type(arg) == "string" and arg ~= "" then
      parts[#parts + 1] = arg
    end
  end

  local raw_extra = type(extra_args) == "string" and vim.trim(extra_args) or ""

  local active_model = agy_state.selected_model or cfg.model
  if active_model and active_model ~= "" and not raw_extra:find("%-%-model%s") then
    parts[#parts + 1] = "--model " .. vim.fn.shellescape(active_model)
  end

  local active_effort = agy_state.selected_effort or cfg.effort
  if active_effort and active_effort ~= "" and not raw_extra:find("%-%-effort%s") then
    parts[#parts + 1] = "--effort " .. vim.fn.shellescape(active_effort)
  end

  local active_mode = agy_state.selected_mode or cfg.mode
  if active_mode and active_mode ~= "" and not raw_extra:find("%-%-mode%s") then
    parts[#parts + 1] = "--mode " .. vim.fn.shellescape(active_mode)
  end

  if raw_extra ~= "" then
    parts[#parts + 1] = raw_extra
  end

  local cwd
  if cfg.terminal.cwd_provider and type(cfg.terminal.cwd_provider) == "function" then
    local ok, custom_cwd = pcall(cfg.terminal.cwd_provider, { file = vim.fn.expand("%:p"), cwd = vim.fn.getcwd() })
    if ok and type(custom_cwd) == "string" and custom_cwd ~= "" then
      cwd = custom_cwd
    end
  end
  if not cwd then
    cwd = utils.resolve_cwd(cfg.terminal.cwd, cfg.terminal.git_repo_cwd)
  end

  local env = vim.tbl_extend("force", {}, cfg.env or {})
  if agy_state.port then
    env.AGY_NVIM_PORT = tostring(agy_state.port)
  end
  if agy_state.lockfile_path then
    env.AGY_NVIM_LOCKFILE = tostring(agy_state.lockfile_path)
  end
  env.AGY_NVIM_PID = tostring(vim.fn.getpid())
  env.AGY_NVIM_WORKSPACE = cwd

  return table.concat(parts, " "), env, cwd
end

---Hide the visible Agy window while keeping the process alive.
function M.hide()
  local win = M.get_active_winid()
  if not win then
    return
  end
  local cfg = vim.api.nvim_win_get_config(win)
  if cfg.relative and cfg.relative ~= "" and vim.fn.has("nvim-0.10") == 1 then
    pcall(vim.api.nvim_win_set_config, win, { hide = true })
    if vim.api.nvim_get_current_win() == win then
      pcall(vim.cmd, "wincmd p")
    end
    return
  end
  if #vim.api.nvim_tabpage_list_wins(0) > 1 then
    if pcall(vim.api.nvim_win_close, win, false) then
      state.win = nil
    end
  end
end

---Show an already-running Agy buffer in its configured split.
---@param agy_state table
---@param opts? { focus?: boolean }
---@return boolean
function M.show(agy_state, opts)
  local focus = not (opts and opts.focus == false)
  local buf = M.get_active_bufnr()
  if not buf then
    return false
  end

  local cfg = agy_state.config
  local existing_win = M.get_active_winid()
  if existing_win then
    if focus then
      vim.api.nvim_set_current_win(existing_win)
      if cfg.terminal.auto_insert ~= false then
        vim.cmd("startinsert")
      end
    end
    return true
  end

  -- Check if float window was config-hidden
  if state.win and vim.api.nvim_win_is_valid(state.win) then
    local wcfg = vim.api.nvim_win_get_config(state.win)
    if wcfg.hide then
      pcall(vim.api.nvim_win_set_config, state.win, { hide = false })
      if focus then
        vim.api.nvim_set_current_win(state.win)
        if cfg.terminal.auto_insert ~= false then
          vim.cmd("startinsert")
        end
      end
      return true
    end
  end

  local prev_win = vim.api.nvim_get_current_win()
  local width = compute_split_width(cfg)
  local side_cmd = (cfg.terminal.split_side == "left") and "topleft " or "botright "
  vim.cmd(side_cmd .. tostring(width) .. "vsplit")
  local new_win = vim.api.nvim_get_current_win()
  state.win = new_win
  if state.snacks_term then
    state.snacks_term.win = new_win
  end
  vim.api.nvim_win_set_buf(new_win, buf)
  configure_split_window(new_win, width)

  if focus then
    if cfg.terminal.auto_insert ~= false then
      vim.cmd("startinsert")
    end
  elseif vim.api.nvim_win_is_valid(prev_win) then
    vim.api.nvim_set_current_win(prev_win)
  end
  return true
end

local function reset_state()
  clear_timers()
  state.buf = nil
  state.win = nil
  state.job_id = nil
  state.snacks_term = nil
  state.ready = false
  state.closing = false
end

---Open (or show) the Agy terminal. If `extra_args` is passed while a session is already
---running, restarts the session with the new arguments (matching `:ClaudeCode --resume`).
---@param agy_state table
---@param opts? { focus?: boolean, extra_args?: string }
---@return boolean
function M.open(agy_state, opts)
  opts = opts or {}
  local focus = opts.focus ~= false
  local extra_args = opts.extra_args

  if M.is_running() then
    if extra_args and vim.trim(extra_args) ~= "" then
      return M.restart(agy_state, { focus = focus, extra_args = extra_args })
    end
    return M.show(agy_state, { focus = focus })
  end

  reset_state()

  local cfg = agy_state.config
  local cmd_string, env_table, cwd = build_launch_spec(agy_state, extra_args)
  local provider = resolve_provider(cfg)
  local width = compute_split_width(cfg)
  local prev_win = vim.api.nvim_get_current_win()

  state.provider_kind = provider
  state.last_cwd = cwd
  state.last_cmd = cmd_string

  if provider == "snacks" then
    local Snacks = require("snacks")
    local snacks_opts = {
      env = env_table,
      cwd = cwd,
      start_insert = focus and (cfg.terminal.auto_insert ~= false),
      auto_insert = cfg.terminal.auto_insert ~= false,
      auto_close = false,
      win = vim.tbl_deep_extend("force", {
        position = cfg.terminal.split_side,
        width = cfg.terminal.split_width_percentage,
        height = 0,
        relative = "editor",
        enter = focus and true or false,
        bo = { filetype = "agy" },
        -- Disable Snacks' double-Esc -> stopinsert timer so Esc/Esc-Esc reaches `agy` TUI
        -- natively (clearing prompt / opening rewind view) with zero 200ms Esc delay.
        keys = {
          term_normal = false,
        },
      }, cfg.terminal.snacks_win_opts or {}),
    }

    local term = Snacks.terminal.open(cmd_string, snacks_opts)
    if not term or not term.buf or not vim.api.nvim_buf_is_valid(term.buf) then
      logger.error("terminal", "Failed to open Agy terminal via snacks.nvim")
      return false
    end

    state.snacks_term = term
    state.buf = term.buf
    state.win = term.win
    state.job_id = vim.bo[term.buf].channel

    attach_terminal_keymaps_and_marks(term.buf, cfg)
    if term.win and vim.api.nvim_win_is_valid(term.win) then
      configure_split_window(term.win, width)
    end
    arm_readiness_watcher(term.buf, cfg)
    if cfg.auto_reload ~= false then
      watcher.start({ debounce_ms = cfg.auto_reload_debounce_ms, term_buf = term.buf })
    end

    local tracked_chan = state.job_id
    term:on("TermClose", function()
      local exit_code = vim.v.event and vim.v.event.status or 0
      local was_closing = state.closing or (tracked_chan and closing_jobs[tracked_chan])
      if tracked_chan then
        closing_jobs[tracked_chan] = nil
      end
      watcher.stop()
      reset_state()
      if cfg.terminal.auto_close ~= false then
        vim.schedule(function()
          pcall(function()
            term:close({ buf = true })
          end)
          vim.cmd("checktime")
        end)
      end
      if exit_code ~= 0 and not was_closing then
        logger.warn("terminal", "agy exited with status " .. tostring(exit_code))
      end
    end, { buf = true })

    if not focus and vim.api.nvim_win_is_valid(prev_win) then
      vim.api.nvim_set_current_win(prev_win)
    end
    return true
  end

  -- Native Neovim split terminal fallback
  local side_cmd = (cfg.terminal.split_side == "left") and "topleft " or "botright "
  vim.cmd(side_cmd .. tostring(width) .. "vsplit")
  local win = vim.api.nvim_get_current_win()
  local buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_win_set_buf(win, buf)

  local full_env = vim.tbl_extend("force", vim.fn.environ(), env_table)
  local job_id = vim.fn.termopen(cmd_string, {
    cwd = cwd,
    env = full_env,
    on_exit = function(jid, code)
      local was_closing = state.closing or closing_jobs[jid]
      closing_jobs[jid] = nil
      local closing_buf = state.buf
      watcher.stop()
      reset_state()
      if cfg.terminal.auto_close ~= false and closing_buf then
        vim.schedule(function()
          if vim.api.nvim_buf_is_valid(closing_buf) then
            pcall(vim.api.nvim_buf_delete, closing_buf, { force = true })
          end
          vim.cmd("checktime")
        end)
      end
      if code ~= 0 and not was_closing then
        logger.warn("terminal", "agy exited with status " .. tostring(code))
      end
    end,
  })

  if type(job_id) ~= "number" or job_id <= 0 then
    pcall(vim.api.nvim_win_close, win, true)
    pcall(vim.api.nvim_buf_delete, buf, { force = true })
    logger.error("terminal", "Failed to start agy command: " .. cmd_string)
    return false
  end

  state.buf = buf
  state.win = win
  state.job_id = job_id

  attach_terminal_keymaps_and_marks(buf, cfg)
  configure_split_window(win, width)
  arm_readiness_watcher(buf, cfg)
  if cfg.auto_reload ~= false then
    watcher.start({ debounce_ms = cfg.auto_reload_debounce_ms, term_buf = buf })
  end

  if focus then
    if cfg.terminal.auto_insert ~= false then
      vim.cmd("startinsert")
    end
  elseif vim.api.nvim_win_is_valid(prev_win) then
    vim.api.nvim_set_current_win(prev_win)
  end

  return true
end

---Stop the running Agy terminal process and close its window/buffer.
function M.close()
  watcher.stop()
  local buf = M.get_active_bufnr()
  if not buf then
    reset_state()
    return
  end
  state.closing = true
  local chan = state.job_id or vim.bo[buf].channel
  if type(chan) == "number" and chan > 0 then
    closing_jobs[chan] = true
    pcall(vim.fn.jobstop, chan)
  end
  local win = M.get_active_winid()
  if win and #vim.api.nvim_tabpage_list_wins(0) > 1 then
    pcall(vim.api.nvim_win_close, win, true)
  end
  if vim.api.nvim_buf_is_valid(buf) then
    pcall(vim.api.nvim_buf_delete, buf, { force = true })
  end
  reset_state()
end

---Restart Agy cleanly with optional extra CLI arguments.
---@param agy_state table
---@param opts? { focus?: boolean, extra_args?: string }
---@return boolean
function M.restart(agy_state, opts)
  local was_focused = M.get_active_winid() == vim.api.nvim_get_current_win()
  M.close()
  local focus = (opts and opts.focus ~= nil) and opts.focus or was_focused
  return M.open(agy_state, {
    focus = focus,
    extra_args = opts and opts.extra_args or nil,
  })
end

---Simple toggle (`:Agy`): hides if visible, opens/shows if hidden (or restarts if args passed).
---@param agy_state table
---@param extra_args? string
function M.simple_toggle(agy_state, extra_args)
  if extra_args and vim.trim(extra_args) ~= "" then
    M.open(agy_state, { focus = true, extra_args = extra_args })
    return
  end
  if M.is_visible() then
    M.hide()
  else
    M.open(agy_state, { focus = true })
  end
end

---Smart focus toggle (`:AgyFocus`): hides if currently focused, otherwise opens & focuses.
---@param agy_state table
---@param extra_args? string
function M.focus_toggle(agy_state, extra_args)
  if extra_args and vim.trim(extra_args) ~= "" then
    M.open(agy_state, { focus = true, extra_args = extra_args })
    return
  end
  local win = M.get_active_winid()
  if win and vim.api.nvim_get_current_win() == win then
    M.hide()
  else
    M.open(agy_state, { focus = true })
  end
end

---Send text (or an `@mention`) into the Agy terminal via bracketed paste.
---Automatically opens Agy if it is not yet running, queuing the paste until ready.
---@param agy_state table
---@param text string
---@param opts? { submit?: boolean, focus?: boolean }
---@return boolean ok
---@return string|nil err
function M.send_text(agy_state, text, opts)
  if type(text) ~= "string" or text == "" then
    return false, "No text provided"
  end
  opts = opts or {}
  local focus = (opts.focus ~= nil) and opts.focus or (agy_state.config.focus_after_send == true)
  local submit = opts.submit == true

  state.paste_queue[#state.paste_queue + 1] = {
    text = text,
    submit = submit,
  }

  if not M.is_running() then
    local ok = M.open(agy_state, { focus = focus })
    if not ok then
      state.paste_queue = {}
      return false, "Failed to start Agy terminal"
    end
    return true, nil
  end

  if not M.is_visible() then
    M.show(agy_state, { focus = focus })
  elseif focus then
    local win = M.get_active_winid()
    if win then
      vim.api.nvim_set_current_win(win)
      if agy_state.config.terminal.auto_insert ~= false then
        vim.cmd("startinsert")
      end
    end
  end

  if state.ready then
    flush_paste_queue()
  end
  return true, nil
end

---Resize the terminal window when a diff opens or closes.
---@param agy_state table
---@param phase "diff"|"idle"
function M.resize_for_diff(agy_state, phase)
  local cfg = agy_state.config
  if cfg.diff_opts and cfg.diff_opts.auto_resize_terminal == false then
    return
  end
  local win = M.get_active_winid()
  if not win then
    return
  end
  local wcfg = vim.api.nvim_win_get_config(win)
  if wcfg.relative and wcfg.relative ~= "" then
    return
  end
  local pct = cfg.terminal.split_width_percentage or 0.18
  if phase == "diff" and type(cfg.terminal.diff_split_width_percentage) == "number" then
    local dp = cfg.terminal.diff_split_width_percentage
    if dp > 0 and dp < 1 then
      pct = dp
    end
  end
  pcall(vim.api.nvim_win_set_width, win, math.max(20, math.floor(vim.o.columns * pct)))
end

---Toggle a centered rounded floating terminal running `agy agentview`.
---@param agy_state table
---@param opts? { extra_args?: string, needs_you?: boolean }
---@return boolean
function M.toggle_agentview(agy_state, opts)
  opts = opts or {}

  -- If already visible, close/hide the floating window
  if state.agentview_win and vim.api.nvim_win_is_valid(state.agentview_win) then
    pcall(vim.api.nvim_win_close, state.agentview_win, true)
    state.agentview_win = nil
    if state.agentview_buf and vim.api.nvim_buf_is_valid(state.agentview_buf) then
      local chan = vim.bo[state.agentview_buf].channel
      if type(chan) == "number" and chan > 0 then
        pcall(vim.fn.jobstop, chan)
      end
      pcall(vim.api.nvim_buf_delete, state.agentview_buf, { force = true })
    end
    state.agentview_buf = nil
    return true
  end

  local cfg = agy_state.config
  local bin = ((cfg and cfg.terminal_cmd) or "agy"):match("^(%S+)") or "agy"
  local parts = { bin, "agentview" }
  if opts.needs_you then
    parts[#parts + 1] = "--needs-you"
  end
  if opts.extra_args and vim.trim(opts.extra_args) ~= "" then
    parts[#parts + 1] = vim.trim(opts.extra_args)
  end
  local cmd_str = table.concat(parts, " ")
  local cwd = utils.resolve_cwd(cfg.terminal.cwd, cfg.terminal.git_repo_cwd)

  local width = math.max(50, math.floor(vim.o.columns * 0.85))
  local height = math.max(14, math.floor(vim.o.lines * 0.82))
  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "wipe"

  local title = opts.needs_you and " Agy Agent View (Needs You) " or " Agy Agent View "
  local win = vim.api.nvim_open_win(buf, true, {
    relative = "editor",
    width = width,
    height = height,
    row = math.max(0, math.floor((vim.o.lines - height) / 2) - 1),
    col = math.max(0, math.floor((vim.o.columns - width) / 2)),
    style = "minimal",
    border = "rounded",
    title = title,
    title_pos = "center",
  })

  state.agentview_buf = buf
  state.agentview_win = win
  vim.b[buf][OWNED_VAR] = true
  pcall(vim.api.nvim_set_option_value, "filetype", "agy_agentview", { buf = buf })

  local job_id = vim.fn.termopen(cmd_str, {
    cwd = cwd,
    on_exit = function()
      vim.schedule(function()
        if state.agentview_win and vim.api.nvim_win_is_valid(state.agentview_win) then
          pcall(vim.api.nvim_win_close, state.agentview_win, true)
        end
        if state.agentview_buf and vim.api.nvim_buf_is_valid(state.agentview_buf) then
          pcall(vim.api.nvim_buf_delete, state.agentview_buf, { force = true })
        end
        state.agentview_win = nil
        state.agentview_buf = nil
      end)
    end,
  })

  if type(job_id) ~= "number" or job_id <= 0 then
    pcall(vim.api.nvim_win_close, win, true)
    pcall(vim.api.nvim_buf_delete, buf, { force = true })
    state.agentview_win = nil
    state.agentview_buf = nil
    logger.error("agentview", "Failed to start: " .. cmd_str)
    return false
  end

  vim.cmd("startinsert")
  return true
end

-- Expose for tests
M._build_launch_spec = build_launch_spec

return M
