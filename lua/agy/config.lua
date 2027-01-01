---@module 'agy.config'
local M = {}

---@class AgyModelEntry
---@field name string
---@field value string
---@field family? "google"|"third_party"

---@class AgyConfig
M.defaults = {
  port_range = { min = 10000, max = 65535 },
  auto_start = true,
  auto_register_mcp = true,
  mcp_server_name = "agy-nvim",
  terminal_cmd = "agy",
  default_args = {},
  model = nil, -- optional default --model value
  effort = nil, -- optional default --effort (none|low|medium|high|xhigh|max)
  mode = nil, -- optional default --mode (accept-edits|auto|plan)
  -- How :AgySelectModel / :AgySelectEffort / :AgySelectMode behave when agy is already running:
  -- "continue" restarts agy with `--continue` so the active conversation resumes on the new setting;
  -- "restart" starts a fresh session; "next_launch" saves for the next launch without restarting.
  model_switch_behavior = "continue",
  env = {},
  log_level = "info",
  track_selection = true,
  focus_after_send = false,
  auto_reload = true, -- live-reload open Neovim buffers in real time as agy edits files on disk
  auto_reload_debounce_ms = 200,
  visual_demotion_delay_ms = 50,
  diff_opts = {
    layout = "vertical", -- "vertical" | "horizontal"
    open_in_new_tab = false, -- open side-by-side next to existing code in current tab
    keep_terminal_focus = true, -- keep cursor in agy terminal after diff opens
    on_new_file_reject = "keep_empty", -- "keep_empty" | "close_window"
    auto_resize_terminal = true,
  },
  terminal = {
    provider = "auto", -- "auto" | "snacks" | "native"
    split_side = "right", -- "left" | "right"
    split_width_percentage = 0.18,
    diff_split_width_percentage = nil,
    auto_close = true,
    auto_insert = true,
    cwd = nil,
    git_repo_cwd = false,
    cwd_provider = nil,
    snacks_win_opts = {},
    nav_keys = true, -- map Ctrl-hjkl and Alt-Arrows in Agy terminal-mode to jump directly to adjacent panes
    startup_settle_ms = 400,
    startup_max_wait_ms = 1600,
  },
  -- Built-in Google-first model catalog matching `agy models` (refreshed dynamically on demand).
  models = {
    { name = "Gemini Neon (High)", value = "gemini-4-neon-high", family = "google" },
    { name = "Gemini Neon (XHigh)", value = "gemini-4-neon-xhigh", family = "google" },
    { name = "Gemini Neon (Medium)", value = "gemini-4-neon-medium", family = "google" },
    { name = "Gemini Neon (Low)", value = "gemini-4-neon-low", family = "google" },
    { name = "Gemini Carbon (High)", value = "gemini-4-carbon-high", family = "google" },
    { name = "Gemini Carbon (Medium)", value = "gemini-4-carbon-medium", family = "google" },
    { name = "Gemini Carbon (Low)", value = "gemini-4-carbon-low", family = "google" },
    { name = "Gemini Helium (High)", value = "gemini-helium-high", family = "google" },
    { name = "Gemini Helium (XHigh)", value = "gemini-helium-xhigh", family = "google" },
    { name = "Gemini Helium (Medium)", value = "gemini-helium-medium", family = "google" },
    { name = "Gemini Helium (Low)", value = "gemini-helium-low", family = "google" },
    { name = "Gemini Hydrogen (High)", value = "gemini-4-hydrogen-high", family = "google" },
    { name = "Gemini Hydrogen (XHigh)", value = "gemini-4-hydrogen-xhigh", family = "google" },
    { name = "Gemini Hydrogen (Medium)", value = "gemini-4-hydrogen-medium", family = "google" },
    { name = "Gemini Hydrogen (Low)", value = "gemini-4-hydrogen-low", family = "google" },
    { name = "Orchestrator (Neon)", value = "gemini-pro-orchestrator-neon", family = "google" },
    { name = "Orchestrator (Carbon)", value = "gemini-pro-orchestrator", family = "google" },
    { name = "Claude Opus 5.5 (High)", value = "claude-opus-5-5-high", family = "third_party" },
    { name = "Claude Opus 5.5 (Medium)", value = "claude-opus-5-5-medium", family = "third_party" },
    { name = "Claude Opus 5.5 (Low)", value = "claude-opus-5-5-low", family = "third_party" },
    { name = "Claude Sonnet 5.5 (High)", value = "claude-sonnet-5-5-high", family = "third_party" },
    { name = "Claude Sonnet 5.5 (Medium)", value = "claude-sonnet-5-5-medium", family = "third_party" },
    { name = "Claude Sonnet 5.5 (Low)", value = "claude-sonnet-5-5-low", family = "third_party" },
  },
  efforts = {
    { name = "Default (model default)", value = "" },
    { name = "None (fastest, no extra thinking)", value = "none" },
    { name = "Low", value = "low" },
    { name = "Medium", value = "medium" },
    { name = "High", value = "high" },
    { name = "XHigh (extra deep reasoning)", value = "xhigh" },
    { name = "Max (maximum reasoning budget)", value = "max" },
  },
  modes = {
    { name = "Default (from settings.json)", value = "" },
    { name = "Accept Edits (auto-apply file edits)", value = "accept-edits" },
    { name = "Auto (autonomous execution)", value = "auto" },
    { name = "Plan (research & plan before editing)", value = "plan" },
  },
  slash_commands = {
    { slash = "/plan", kind = "prompt", desc = "Research codebase & draft a step-by-step plan before editing" },
    { slash = "/fast", kind = "immediate", desc = "Switch to direct, low-overhead fast execution" },
    { slash = "/goal", kind = "prompt", desc = "Run thoroughly toward a goal without stopping early" },
    { slash = "/grill-me", kind = "prompt", desc = "Interactive interview to resolve design decisions" },
    { slash = "/boost", kind = "prompt", desc = "Deep thinking, multiple perspectives & rigorous verification" },
    { slash = "/teamwork", kind = "prompt", desc = "Coordinate a team of autonomous agents on a large project" },
    { slash = "/browser", kind = "prompt", desc = "Web browsing, searching, or web app interaction" },
    { slash = "/learn", kind = "prompt", desc = "Persist a correction or setup lesson for future tasks" },
    { slash = "/schedule", kind = "prompt", desc = "Schedule a recurring instruction or one-shot timer" },
    { slash = "/compact", kind = "immediate", desc = "Compact & summarize conversation to free context window" },
    { slash = "/clear", kind = "immediate", desc = "Clear conversation history and start fresh" },
    { slash = "/resume", kind = "overlay", desc = "Open Agy interactive conversation switcher" },
    { slash = "/agents", kind = "overlay", desc = "Open subagent & background tasks panel" },
    { slash = "/context", kind = "immediate", desc = "Inspect context window capacity & token usage" },
    { slash = "/usage", kind = "immediate", desc = "Print plan quota summary inside Agy" },
    { slash = "/mcp", kind = "overlay", desc = "Inspect, restart, or authenticate MCP servers" },
  },
}

local VALID_LOG_LEVELS = { trace = true, debug = true, info = true, warn = true, error = true }
local VALID_SWITCH_BEHAVIORS = { continue = true, restart = true, next_launch = true }
local VALID_PROVIDERS = { auto = true, snacks = true, native = true }

---@param cfg table
---@return boolean
function M.validate(cfg)
  assert(type(cfg) == "table", "config must be a table")
  assert(
    type(cfg.port_range) == "table"
      and type(cfg.port_range.min) == "number"
      and type(cfg.port_range.max) == "number"
      and cfg.port_range.min > 0
      and cfg.port_range.max <= 65535
      and cfg.port_range.min <= cfg.port_range.max,
    "Invalid port_range"
  )
  assert(type(cfg.auto_start) == "boolean", "auto_start must be a boolean")
  assert(type(cfg.auto_register_mcp) == "boolean", "auto_register_mcp must be a boolean")
  assert(cfg.terminal_cmd == nil or type(cfg.terminal_cmd) == "string", "terminal_cmd must be nil or string")
  assert(VALID_LOG_LEVELS[cfg.log_level], "Invalid log_level: " .. tostring(cfg.log_level))
  assert(
    VALID_SWITCH_BEHAVIORS[cfg.model_switch_behavior],
    "model_switch_behavior must be 'continue', 'restart', or 'next_launch'"
  )
  assert(type(cfg.track_selection) == "boolean", "track_selection must be a boolean")
  assert(type(cfg.focus_after_send) == "boolean", "focus_after_send must be a boolean")
  assert(type(cfg.auto_reload) == "boolean", "auto_reload must be a boolean")

  assert(type(cfg.terminal) == "table", "terminal must be a table")
  assert(VALID_PROVIDERS[cfg.terminal.provider], "terminal.provider must be 'auto', 'snacks', or 'native'")
  assert(
    cfg.terminal.split_side == "left" or cfg.terminal.split_side == "right",
    "terminal.split_side must be 'left' or 'right'"
  )
  assert(
    type(cfg.terminal.split_width_percentage) == "number"
      and cfg.terminal.split_width_percentage > 0
      and cfg.terminal.split_width_percentage < 1,
    "terminal.split_width_percentage must be between 0 and 1"
  )

  assert(type(cfg.diff_opts) == "table", "diff_opts must be a table")
  assert(
    cfg.diff_opts.layout == "vertical" or cfg.diff_opts.layout == "horizontal",
    "diff_opts.layout must be 'vertical' or 'horizontal'"
  )
  assert(type(cfg.diff_opts.open_in_new_tab) == "boolean", "diff_opts.open_in_new_tab must be a boolean")
  assert(type(cfg.diff_opts.keep_terminal_focus) == "boolean", "diff_opts.keep_terminal_focus must be a boolean")

  assert(type(cfg.models) == "table" and #cfg.models > 0, "models must be a non-empty table")
  for i, m in ipairs(cfg.models) do
    assert(type(m) == "table" and type(m.name) == "string" and m.name ~= "", "models[" .. i .. "].name invalid")
    assert(type(m.value) == "string" and m.value ~= "", "models[" .. i .. "].value invalid")
  end

  return true
end

---@param user_config? table
---@return AgyConfig
function M.apply(user_config)
  local cfg = vim.deepcopy(M.defaults)
  if type(user_config) == "table" then
    cfg = vim.tbl_deep_extend("force", cfg, user_config)
  end
  if not cfg.terminal_cmd or cfg.terminal_cmd == "" then
    cfg.terminal_cmd = "agy"
  end
  M.validate(cfg)
  return cfg
end

return M
