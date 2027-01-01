---@module 'agy.models'
local M = {}

local logger = require("agy.logger")
local terminal = require("agy.terminal")
local utils = require("agy.utils")

local cached_models = nil
local fetching_models = false

---@param id string
---@param name string
---@return "google"|"third_party"
local function classify_family(id, name)
  local lower_id = (id or ""):lower()
  local lower_name = (name or ""):lower()
  if
    lower_id:find("^gemini")
    or lower_name:find("gemini")
    or lower_name:find("orchestrator")
    or lower_name:find("neon")
    or lower_name:find("carbon")
    or lower_name:find("helium")
    or lower_name:find("hydrogen")
    or lower_name:find("argon")
  then
    return "google"
  end
  return "third_party"
end

---Parse clean `agy models` stdout into Google-prioritized model entries.
---@param raw_stdout string
---@return AgyModelEntry[]
function M.parse_models_output(raw_stdout)
  local cleaned = utils.strip_ansi(raw_stdout or "")
  local google_models = {}
  local other_models = {}
  local seen = {}

  for line in cleaned:gmatch("[^\n]+") do
    local trimmed = vim.trim(line)
    if trimmed ~= "" and not trimmed:find("Fetching available models", 1, true) then
      local id, display = trimmed:match("^([%w%._%-]+)%s%s+(.+)$")
      if id and display then
        display = vim.trim(display)
        if not seen[id] then
          seen[id] = true
          local family = classify_family(id, display)
          local entry = {
            name = display,
            value = id,
            family = family,
          }
          if family == "google" then
            google_models[#google_models + 1] = entry
          else
            other_models[#other_models + 1] = entry
          end
        end
      end
    end
  end

  for _, entry in ipairs(other_models) do
    google_models[#google_models + 1] = entry
  end
  return google_models
end

---@param terminal_cmd string
---@return string
local function extract_agy_bin(terminal_cmd)
  local bin = (terminal_cmd or "agy"):match("^(%S+)")
  return bin or "agy"
end

---Fetch live models asynchronously from `agy models`, caching results.
---@param agy_state table
---@param callback fun(models: AgyModelEntry[])
---@param force_refresh? boolean
function M.get_models_async(agy_state, callback, force_refresh)
  if cached_models and #cached_models > 0 and not force_refresh then
    callback(cached_models)
    return
  end

  local fallback = agy_state.config.models or {}
  local bin = extract_agy_bin(agy_state.config.terminal_cmd)
  if vim.fn.executable(bin) ~= 1 or fetching_models then
    callback(fallback)
    return
  end

  fetching_models = true
  vim.system({ bin, "models" }, { text = true, timeout = 12000 }, function(res)
    vim.schedule(function()
      fetching_models = false
      if res.code == 0 and res.stdout and res.stdout ~= "" then
        local parsed = M.parse_models_output(res.stdout)
        if #parsed > 0 then
          cached_models = parsed
          callback(parsed)
          return
        end
      end
      callback(fallback)
    end)
  end)
end

---Apply a setting switch (model, effort, or mode) to a running or new Agy session.
---@param agy_state table
---@param opts? { fresh?: boolean, extra_args?: string }
---@param summary string
local function apply_session_change(agy_state, opts, summary)
  opts = opts or {}
  local behavior = agy_state.config.model_switch_behavior or "continue"

  if not terminal.is_running() then
    logger.info("models", summary)
    terminal.open(agy_state, { focus = true, extra_args = opts.extra_args })
    return
  end

  if behavior == "next_launch" then
    logger.info("models", summary .. " (will apply on next launch)")
    return
  end

  local extra = opts.extra_args
  if behavior == "continue" and not opts.fresh then
    if not (extra and (extra:find("%-%-continue") or extra:find("%s%-c%s") or extra:find("^%-c$"))) then
      extra = extra and ("--continue " .. extra) or "--continue"
    end
  end

  logger.info("models", summary)
  terminal.restart(agy_state, { focus = true, extra_args = extra })
end

---Interactive Google-first model picker (`:AgySelectModel[!] [args]`).
---@param agy_state table
---@param opts? { fresh?: boolean, extra_args?: string, refresh?: boolean }
function M.select_model(agy_state, opts)
  opts = opts or {}

  local function show_picker(models)
    if not models or #models == 0 then
      logger.error("models", "No Agy models available")
      return
    end
    local current = agy_state.selected_model or agy_state.config.model

    vim.ui.select(models, {
      prompt = "Select Agy Model (Google models prioritized):",
      format_item = function(item)
        local active = (current == item.value) and "● " or "  "
        local badge = (item.family == "google" or classify_family(item.value, item.name) == "google") and "[Google] "
          or "[3P]     "
        return string.format("%s%s%-28s (%s)", active, badge, item.name, item.value)
      end,
    }, function(choice)
      if not choice then
        return
      end
      agy_state.selected_model = choice.value
      apply_session_change(agy_state, opts, "Model → " .. choice.name)
    end)
  end

  -- Show immediately if cached, otherwise warm cache in background or show built-in list right away
  -- so pressing <leader>am feels instantaneous (0ms latency) while refreshing cache asynchronously!
  if cached_models and not opts.refresh then
    show_picker(cached_models)
  elseif opts.refresh then
    logger.info("models", "Refreshing available models from `agy models`...")
    M.get_models_async(agy_state, show_picker, true)
  else
    show_picker(agy_state.config.models)
    -- Warm live cache in the background for next invocation
    M.get_models_async(agy_state, function() end, true)
  end
end

---Interactive reasoning effort picker (`:AgySelectEffort[!]`).
---@param agy_state table
---@param opts? { fresh?: boolean }
function M.select_effort(agy_state, opts)
  local efforts = agy_state.config.efforts or {}
  local current = agy_state.selected_effort or agy_state.config.effort or ""

  vim.ui.select(efforts, {
    prompt = "Select Agy Reasoning Effort:",
    format_item = function(item)
      local active = (current == item.value) and "● " or "  "
      return active .. item.name
    end,
  }, function(choice)
    if not choice then
      return
    end
    agy_state.selected_effort = choice.value ~= "" and choice.value or nil
    local label = choice.value ~= "" and choice.value or "default"
    apply_session_change(agy_state, opts, "Reasoning effort → " .. label)
  end)
end

---Interactive execution mode picker (`:AgySelectMode[!]`).
---@param agy_state table
---@param opts? { fresh?: boolean }
function M.select_mode(agy_state, opts)
  local modes = agy_state.config.modes or {}
  local current = agy_state.selected_mode or agy_state.config.mode or ""

  vim.ui.select(modes, {
    prompt = "Select Agy Execution Mode:",
    format_item = function(item)
      local active = (current == item.value) and "● " or "  "
      return active .. item.name
    end,
  }, function(choice)
    if not choice then
      return
    end
    agy_state.selected_mode = choice.value ~= "" and choice.value or nil
    local label = choice.value ~= "" and choice.value or "default"
    apply_session_change(agy_state, opts, "Execution mode → " .. label)
  end)
end

---Parse `agy conversations list` table output.
---@param raw_stdout string
---@return { id: string, size: string, modified: string, status: string, title: string }[]
function M.parse_conversations_output(raw_stdout)
  local cleaned = utils.strip_ansi(raw_stdout or "")
  local items = {}
  for line in cleaned:gmatch("[^\n]+") do
    -- Format: <uuid>  <size>  <YYYY-MM-DD HH:MM>  <status>  <title>
    local id, size, modified, status, title =
      line:match("^([%x]+%-[%x]+%-[%x]+%-[%x]+%-[%x]+)%s%s+(.-)%s%s+(%d%d%d%d%-%d%d%-%d%d%s+%d%d:%d%d)%s%s+(%S+)%s%s+(.+)$")
    if id then
      items[#items + 1] = {
        id = id,
        size = vim.trim(size),
        modified = vim.trim(modified),
        status = vim.trim(status),
        title = vim.trim(title),
      }
    end
  end
  return items
end

---Interactive saved-conversation picker (`:AgyConversations`).
---@param agy_state table
function M.pick_conversation(agy_state)
  local bin = extract_agy_bin(agy_state.config.terminal_cmd)
  if vim.fn.executable(bin) ~= 1 then
    logger.error("conversations", "Executable not found: " .. bin)
    return
  end

  vim.system({ bin, "conversations", "list", "--limit", "50", "--sort", "age" }, { text = true }, function(res)
    vim.schedule(function()
      if res.code ~= 0 then
        logger.error("conversations", "Failed to list conversations: " .. vim.trim(res.stderr or ""))
        return
      end
      local convs = M.parse_conversations_output(res.stdout or "")
      if #convs == 0 then
        logger.info("conversations", "No saved Agy conversations found")
        return
      end

      vim.ui.select(convs, {
        prompt = "Resume Agy Conversation:",
        format_item = function(c)
          local badge = c.status == "active" and "● " or "  "
          return string.format("%s%-44s  [%s · %s]", badge, c.title, c.modified, c.size)
        end,
      }, function(choice)
        if not choice then
          return
        end
        terminal.open(agy_state, {
          focus = true,
          extra_args = "--conversation " .. vim.fn.shellescape(choice.id),
        })
      end)
    end)
  end)
end

---@param fraction number
---@param width integer
---@return string
local function render_bar(fraction, width)
  local clamped = math.max(0, math.min(1, tonumber(fraction) or 0))
  local filled = math.floor(clamped * width + 0.5)
  return string.rep("█", filled) .. string.rep("░", width - filled)
end

---Show a floating Google AI / Antigravity quota dashboard (`:AgyUsage`).
---@param agy_state table
function M.show_usage(agy_state)
  local bin = extract_agy_bin(agy_state.config.terminal_cmd)
  if vim.fn.executable(bin) ~= 1 then
    logger.error("usage", "Executable not found: " .. bin)
    return
  end

  logger.info("usage", "Fetching Agy quota usage...")
  vim.system({ bin, "usage", "--json" }, { text = true, timeout = 12000 }, function(res)
    vim.schedule(function()
      if res.code ~= 0 then
        logger.error("usage", "agy usage failed: " .. vim.trim(res.stderr or res.stdout or ""))
        return
      end
      local cleaned = utils.strip_ansi(res.stdout or "")
      local json_str = cleaned:match("(%b{})")
      local ok, data = pcall(vim.json.decode, json_str or "")
      if not ok or type(data) ~= "table" then
        logger.error("usage", "Failed to decode `agy usage --json` output")
        return
      end

      local lines = {
        "  Google Antigravity Quota Usage",
        "  " .. string.rep("─", 52),
      }

      local active_model = agy_state.selected_model or agy_state.config.model or "(settings default)"
      local active_effort = agy_state.selected_effort or agy_state.config.effort or "(default)"
      lines[#lines + 1] = string.format("  Session Model:  %s   Effort: %s", active_model, active_effort)
      lines[#lines + 1] = ""

      local groups = (((data.command or {}).data or {}).groups) or {}
      for _, group in ipairs(groups) do
        lines[#lines + 1] = "  ● " .. tostring(group.name or "Models")
        for _, bucket in ipairs(group.buckets or {}) do
          local frac = tonumber(bucket.remaining_fraction) or 0
          local pct = math.floor(frac * 100 + 0.5)
          local bar = render_bar(frac, 18)
          lines[#lines + 1] = string.format("    %-26s %s %3d%%", tostring(bucket.name or bucket.window), bar, pct)
          if type(bucket.description) == "string" and bucket.description ~= "" then
            lines[#lines + 1] = "      " .. bucket.description
          elseif type(bucket.reset_time) == "string" and bucket.reset_time ~= "" then
            lines[#lines + 1] = "      Resets at " .. bucket.reset_time
          end
        end
        lines[#lines + 1] = ""
      end

      lines[#lines + 1] = "  Press q or <Esc> to close"

      local buf = vim.api.nvim_create_buf(false, true)
      vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
      vim.bo[buf].modifiable = false
      vim.bo[buf].bufhidden = "wipe"
      vim.bo[buf].filetype = "agy_usage"

      local max_w = 58
      for _, l in ipairs(lines) do
        max_w = math.max(max_w, vim.fn.strdisplaywidth(l) + 4)
      end
      local width = math.min(max_w, math.max(40, vim.o.columns - 6))
      local height = math.min(#lines, math.max(8, vim.o.lines - 6))

      local win = vim.api.nvim_open_win(buf, true, {
        relative = "editor",
        width = width,
        height = height,
        row = math.floor((vim.o.lines - height) / 2),
        col = math.floor((vim.o.columns - width) / 2),
        style = "minimal",
        border = "rounded",
        title = " Agy Quota ",
        title_pos = "center",
      })
      vim.wo[win].cursorline = false

      local function close_win()
        if vim.api.nvim_win_is_valid(win) then
          vim.api.nvim_win_close(win, true)
        end
      end
      vim.keymap.set("n", "q", close_win, { buffer = buf, silent = true, nowait = true })
      vim.keymap.set("n", "<Esc>", close_win, { buffer = buf, silent = true, nowait = true })
    end)
  end)
end

return M
