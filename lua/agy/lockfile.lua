---@module 'agy.lockfile'
local M = {}

local uv = vim.uv or vim.loop

---@return string
function M.lock_dir()
  local custom = os.getenv("AGY_NVIM_STATE_DIR")
  if custom and custom ~= "" then
    return custom
  end
  return vim.fn.stdpath("state") .. "/agy"
end

---@param port integer
---@return string
function M.lock_path(port)
  return string.format("%s/%d.lock", M.lock_dir(), port)
end

---@param workspaces? string[]
---@return string[]
local function resolve_workspaces(workspaces)
  if type(workspaces) == "table" and #workspaces > 0 then
    return workspaces
  end
  local cwd = vim.fn.fnamemodify(vim.fn.getcwd(), ":p"):gsub("/+$", "")
  local list = { cwd }
  local git_out = vim.fn.systemlist({ "git", "-C", cwd, "rev-parse", "--show-toplevel" })
  if vim.v.shell_error == 0 and git_out and git_out[1] and git_out[1] ~= "" and git_out[1] ~= cwd then
    list[#list + 1] = git_out[1]
  end
  return list
end

---Write a mode-0600 lockfile so the stdio MCP bridge can authenticate to this Neovim instance.
---@param port integer
---@param auth_token string
---@param workspaces? string[]
---@return boolean ok
---@return string path_or_err
function M.create(port, auth_token, workspaces)
  local dir = M.lock_dir()
  pcall(vim.fn.mkdir, dir, "p", "0700")

  local path = M.lock_path(port)
  local payload = vim.json.encode({
    port = port,
    pid = vim.fn.getpid(),
    authToken = auth_token,
    workspaceFolders = resolve_workspaces(workspaces),
    ideName = "Neovim (agy.nvim)",
    updatedAt = os.time(),
  })

  local fd, open_err = uv.fs_open(path, "w", tonumber("600", 8))
  if not fd then
    return false, "Failed to open lockfile " .. path .. ": " .. tostring(open_err)
  end
  local ok_write, write_err = uv.fs_write(fd, payload .. "\n", -1)
  uv.fs_close(fd)
  if not ok_write then
    pcall(os.remove, path)
    return false, "Failed to write lockfile " .. path .. ": " .. tostring(write_err)
  end
  return true, path
end

---Remove the lockfile for `port`.
---@param port? integer
---@return boolean
function M.remove(port)
  if not port then
    return true
  end
  local path = M.lock_path(port)
  if uv.fs_stat(path) then
    local ok = os.remove(path)
    return ok == true
  end
  return true
end

return M
