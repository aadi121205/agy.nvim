---@module 'agy'
---agy.nvim: Seamless Google Antigravity CLI (`agy`) & Gemini Models integration for Neovim.
local M = {}

local actions = require("agy.actions")
local config_mod = require("agy.config")
local diff = require("agy.diff")
local http_server = require("agy.server.http")
local integrations = require("agy.integrations")
local lockfile = require("agy.lockfile")
local logger = require("agy.logger")
local mcp_config = require("agy.mcp_config")
local models = require("agy.models")
local selection = require("agy.selection")
local terminal = require("agy.terminal")
local utils = require("agy.utils")
local watcher = require("agy.watcher")

M.version = "0.1.0"
do
  local root = utils.plugin_root()
  local f = root and io.open(root .. "VERSION", "r")
  if f then
    local line = vim.trim(f:read("*l") or "")
    f:close()
    if line ~= "" then
      M.version = line
    end
  end
end

---@class AgyState
M.state = {
  config = vim.deepcopy(config_mod.defaults),
  initialized = false,
  server = nil,
  port = nil,
  auth_token = nil,
  lockfile_path = nil,
  selected_model = nil,
  selected_effort = nil,
  selected_mode = nil,
  commands_created = false,
  exit_augroup = nil,
}

---Start the embedded MCP IDE HTTP server + lockfile + selection tracker.
---@param opts? { silent?: boolean }
---@return boolean ok
---@return integer|string port_or_err
function M.start(opts)
  if M.state.server and M.state.port then
    return true, M.state.port
  end

  local token = utils.generate_token(16)
  local srv, port_or_err = http_server.start(M.state, token)
  if not srv then
    logger.error("server", tostring(port_or_err))
    return false, tostring(port_or_err)
  end

  local port = tonumber(port_or_err)
  local lok, lpath = lockfile.create(port, token)
  if not lok then
    srv.stop()
    logger.error("lockfile", lpath)
    return false, lpath
  end

  M.state.server = srv
  M.state.port = port
  M.state.auth_token = token
  M.state.lockfile_path = lpath

  if M.state.config.track_selection then
    selection.enable()
  end

  if not (opts and opts.silent) then
    logger.info("server", string.format("Started Agy MCP IDE server on 127.0.0.1:%d", port))
  end
  return true, port
end

---Stop the embedded MCP IDE HTTP server and clean up lockfile.
---@return boolean
function M.stop()
  selection.disable()
  if M.state.port then
    lockfile.remove(M.state.port)
  end
  if M.state.server then
    pcall(M.state.server.stop)
  end
  M.state.server = nil
  M.state.port = nil
  M.state.auth_token = nil
  M.state.lockfile_path = nil
  return true
end

---Format and send an `@file` or `@file#Lstart-end` mention to the Agy terminal.
---@param file_path string
---@param start_line? integer
---@param end_line? integer
---@param context? string
---@return boolean ok
---@return string|nil err
function M.send_at_mention(file_path, start_line, end_line, context)
  local base_cwd = terminal.get_cwd() or utils.resolve_cwd(M.state.config.terminal.cwd, M.state.config.terminal.git_repo_cwd)
  local formatted, err = utils.format_mention(file_path, start_line, end_line, base_cwd)
  if not formatted then
    return false, err
  end

  local ok, send_err = terminal.send_text(M.state, formatted.mention .. " ", {
    submit = false,
    focus = M.state.config.focus_after_send,
  })
  if not ok then
    return false, send_err
  end

  pcall(vim.api.nvim_exec_autocmds, "User", {
    pattern = "AgySendComplete",
    data = {
      file_path = formatted.abs_path,
      rel_path = formatted.rel_path,
      start_line = formatted.start_line,
      end_line = formatted.end_line,
      mention_text = formatted.mention,
      context = context or "api",
    },
    modeline = false,
  })
  return true, nil
end

---@param paths string[]
---@param context string
---@return integer added
local function add_file_list(paths, context)
  if not paths or #paths == 0 then
    return 0
  end
  local added = 0
  for _, p in ipairs(paths) do
    local ok, err = M.send_at_mention(p, nil, nil, context)
    if ok then
      added = added + 1
    else
      logger.error(context, string.format("Failed to add %s: %s", tostring(p), tostring(err)))
    end
  end
  if added > 0 then
    local msg = added == 1 and ("Added " .. vim.fn.fnamemodify(paths[1], ":~:.") .. " to Agy")
      or string.format("Added %d paths to Agy", added)
    logger.info(context, msg)
  end
  return added
end

local function exit_visual_mode_if_needed()
  local mode = vim.fn.mode()
  if mode == "v" or mode == "V" or mode == "\22" then
    local esc = vim.api.nvim_replace_termcodes("<Esc>", true, false, true)
    vim.api.nvim_feedkeys(esc, "nx", false)
  end
end

local function register_commands()
  if M.state.commands_created then
    return
  end
  M.state.commands_created = true

  vim.api.nvim_create_user_command("Agy", function(opts)
    exit_visual_mode_if_needed()
    local extra = opts.args ~= "" and opts.args or nil
    terminal.simple_toggle(M.state, extra)
  end, {
    nargs = "*",
    desc = "Toggle Agy CLI terminal split (passes optional flags like --resume or --continue)",
  })

  vim.api.nvim_create_user_command("AgyFocus", function(opts)
    exit_visual_mode_if_needed()
    local extra = opts.args ~= "" and opts.args or nil
    terminal.focus_toggle(M.state, extra)
  end, {
    nargs = "*",
    desc = "Focus Agy CLI terminal if unfocused, or hide if already focused",
  })

  vim.api.nvim_create_user_command("AgyOpen", function(opts)
    local extra = opts.args ~= "" and opts.args or nil
    terminal.open(M.state, { focus = true, extra_args = extra })
  end, {
    nargs = "*",
    desc = "Open Agy CLI terminal",
  })

  vim.api.nvim_create_user_command("AgyClose", function()
    terminal.close()
  end, {
    desc = "Stop Agy CLI session and close terminal window",
  })

  vim.api.nvim_create_user_command("AgySendText", function(opts)
    if not opts.args or vim.trim(opts.args) == "" then
      logger.warn("command", "AgySendText requires text")
      return
    end
    terminal.send_text(M.state, opts.args, { submit = not opts.bang })
  end, {
    nargs = "+",
    bang = true,
    desc = "Send text to Agy prompt and submit (! inserts without submitting)",
  })

  vim.api.nvim_create_user_command("AgyAdd", function(opts)
    local fargs = opts.fargs or {}
    local raw_target = fargs[1] or "%"
    local expanded = (raw_target == "%" or raw_target:find("^%%:")) and vim.fn.expand(raw_target) or raw_target
    if not expanded or expanded == "" then
      logger.warn("add", "Current buffer has no file path")
      return
    end
    local s_line = fargs[2] and tonumber(fargs[2]) or nil
    local e_line = fargs[3] and tonumber(fargs[3]) or nil
    local ok, err = M.send_at_mention(expanded, s_line, e_line, "AgyAdd")
    if ok then
      logger.info("add", "Added " .. vim.fn.fnamemodify(expanded, ":~:.") .. " to Agy")
    else
      logger.error("add", tostring(err))
    end
  end, {
    nargs = "*",
    complete = "file",
    desc = "Add a file or directory (with optional start/end line) as an @mention in Agy",
  })

  vim.api.nvim_create_user_command("AgyTreeAdd", function(opts)
    local l1 = (opts.range and opts.range > 0) and opts.line1 or nil
    local l2 = (opts.range and opts.range > 0) and opts.line2 or nil
    local files, err = integrations.get_selected_files_from_tree(l1, l2)
    if err then
      logger.error("tree", err)
      return
    end
    add_file_list(files or {}, "AgyTreeAdd")
  end, {
    range = true,
    desc = "Add selected file(s) from Snacks explorer, neo-tree, nvim-tree, oil, mini.files, or netrw",
  })

  vim.api.nvim_create_user_command("AgySend", function(opts)
    local mode = vim.fn.mode()
    local is_live_visual = (mode == "v" or mode == "V" or mode == "\22")
    local r1 = (opts.range and opts.range > 0) and opts.line1 or nil
    local r2 = (opts.range and opts.range > 0) and opts.line2 or nil
    if not r1 and is_live_visual then
      r1, r2 = vim.fn.line("v"), vim.fn.line(".")
      if r1 > r2 then
        r1, r2 = r2, r1
      end
    end

    if integrations.is_tree_filetype() then
      local files, err = integrations.get_selected_files_from_tree(r1, r2)
      exit_visual_mode_if_needed()
      if err then
        logger.error("send", err)
        return
      end
      add_file_list(files or {}, "AgySend")
      return
    end

    local file_path, s_line, e_line, err = selection.resolve_visual_range(r1, r2)
    exit_visual_mode_if_needed()
    if not file_path then
      logger.error("send", err or "Could not resolve selection")
      return
    end

    local ok, send_err = M.send_at_mention(file_path, s_line, e_line, "AgySend")
    if not ok then
      logger.error("send", tostring(send_err))
    end
  end, {
    range = true,
    desc = "Send active visual selection (or explorer selection) as an @file#Lstart-end mention to Agy",
  })

  vim.api.nvim_create_user_command("AgySendDiagnostics", function(opts)
    local mode = vim.fn.mode()
    local is_live_visual = (mode == "v" or mode == "V" or mode == "\22")
    local r1 = (opts.range and opts.range > 0) and opts.line1 or nil
    local r2 = (opts.range and opts.range > 0) and opts.line2 or nil
    if not r1 and is_live_visual then
      r1, r2 = vim.fn.line("v"), vim.fn.line(".")
      if r1 > r2 then
        r1, r2 = r2, r1
      end
    end
    exit_visual_mode_if_needed()

    local arg_scope = vim.trim(opts.args or "")
    local scope = "buffer"
    if arg_scope == "line" or arg_scope == "workspace" or arg_scope == "buffer" then
      scope = arg_scope
    end

    actions.send_diagnostics(M.state, {
      scope = scope,
      line1 = r1,
      line2 = r2,
      submit = opts.bang,
    })
  end, {
    nargs = "?",
    range = true,
    bang = true,
    complete = function()
      return { "buffer", "line", "workspace" }
    end,
    desc = "Send LSP diagnostics (buffer, visual range, line, or workspace) to Agy (! auto-submits fix request)",
  })

  vim.api.nvim_create_user_command("AgyAsk", function(opts)
    local mode = vim.fn.mode()
    local is_live_visual = (mode == "v" or mode == "V" or mode == "\22")
    local has_range = (opts.range and opts.range > 0) or is_live_visual
    local r1 = (opts.range and opts.range > 0) and opts.line1 or nil
    local r2 = (opts.range and opts.range > 0) and opts.line2 or nil
    if not r1 and is_live_visual then
      r1, r2 = vim.fn.line("v"), vim.fn.line(".")
      if r1 > r2 then
        r1, r2 = r2, r1
      end
    end
    exit_visual_mode_if_needed()

    actions.ask(M.state, {
      prompt = opts.args ~= "" and opts.args or nil,
      has_visual = has_range,
      line1 = r1,
      line2 = r2,
      no_context = opts.bang,
    })
  end, {
    nargs = "*",
    range = true,
    bang = true,
    desc = "Open inline prompt to ask Agy with automatic @file or @file#Lstart-end context (! omits file context)",
  })

  vim.api.nvim_create_user_command("AgySlash", function(opts)
    local mode = vim.fn.mode()
    local is_live_visual = (mode == "v" or mode == "V" or mode == "\22")
    local has_range = (opts.range and opts.range > 0) or is_live_visual
    local r1 = (opts.range and opts.range > 0) and opts.line1 or nil
    local r2 = (opts.range and opts.range > 0) and opts.line2 or nil
    if not r1 and is_live_visual then
      r1, r2 = vim.fn.line("v"), vim.fn.line(".")
      if r1 > r2 then
        r1, r2 = r2, r1
      end
    end
    exit_visual_mode_if_needed()

    actions.slash(M.state, {
      raw_args = opts.args ~= "" and opts.args or nil,
      has_visual = has_range,
      line1 = r1,
      line2 = r2,
      no_context = opts.bang,
    })
  end, {
    nargs = "*",
    range = true,
    bang = true,
    complete = function(arg_lead)
      local out = {}
      for _, item in ipairs(M.state.config.slash_commands or {}) do
        local name = item.slash:gsub("^/", "")
        if arg_lead == "" or item.slash:find(arg_lead, 1, true) == 1 or name:find(arg_lead, 1, true) == 1 then
          out[#out + 1] = item.slash
        end
      end
      return out
    end,
    desc = "Pick or run an Agy workflow slash command (/plan, /fast, /goal, /grill-me, /boost, /compact, etc.)",
  })

  vim.api.nvim_create_user_command("AgySelectModel", function(opts)
    models.select_model(M.state, {
      fresh = opts.bang,
      extra_args = opts.args ~= "" and opts.args or nil,
    })
  end, {
    nargs = "*",
    bang = true,
    desc = "Pick a Google Gemini / Orchestrator / Agy model (! starts fresh instead of --continue)",
  })

  vim.api.nvim_create_user_command("AgyRefreshModels", function()
    models.select_model(M.state, { refresh = true })
  end, {
    desc = "Refresh live model list from `agy models` and open picker",
  })

  vim.api.nvim_create_user_command("AgySelectEffort", function(opts)
    models.select_effort(M.state, { fresh = opts.bang })
  end, {
    bang = true,
    desc = "Pick reasoning effort level (--effort none|low|medium|high|xhigh|max)",
  })

  vim.api.nvim_create_user_command("AgySelectMode", function(opts)
    models.select_mode(M.state, { fresh = opts.bang })
  end, {
    bang = true,
    desc = "Pick Agy execution mode (--mode accept-edits|auto|plan)",
  })

  vim.api.nvim_create_user_command("AgyConversations", function()
    models.pick_conversation(M.state)
  end, {
    desc = "Browse and resume saved Agy conversations",
  })

  vim.api.nvim_create_user_command("AgyUsage", function()
    models.show_usage(M.state)
  end, {
    desc = "Display Google Antigravity quota usage in a floating dashboard",
  })

  vim.api.nvim_create_user_command("AgyAgentView", function(opts)
    exit_visual_mode_if_needed()
    terminal.toggle_agentview(M.state, {
      needs_you = opts.bang,
      extra_args = opts.args ~= "" and opts.args or nil,
    })
  end, {
    nargs = "*",
    bang = true,
    desc = "Toggle floating Agy Agent View overlay (! filters to --needs-you)",
  })

  vim.api.nvim_create_user_command("AgyDiffAccept", function()
    diff.accept_current_diff(M.state)
  end, {
    desc = "Accept the current proposed Agy diff",
  })

  vim.api.nvim_create_user_command("AgyDiffDeny", function()
    diff.deny_current_diff(M.state)
  end, {
    desc = "Reject/deny the current proposed Agy diff",
  })

  vim.api.nvim_create_user_command("AgyCloseAllDiffs", function()
    local closed = diff.close_all_diffs(M.state)
    logger.info("diff", string.format("Closed %d pending diff(s)", closed))
  end, {
    desc = "Reject and close all pending Agy diffs",
  })

  vim.api.nvim_create_user_command("AgyStart", function()
    M.start({ silent = false })
  end, {
    desc = "Start the embedded Agy MCP IDE server",
  })

  vim.api.nvim_create_user_command("AgyStop", function()
    M.stop()
    logger.info("server", "Stopped Agy MCP IDE server")
  end, {
    desc = "Stop the embedded Agy MCP IDE server",
  })

  vim.api.nvim_create_user_command("AgyStatus", function()
    local mcp_st = mcp_config.status({ server_name = M.state.config.mcp_server_name })
    local lines = {
      string.format("agy.nvim v%s", M.version),
      string.format(
        "MCP HTTP Server: %s",
        (M.state.server and M.state.port) and ("running on 127.0.0.1:" .. M.state.port) or "stopped"
      ),
      string.format(
        "MCP Bridge (%s): %s",
        M.state.config.mcp_server_name,
        (mcp_st.registered and mcp_st.matches_current) and "registered" or "not registered (:AgyMcpInstall)"
      ),
      string.format("Terminal: %s", terminal.is_running() and (terminal.is_visible() and "running (visible)" or "running (hidden)") or "idle"),
      string.format("Live Auto-Reload: %s", watcher.is_active() and "active" or "idle"),
      string.format("Model: %s", M.state.selected_model or M.state.config.model or "(agy default)"),
      string.format("Effort: %s", M.state.selected_effort or M.state.config.effort or "(model default)"),
      string.format("Mode: %s", M.state.selected_mode or M.state.config.mode or "(settings default)"),
      string.format("Pending Diffs: %d", diff.pending_count()),
    }
    logger.info("status", "\n" .. table.concat(lines, "\n  "))
  end, {
    desc = "Show Agy MCP server, terminal, model, and diff status",
  })

  vim.api.nvim_create_user_command("AgyMcpInstall", function()
    local ok, msg = mcp_config.install({ server_name = M.state.config.mcp_server_name })
    if ok then
      logger.info("mcp", msg)
    else
      logger.error("mcp", msg)
    end
  end, {
    desc = "Register the agy.nvim MCP stdio bridge in ~/.gemini/config/mcp_config.json",
  })

  vim.api.nvim_create_user_command("AgyMcpUninstall", function()
    local ok, msg = mcp_config.uninstall({ server_name = M.state.config.mcp_server_name })
    if ok then
      logger.info("mcp", msg)
    else
      logger.error("mcp", msg)
    end
  end, {
    desc = "Unregister the agy.nvim MCP stdio bridge from ~/.gemini/config/mcp_config.json",
  })
end

---Initialize `agy.nvim`.
---@param user_config? table
---@return table M
function M.setup(user_config)
  M.state.config = config_mod.apply(user_config)
  logger.set_level(M.state.config.log_level)

  register_commands()

  if M.state.config.auto_register_mcp then
    local ok, err = mcp_config.ensure_installed({ server_name = M.state.config.mcp_server_name })
    if not ok and err then
      logger.warn("mcp", "Auto-registration skipped: " .. tostring(err))
    end
  end

  if M.state.config.auto_start then
    M.start({ silent = true })
  end

  if not M.state.exit_augroup then
    M.state.exit_augroup = vim.api.nvim_create_augroup("AgyNvimLifecycle", { clear = true })
    vim.api.nvim_create_autocmd("VimLeavePre", {
      group = M.state.exit_augroup,
      callback = function()
        pcall(watcher.stop)
        pcall(terminal.close)
        pcall(M.stop)
      end,
    })
  end

  M.state.initialized = true
  return M
end

---@param model_val? string
---@return string|nil
local function short_model_label(model_val)
  if type(model_val) ~= "string" or model_val == "" then
    return nil
  end
  local s = model_val:lower()
  local tier = s:match("%-(xhigh)$") or s:match("%-(high)$") or s:match("%-(medium)$") or s:match("%-(low)$")
  local tier_pretty = ({
    xhigh = "XHigh",
    high = "High",
    medium = "Med",
    low = "Low",
  })[tier or ""]

  local base = nil
  if s:find("orchestrator%-neon") then
    base = "Orch Neon"
  elseif s:find("orchestrator") then
    base = "Orch Carbon"
  elseif s:find("neon") then
    base = "Neon"
  elseif s:find("carbon") then
    base = "Carbon"
  elseif s:find("helium") then
    base = "Helium"
  elseif s:find("hydrogen") then
    base = "Hydrogen"
  elseif s:find("argon") then
    base = "Argon"
  elseif s:find("opus") then
    base = "Opus"
  elseif s:find("sonnet") then
    base = "Sonnet"
  end

  if base and tier_pretty then
    return base .. " " .. tier_pretty
  elseif base then
    return base
  end
  return model_val
end

---Whether an Agy terminal session or pending diff is currently active (ideal for lualine `cond`).
---@return boolean
function M.is_active()
  return terminal.is_running() or diff.pending_count() > 0
end

---Compact statusline string for `lualine.nvim` / custom statuslines.
---@return string
function M.statusline()
  local running = terminal.is_running()
  local diffs = diff.pending_count()
  if not running and diffs == 0 then
    return ""
  end

  local parts = { "󱚣 Agy" }
  local label = short_model_label(M.state.selected_model or M.state.config.model)
  if label then
    parts[#parts + 1] = "· " .. label
  end
  local effort = M.state.selected_effort or M.state.config.effort
  if effort and effort ~= "" then
    parts[#parts + 1] = "(" .. effort .. ")"
  end
  if diffs > 0 then
    parts[#parts + 1] = string.format("[diff:%d]", diffs)
  end
  return table.concat(parts, " ")
end

return M
