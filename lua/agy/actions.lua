---@module 'agy.actions'
---Editor-driven quick actions for agy.nvim:
---  - M.send_diagnostics: format & send buffer/range/workspace LSP diagnostics to Agy
---  - M.ask: inline floating prompt from Normal or Visual mode with automatic @file/#line context
local M = {}

local logger = require("agy.logger")
local selection = require("agy.selection")
local terminal = require("agy.terminal")
local utils = require("agy.utils")

local SEVERITY_LABELS = {
  [vim.diagnostic.severity.ERROR] = "Error",
  [vim.diagnostic.severity.WARN] = "Warning",
  [vim.diagnostic.severity.INFO] = "Info",
  [vim.diagnostic.severity.HINT] = "Hint",
}

---@param agy_state table
---@return string
local function get_base_cwd(agy_state)
  return terminal.get_cwd()
    or utils.resolve_cwd(agy_state.config.terminal.cwd, agy_state.config.terminal.git_repo_cwd)
end

---@param buf integer
---@param s_line? integer 1-based inclusive
---@param e_line? integer 1-based inclusive
---@return table[]
local function collect_buffer_diagnostics(buf, s_line, e_line)
  local raw = vim.diagnostic.get(buf)
  local filtered = {}
  for _, d in ipairs(raw) do
    local lnum1 = (d.lnum or 0) + 1
    local end_lnum1 = (d.end_lnum or d.lnum or 0) + 1
    local in_range = true
    if s_line and e_line then
      in_range = not (end_lnum1 < s_line or lnum1 > e_line)
    end
    if in_range then
      filtered[#filtered + 1] = d
    end
  end
  table.sort(filtered, function(a, b)
    if (a.lnum or 0) ~= (b.lnum or 0) then
      return (a.lnum or 0) < (b.lnum or 0)
    end
    if (a.severity or 99) ~= (b.severity or 99) then
      return (a.severity or 99) < (b.severity or 99)
    end
    return (a.col or 0) < (b.col or 0)
  end)
  return filtered
end

---@param diags table[]
---@return string[]
local function format_diagnostic_lines(diags)
  local lines = {}
  for _, d in ipairs(diags) do
    local line1 = (d.lnum or 0) + 1
    local col1 = (d.col or 0) + 1
    local sev = SEVERITY_LABELS[d.severity] or "Info"
    local msg = tostring(d.message or ""):gsub("%s*\n%s*", " ")
    local meta_parts = {}
    if type(d.source) == "string" and d.source ~= "" then
      meta_parts[#meta_parts + 1] = d.source:gsub("%.$", "")
    end
    if d.code ~= nil and tostring(d.code) ~= "" then
      meta_parts[#meta_parts + 1] = tostring(d.code)
    end
    local suffix = #meta_parts > 0 and (" (" .. table.concat(meta_parts, "/") .. ")") or ""
    lines[#lines + 1] = string.format("- L%d:%d [%s] %s%s", line1, col1, sev, msg, suffix)
  end
  return lines
end

---Build formatted diagnostic prompt payload for a buffer/range or workspace.
---@param agy_state table
---@param opts? { scope?: "buffer"|"line"|"workspace", line1?: integer, line2?: integer, submit?: boolean }
---@return string|nil payload
---@return integer count
---@return string|nil err
function M.build_diagnostics_payload(agy_state, opts)
  opts = opts or {}
  local base_cwd = get_base_cwd(agy_state)
  local scope = opts.scope or "buffer"

  if scope == "workspace" then
    local sections = {}
    local total = 0
    for _, buf in ipairs(vim.api.nvim_list_bufs()) do
      if vim.api.nvim_buf_is_loaded(buf) and vim.bo[buf].buftype == "" then
        local path = vim.api.nvim_buf_get_name(buf)
        if path ~= "" then
          local diags = collect_buffer_diagnostics(buf)
          if #diags > 0 then
            local fmt = utils.format_mention(path, nil, nil, base_cwd)
            local header = fmt and fmt.mention or ("@" .. path)
            local block = { header }
            for _, l in ipairs(format_diagnostic_lines(diags)) do
              block[#block + 1] = l
            end
            sections[#sections + 1] = table.concat(block, "\n")
            total = total + #diags
          end
        end
      end
    end
    if total == 0 then
      return nil, 0, "No LSP diagnostics across open buffers"
    end
    return table.concat(sections, "\n\n"), total, nil
  end

  local buf = vim.api.nvim_get_current_buf()
  local path = vim.api.nvim_buf_get_name(buf)
  if not path or path == "" or vim.bo[buf].buftype ~= "" then
    return nil, 0, "Current buffer is not a file on disk"
  end

  local s_line, e_line = opts.line1, opts.line2
  if scope == "line" and not s_line then
    local cur = vim.api.nvim_win_get_cursor(0)[1]
    s_line, e_line = cur, cur
  end

  local diags = collect_buffer_diagnostics(buf, s_line, e_line)
  if #diags == 0 then
    local where = (s_line and e_line) and string.format("lines %d-%d", s_line, e_line) or "current buffer"
    return nil, 0, "No LSP diagnostics in " .. where
  end

  local fmt, ferr = utils.format_mention(path, s_line, e_line, base_cwd)
  if not fmt then
    return nil, 0, ferr
  end

  local lines = { fmt.mention }
  for _, l in ipairs(format_diagnostic_lines(diags)) do
    lines[#lines + 1] = l
  end
  return table.concat(lines, "\n"), #diags, nil
end

---Send LSP diagnostics from current buffer, visual range, cursor line, or workspace to Agy.
---@param agy_state table
---@param opts? { scope?: "buffer"|"line"|"workspace", line1?: integer, line2?: integer, submit?: boolean }
---@return boolean ok
function M.send_diagnostics(agy_state, opts)
  opts = opts or {}
  local payload, count, err = M.build_diagnostics_payload(agy_state, opts)
  if not payload then
    logger.info("diagnostics", err or "No diagnostics found")
    return false
  end

  local submit = opts.submit == true
  local text = submit and ("Fix these LSP diagnostics:\n" .. payload) or (payload .. "\n")

  local ok, send_err = terminal.send_text(agy_state, text, {
    submit = submit,
    focus = agy_state.config.focus_after_send,
  })
  if not ok then
    logger.error("diagnostics", tostring(send_err))
    return false
  end

  logger.info(
    "diagnostics",
    string.format("%s %d diagnostic(s) to Agy", submit and "Submitted" or "Sent", count)
  )
  return true
end

---Resolve optional `@file` or `@file#Lstart-end` context for `:AgyAsk`.
---@param agy_state table
---@param opts? { has_visual?: boolean, line1?: integer, line2?: integer, no_context?: boolean }
---@return string|nil mention
local function resolve_ask_context(agy_state, opts)
  opts = opts or {}
  if opts.no_context then
    return nil
  end
  local base_cwd = get_base_cwd(agy_state)

  if opts.has_visual then
    local path, s_line, e_line = selection.resolve_visual_range(opts.line1, opts.line2)
    if path then
      local fmt = utils.format_mention(path, s_line, e_line, base_cwd)
      if fmt then
        return fmt.mention
      end
    end
    return nil
  end

  local buf = vim.api.nvim_get_current_buf()
  if vim.bo[buf].buftype == "" then
    local path = vim.api.nvim_buf_get_name(buf)
    if path and path ~= "" and vim.fn.filereadable(path) == 1 then
      local fmt = utils.format_mention(path, nil, nil, base_cwd)
      if fmt then
        return fmt.mention
      end
    end
  end
  return nil
end

---Inline Quick-Ask (`:AgyAsk[!] [prompt]`): opens a prompt over your code (or uses direct args),
---attaches `@file` (Normal mode) or `@file#Lstart-end` (Visual mode; `!` skips file context),
---and submits straight to Agy without leaving your editor buffer.
---@param agy_state table
---@param opts? { prompt?: string, has_visual?: boolean, line1?: integer, line2?: integer, no_context?: boolean }
function M.ask(agy_state, opts)
  opts = opts or {}
  local mention = resolve_ask_context(agy_state, opts)

  local function dispatch_prompt(input)
    local trimmed = type(input) == "string" and vim.trim(input) or ""
    if trimmed == "" then
      return
    end
    local full = mention and (mention .. " " .. trimmed) or trimmed
    local ok, err = terminal.send_text(agy_state, full, {
      submit = true,
      focus = agy_state.config.focus_after_send,
    })
    if not ok then
      logger.error("ask", tostring(err))
    end
  end

  if opts.prompt and vim.trim(opts.prompt) ~= "" then
    dispatch_prompt(opts.prompt)
    return
  end

  local prompt_label = mention and string.format("Ask Agy (%s): ", mention) or "Ask Agy: "
  vim.ui.input({ prompt = prompt_label }, function(input)
    if input == nil then
      return
    end
    dispatch_prompt(input)
  end)
end

---Execute or pick an `agy` workflow slash command (`:AgySlash[!] [command] [prompt]`).
---  - `immediate` commands (`/compact`, `/clear`, `/fast`, etc.) submit right away.
---  - `overlay` commands (`/resume`, `/agents`, `/mcp`) submit and focus the Agy TUI.
---  - `prompt` workflows (`/plan`, `/goal`, `/grill-me`, `/boost`, etc.) attach `@file` or
---    `@file#Lstart-end` context and prompt for instructions (empty `<CR>` inserts into Agy TUI).
---@param agy_state table
---@param opts? { raw_args?: string, has_visual?: boolean, line1?: integer, line2?: integer, no_context?: boolean }
function M.slash(agy_state, opts)
  opts = opts or {}
  local catalog = agy_state.config.slash_commands or {}
  local mention = resolve_ask_context(agy_state, opts)

  ---@param entry { slash: string, kind?: string, desc?: string }
  ---@param explicit_prompt? string
  local function execute_slash(entry, explicit_prompt)
    local cmd_token = entry.slash:sub(1, 1) == "/" and entry.slash or ("/" .. entry.slash)
    local kind = entry.kind or "prompt"

    if kind == "immediate" and (not explicit_prompt or explicit_prompt == "") then
      terminal.send_text(agy_state, cmd_token, {
        submit = true,
        focus = agy_state.config.focus_after_send,
      })
      return
    end

    if kind == "overlay" and (not explicit_prompt or explicit_prompt == "") then
      terminal.send_text(agy_state, cmd_token, {
        submit = true,
        focus = true,
      })
      return
    end

    if explicit_prompt and vim.trim(explicit_prompt) ~= "" then
      local body = mention and (mention .. " " .. vim.trim(explicit_prompt)) or vim.trim(explicit_prompt)
      terminal.send_text(agy_state, cmd_token .. " " .. body, {
        submit = true,
        focus = agy_state.config.focus_after_send,
      })
      return
    end

    local ctx_hint = mention and (" (" .. mention .. ")") or ""
    vim.ui.input({
      prompt = string.format("%s%s [Enter empty to continue in Agy]: ", cmd_token, ctx_hint),
    }, function(input)
      if input == nil then
        return
      end
      local trimmed = vim.trim(input)
      if trimmed == "" then
        local prefix = mention and (cmd_token .. " " .. mention .. " ") or (cmd_token .. " ")
        terminal.send_text(agy_state, prefix, {
          submit = false,
          focus = true,
        })
      else
        local body = mention and (mention .. " " .. trimmed) or trimmed
        terminal.send_text(agy_state, cmd_token .. " " .. body, {
          submit = true,
          focus = agy_state.config.focus_after_send,
        })
      end
    end)
  end

  local raw = type(opts.raw_args) == "string" and vim.trim(opts.raw_args) or ""
  if raw ~= "" then
    local first, rest = raw:match("^(%S+)%s*(.*)$")
    local normalized = first:sub(1, 1) == "/" and first or ("/" .. first)
    local matched = nil
    for _, item in ipairs(catalog) do
      if item.slash == normalized then
        matched = item
        break
      end
    end
    execute_slash(matched or { slash = normalized, kind = "prompt" }, rest ~= "" and rest or nil)
    return
  end

  if #catalog == 0 then
    logger.warn("slash", "No Agy slash commands configured")
    return
  end

  vim.ui.select(catalog, {
    prompt = mention and string.format("Agy Workflow (%s):", mention) or "Agy Workflow / Slash Command:",
    format_item = function(item)
      return string.format("%-14s — %s", item.slash, item.desc or "")
    end,
  }, function(choice)
    if not choice then
      return
    end
    execute_slash(choice, nil)
  end)
end

return M
