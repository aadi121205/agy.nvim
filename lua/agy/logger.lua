---@module 'agy.logger'
local M = {}

local LEVELS = {
  trace = { rank = 1, vim_level = vim.log.levels.DEBUG },
  debug = { rank = 2, vim_level = vim.log.levels.DEBUG },
  info = { rank = 3, vim_level = vim.log.levels.INFO },
  warn = { rank = 4, vim_level = vim.log.levels.WARN },
  error = { rank = 5, vim_level = vim.log.levels.ERROR },
}

M.current_level = "info"

---@param level string
function M.set_level(level)
  if LEVELS[level] then
    M.current_level = level
  end
end

---@param level string
---@param component string
---@param msg string
local function emit(level, component, msg)
  local cfg = LEVELS[level]
  local threshold = LEVELS[M.current_level] or LEVELS.info
  if not cfg or cfg.rank < threshold.rank then
    return
  end
  local prefix = component and component ~= "" and string.format("[agy.nvim:%s] ", component) or "[agy.nvim] "
  local text = prefix .. tostring(msg)
  vim.schedule(function()
    vim.notify(text, cfg.vim_level, { title = "agy.nvim" })
  end)
end

function M.trace(component, msg)
  emit("trace", component, msg)
end

function M.debug(component, msg)
  emit("debug", component, msg)
end

function M.info(component, msg)
  emit("info", component, msg)
end

function M.warn(component, msg)
  emit("warn", component, msg)
end

function M.error(component, msg)
  emit("error", component, msg)
end

return M
