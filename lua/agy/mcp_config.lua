---@module 'agy.mcp_config'
local M = {}

local utils = require("agy.utils")
local uv = vim.uv or vim.loop

M.DEFAULT_SERVER_NAME = "agy-nvim"

---@param opts? { config_path?: string }
---@return string
function M.get_config_path(opts)
  if opts and type(opts.config_path) == "string" and opts.config_path ~= "" then
    return utils.expand_tilde(opts.config_path)
  end
  local env_override = os.getenv("AGY_MCP_CONFIG_PATH")
  if env_override and env_override ~= "" then
    return utils.expand_tilde(env_override)
  end
  return utils.expand_tilde("~/.gemini/config/mcp_config.json")
end

---@return string|nil
function M.get_bridge_script_path()
  local root = utils.plugin_root()
  if not root then
    return nil
  end
  return root .. "scripts/mcp_stdio_bridge.lua"
end

---@param path string
---@return table|nil
---@return string|nil
local function read_config(path)
  if not uv.fs_stat(path) then
    return { mcpServers = {} }, nil
  end
  local f, err = io.open(path, "r")
  if not f then
    return nil, "Failed to read " .. path .. ": " .. tostring(err)
  end
  local content = f:read("*a")
  f:close()
  if not content or vim.trim(content) == "" then
    return { mcpServers = {} }, nil
  end
  local ok, decoded = pcall(vim.json.decode, content)
  if not ok or type(decoded) ~= "table" then
    return nil, "Invalid JSON in " .. path .. ": " .. tostring(decoded)
  end
  if type(decoded.mcpServers) ~= "table" then
    decoded.mcpServers = {}
  end
  return decoded, nil
end

---@param path string
---@param data table
---@return boolean
---@return string|nil
local function write_config_atomic(path, data)
  local dir = vim.fn.fnamemodify(path, ":h")
  pcall(vim.fn.mkdir, dir, "p")

  local ok_enc, encoded = pcall(vim.json.encode, data)
  if not ok_enc or not encoded then
    return false, "Failed to encode MCP JSON"
  end

  local tmp = string.format("%s.tmp.%d.%d", path, vim.fn.getpid(), uv.hrtime())
  local f, err = io.open(tmp, "wb")
  if not f then
    return false, "Failed to open temp file " .. tmp .. ": " .. tostring(err)
  end
  f:write(encoded .. "\n")
  f:close()

  local ok_ren, ren_err = os.rename(tmp, path)
  if not ok_ren then
    pcall(os.remove, tmp)
    return false, "Failed to rename temp file to " .. path .. ": " .. tostring(ren_err)
  end
  return true, nil
end

---@param opts? { config_path?: string, server_name?: string }
---@return { registered: boolean, matches_current: boolean, disabled: boolean, config_path: string, bridge_path: string|nil, bridge_exists: boolean, error?: string }
function M.status(opts)
  local config_path = M.get_config_path(opts)
  local server_name = (opts and opts.server_name) or M.DEFAULT_SERVER_NAME
  local bridge_path = M.get_bridge_script_path()
  local bridge_exists = bridge_path ~= nil and vim.fn.filereadable(bridge_path) == 1

  local data, err = read_config(config_path)
  if not data then
    return {
      registered = false,
      matches_current = false,
      disabled = false,
      config_path = config_path,
      bridge_path = bridge_path,
      bridge_exists = bridge_exists,
      error = err,
    }
  end

  local entry = data.mcpServers and data.mcpServers[server_name]
  if type(entry) ~= "table" then
    return {
      registered = false,
      matches_current = false,
      disabled = false,
      config_path = config_path,
      bridge_path = bridge_path,
      bridge_exists = bridge_exists,
    }
  end

  local matches = false
  if bridge_path and type(entry.args) == "table" then
    for _, a in ipairs(entry.args) do
      if a == bridge_path then
        matches = true
        break
      end
    end
  end

  return {
    registered = true,
    matches_current = matches,
    disabled = entry.disabled == true,
    config_path = config_path,
    bridge_path = bridge_path,
    bridge_exists = bridge_exists,
  }
end

---@param opts? { config_path?: string, server_name?: string, nvim_cmd?: string }
---@return boolean
---@return string
function M.install(opts)
  local config_path = M.get_config_path(opts)
  local server_name = (opts and opts.server_name) or M.DEFAULT_SERVER_NAME
  local bridge_path = M.get_bridge_script_path()
  if not bridge_path or vim.fn.filereadable(bridge_path) ~= 1 then
    return false, "MCP stdio bridge script not found at " .. tostring(bridge_path)
  end

  local data, err = read_config(config_path)
  if not data then
    return false, err or "Failed to read MCP config"
  end

  local nvim_bin = (opts and opts.nvim_cmd)
    or (vim.fn.executable("nvim") == 1 and "nvim")
    or (vim.v.progpath ~= "" and vim.v.progpath or "nvim")
  data.mcpServers[server_name] = {
    command = nvim_bin,
    args = { "--clean", "-l", bridge_path },
  }

  local ok, werr = write_config_atomic(config_path, data)
  if not ok then
    return false, werr or "Failed to write MCP config"
  end
  return true, string.format("Registered '%s' MCP server in %s", server_name, config_path)
end

---Idempotently ensure the MCP bridge is installed and points to the current plugin path.
---@param opts? { config_path?: string, server_name?: string }
---@return boolean
---@return string|nil
function M.ensure_installed(opts)
  local st = M.status(opts)
  if st.registered and st.matches_current and not st.disabled then
    return true, nil
  end
  return M.install(opts)
end

---@param opts? { config_path?: string, server_name?: string }
---@return boolean
---@return string
function M.uninstall(opts)
  local config_path = M.get_config_path(opts)
  local server_name = (opts and opts.server_name) or M.DEFAULT_SERVER_NAME

  local data, err = read_config(config_path)
  if not data then
    return false, err or "Failed to read MCP config"
  end

  if not data.mcpServers or data.mcpServers[server_name] == nil then
    return true, string.format("MCP server '%s' was not present in %s", server_name, config_path)
  end

  data.mcpServers[server_name] = nil
  local ok, werr = write_config_atomic(config_path, data)
  if not ok then
    return false, werr or "Failed to write MCP config"
  end
  return true, string.format("Removed '%s' MCP server from %s", server_name, config_path)
end

return M
