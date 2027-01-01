#!/usr/bin/env -S nvim --clean -l
---Zero-dependency MCP Stdio-to-Neovim bridge for `agy` CLI (`nvim --clean -l`).
---Discovers the live agy.nvim instance via AGY_NVIM_LOCKFILE or workspace lockfile matching,
---and forwards MCP tool calls over authenticated localhost HTTP.

local uv = vim.uv or vim.loop

-- Locate plugin root so we can share the canonical tool schemas directly
local script_path = debug.getinfo(1, "S").source:sub(2)
local plugin_root = vim.fn.fnamemodify(script_path, ":p:h:h")
package.path = plugin_root .. "/lua/?.lua;" .. plugin_root .. "/lua/?/init.lua;" .. package.path

local ok_tools, tools_mod = pcall(require, "agy.tools")
local TOOL_SCHEMAS = (ok_tools and tools_mod and tools_mod.TOOL_SCHEMAS) or {}

---@param pid integer
---@return boolean
local function is_pid_alive(pid)
  if type(pid) ~= "number" or pid <= 0 then
    return false
  end
  local ok = uv.kill(pid, 0)
  return ok == 0
end

---@param path string
---@return table|nil
local function read_lockfile(path)
  local f = io.open(path, "r")
  if not f then
    return nil
  end
  local raw = f:read("*a")
  f:close()
  if not raw or raw == "" then
    return nil
  end
  local ok, data = pcall(vim.json.decode, raw)
  if not ok or type(data) ~= "table" then
    return nil
  end
  if type(data.port) ~= "number" or type(data.authToken) ~= "string" then
    return nil
  end
  if not is_pid_alive(tonumber(data.pid) or -1) then
    pcall(os.remove, path)
    return nil
  end
  return data
end

---@return string
local function default_lock_dir()
  local custom = os.getenv("AGY_NVIM_STATE_DIR")
  if custom and custom ~= "" then
    return custom
  end
  return vim.fn.stdpath("state") .. "/agy"
end

---Find the best live Neovim lockfile for this `agy` session.
---@return table|nil lock
local function discover_lockfile()
  local explicit = os.getenv("AGY_NVIM_LOCKFILE")
  if explicit and explicit ~= "" then
    local lock = read_lockfile(explicit)
    if lock then
      return lock
    end
  end

  local dir = default_lock_dir()
  local handle = uv.fs_scandir(dir)
  if not handle then
    return nil
  end

  local target_cwd = os.getenv("AGY_NVIM_WORKSPACE") or uv.cwd() or ""
  target_cwd = target_cwd:gsub("/+$", "")

  local best_lock = nil
  local best_score = -1
  local best_time = -1

  while true do
    local name, ftype = uv.fs_scandir_next(handle)
    if not name then
      break
    end
    if (ftype == "file" or ftype == nil) and name:match("%.lock$") then
      local lock = read_lockfile(dir .. "/" .. name)
      if lock then
        local score = 0
        for _, folder in ipairs(lock.workspaceFolders or {}) do
          local clean_folder = tostring(folder):gsub("/+$", "")
          if clean_folder == target_cwd then
            score = math.max(score, 1000 + #clean_folder)
          elseif target_cwd:sub(1, #clean_folder + 1) == (clean_folder .. "/") then
            score = math.max(score, 500 + #clean_folder)
          elseif clean_folder:sub(1, #target_cwd + 1) == (target_cwd .. "/") then
            score = math.max(score, 250 + #target_cwd)
          end
        end
        local updated = tonumber(lock.updatedAt) or 0
        if score > best_score or (score == best_score and updated > best_time) then
          best_lock = lock
          best_score = score
          best_time = updated
        end
      end
    end
  end

  return best_lock
end

---Forward a JSON-RPC request to Neovim's HTTP MCP server asynchronously.
---@param lock table
---@param rpc_msg table
---@param callback fun(resp_table: table|nil, err_str: string|nil)
local function forward_http(lock, rpc_msg, callback)
  local client = uv.new_tcp()
  if not client then
    callback(nil, "Failed to allocate TCP client")
    return
  end

  local body = vim.json.encode(rpc_msg)
  local done = false
  local function finish(resp, err)
    if done then
      return
    end
    done = true
    if not client:is_closing() then
      client:close()
    end
    callback(resp, err)
  end

  client:connect("127.0.0.1", lock.port, function(conn_err)
    if conn_err then
      finish(nil, "Connect failed: " .. tostring(conn_err))
      return
    end

    local req = table.concat({
      "POST /mcp HTTP/1.1",
      string.format("Host: 127.0.0.1:%d", lock.port),
      "Authorization: Bearer " .. lock.authToken,
      "Content-Type: application/json",
      "Content-Length: " .. tostring(#body),
      "Connection: close",
      "",
      body,
    }, "\r\n")

    local raw_resp = ""
    client:read_start(function(read_err, chunk)
      if read_err then
        finish(nil, "Read error: " .. tostring(read_err))
        return
      end
      if chunk then
        raw_resp = raw_resp .. chunk
        return
      end

      local sep = raw_resp:find("\r\n\r\n", 1, true)
      if not sep then
        finish(nil, "Invalid HTTP response from Neovim")
        return
      end
      local status_code = tonumber(raw_resp:match("^HTTP/%d%.%d%s+(%d+)")) or 0
      local resp_body = raw_resp:sub(sep + 4)
      if status_code == 202 then
        finish(nil, nil)
        return
      end
      if status_code ~= 200 then
        finish(nil, string.format("HTTP %d: %s", status_code, resp_body))
        return
      end
      local ok, decoded = pcall(vim.json.decode, resp_body)
      if not ok or type(decoded) ~= "table" then
        finish(nil, "Malformed JSON-RPC response from Neovim")
        return
      end
      finish(decoded, nil)
    end)

    client:write(req, function(write_err)
      if write_err then
        finish(nil, "Write error: " .. tostring(write_err))
      end
    end)
  end)
end

local stdout = uv.new_pipe(false)
local stdin = uv.new_pipe(false)
stdout:open(1)
stdin:open(0)

local use_content_length_framing = false

---@param msg table
local function write_rpc(msg)
  local encoded = vim.json.encode(msg)
  if use_content_length_framing then
    stdout:write(string.format("Content-Length: %d\r\n\r\n%s", #encoded, encoded))
  else
    stdout:write(encoded .. "\n")
  end
end

---@param msg table
local function dispatch_message(msg)
  local id = msg.id
  local method = msg.method

  -- Notifications need no response
  if id == nil then
    return
  end

  if method == "initialize" then
    local ver = (type(msg.params) == "table" and msg.params.protocolVersion) or "2025-03-26"
    write_rpc({
      jsonrpc = "2.0",
      id = id,
      result = {
        protocolVersion = ver,
        capabilities = { tools = {} },
        serverInfo = { name = "agy-nvim", version = "0.1.0" },
      },
    })
    return
  end

  if method == "ping" then
    write_rpc({ jsonrpc = "2.0", id = id, result = vim.empty_dict() })
    return
  end

  if method == "tools/list" then
    write_rpc({
      jsonrpc = "2.0",
      id = id,
      result = { tools = TOOL_SCHEMAS },
    })
    return
  end

  if method == "tools/call" then
    local lock = discover_lockfile()
    if not lock then
      write_rpc({
        jsonrpc = "2.0",
        id = id,
        result = {
          content = {
            {
              type = "text",
              text = "No active Neovim instance running agy.nvim was found for this workspace.",
            },
          },
          isError = true,
        },
      })
      return
    end

    forward_http(lock, msg, function(resp, err)
      if resp then
        write_rpc(resp)
      else
        write_rpc({
          jsonrpc = "2.0",
          id = id,
          result = {
            content = {
              { type = "text", text = "Failed to communicate with Neovim agy.nvim server: " .. tostring(err) },
            },
            isError = true,
          },
        })
      end
    end)
    return
  end

  write_rpc({
    jsonrpc = "2.0",
    id = id,
    error = { code = -32601, message = "Method not found: " .. tostring(method) },
  })
end

local in_buf = ""

local function process_buffer()
  while #in_buf > 0 do
    if in_buf:match("^Content%-Length:%s*%d+") then
      use_content_length_framing = true
      local hend = in_buf:find("\r\n\r\n", 1, true)
      if not hend then
        return
      end
      local len = tonumber(in_buf:sub(1, hend - 1):match("Content%-Length:%s*(%d+)")) or 0
      local bstart = hend + 4
      if #in_buf - bstart + 1 < len then
        return
      end
      local payload = in_buf:sub(bstart, bstart + len - 1)
      in_buf = in_buf:sub(bstart + len)
      local ok, decoded = pcall(vim.json.decode, payload)
      if ok and type(decoded) == "table" then
        dispatch_message(decoded)
      end
    else
      local nl = in_buf:find("\n", 1, true)
      if not nl then
        return
      end
      local line = vim.trim(in_buf:sub(1, nl - 1))
      in_buf = in_buf:sub(nl + 1)
      if line ~= "" then
        local ok, decoded = pcall(vim.json.decode, line)
        if ok and type(decoded) == "table" then
          dispatch_message(decoded)
        end
      end
    end
  end
end

stdin:read_start(function(err, chunk)
  if err or not chunk then
    stdin:close()
    uv.stop()
    return
  end
  in_buf = in_buf .. chunk
  process_buffer()
end)

uv.run()
