---@module 'agy.health'
local M = {}

function M.check()
  local health = vim.health or require("health")
  local start = health.start or health.report_start
  local ok = health.ok or health.report_ok
  local warn = health.warn or health.report_warn
  local err = health.error or health.report_error
  local info = health.info or health.report_info

  start("agy.nvim")

  if vim.fn.has("nvim-0.9.0") == 1 then
    ok("Neovim version >= 0.9.0")
  else
    err("Neovim >= 0.9.0 is required")
  end

  local agy = require("agy")
  local cfg = agy.state.config
  local bin = ((cfg and cfg.terminal_cmd) or "agy"):match("^(%S+)") or "agy"

  if vim.fn.executable(bin) == 1 then
    ok(string.format("Antigravity CLI executable '%s' found (%s)", bin, vim.fn.exepath(bin)))
  else
    err(string.format("Antigravity CLI executable '%s' not found in $PATH", bin))
  end

  local has_snacks, Snacks = pcall(require, "snacks")
  if has_snacks and Snacks and Snacks.terminal then
    ok("snacks.nvim terminal & picker integration available")
  else
    info("snacks.nvim not detected; using built-in native Neovim terminal split")
  end

  if agy.state.server and agy.state.port then
    ok(string.format("MCP HTTP IDE server running on 127.0.0.1:%d", agy.state.port))
    if agy.state.lockfile_path and vim.fn.filereadable(agy.state.lockfile_path) == 1 then
      ok("Lockfile active: " .. agy.state.lockfile_path)
    else
      warn("Lockfile missing at " .. tostring(agy.state.lockfile_path))
    end
  else
    warn("MCP HTTP IDE server is not currently running (run :AgyStart)")
  end

  local mcp_config = require("agy.mcp_config")
  local st = mcp_config.status({ server_name = cfg.mcp_server_name })
  if st.registered and st.matches_current and not st.disabled then
    ok(string.format("MCP stdio bridge registered as '%s' in %s", cfg.mcp_server_name, st.config_path))
  elseif st.registered and st.disabled then
    warn(string.format("MCP server '%s' is disabled in %s", cfg.mcp_server_name, st.config_path))
  elseif st.registered and not st.matches_current then
    warn(
      string.format(
        "MCP server '%s' in %s points to a different path; run :AgyMcpInstall to update",
        cfg.mcp_server_name,
        st.config_path
      )
    )
  else
    warn(string.format("MCP stdio bridge not registered in %s; run :AgyMcpInstall", st.config_path))
  end
end

return M
