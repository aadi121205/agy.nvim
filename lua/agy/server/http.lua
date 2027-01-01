---@module 'agy.server.http'
---Embedded localhost Streamable HTTP MCP JSON-RPC 2.0 server for agy.nvim.
local M = {}

local tools = require("agy.tools")
local uv = vim.uv or vim.loop

local STATUS_TEXT = {
  [200] = "OK",
  [202] = "Accepted",
  [400] = "Bad Request",
  [401] = "Unauthorized",
  [404] = "Not Found",
  [405] = "Method Not Allowed",
  [500] = "Internal Server Error",
}

---@param client uv_tcp_t
---@param status integer
---@param body? string
---@param content_type? string
local function send_http(client, status, body, content_type)
  if not client or client:is_closing() then
    return
  end
  local payload = body or ""
  local headers = {
    string.format("HTTP/1.1 %d %s", status, STATUS_TEXT[status] or "OK"),
    "Content-Type: " .. (content_type or "application/json"),
    "Content-Length: " .. tostring(#payload),
    "Connection: close",
    "",
    payload,
  }
  client:write(table.concat(headers, "\r\n"), function()
    if not client:is_closing() then
      client:shutdown(function()
        if not client:is_closing() then
          client:close()
        end
      end)
    end
  end)
end

---@param raw string
---@return { method: string, path: string, headers: table<string, string>, body: string }|nil
---@return boolean complete
local function try_parse_http_request(raw)
  local header_end = raw:find("\r\n\r\n", 1, true)
  if not header_end then
    return nil, false
  end

  local head = raw:sub(1, header_end - 1)
  local lines = vim.split(head, "\r\n", { plain = true })
  local req_line = lines[1] or ""
  local method, path = req_line:match("^(%S+)%s+(%S+)%s+HTTP/%d%.%d$")
  if not method or not path then
    return nil, true
  end

  local headers = {}
  for i = 2, #lines do
    local k, v = lines[i]:match("^([^:]+):%s*(.-)%s*$")
    if k and v then
      headers[k:lower()] = v
    end
  end

  local content_len = tonumber(headers["content-length"] or "0") or 0
  local body_start = header_end + 4
  if #raw - body_start + 1 < content_len then
    return nil, false
  end

  local body = raw:sub(body_start, body_start + content_len - 1)
  return {
    method = method,
    path = path,
    headers = headers,
    body = body,
  }, true
end

---Start the localhost HTTP MCP server on an available port inside `port_range`.
---@param agy_state table
---@param auth_token string
---@return table|nil server_handle
---@return integer|string port_or_err
function M.start(agy_state, auth_token)
  local tcp = uv.new_tcp()
  if not tcp then
    return nil, "Failed to allocate uv_tcp handle"
  end

  local min_p = (agy_state.config.port_range and agy_state.config.port_range.min) or 10000
  local max_p = (agy_state.config.port_range and agy_state.config.port_range.max) or 65535

  local bound_port = nil
  -- Try ephemeral OS port first if inside range, otherwise probe random ports in range
  local ok_zero = tcp:bind("127.0.0.1", 0)
  if ok_zero then
    local sname = tcp:getsockname()
    if sname and sname.port and sname.port >= min_p and sname.port <= max_p then
      bound_port = sname.port
    else
      tcp:close()
      tcp = uv.new_tcp()
    end
  end

  if not bound_port then
    for _ = 1, 64 do
      local candidate = math.random(min_p, max_p)
      if tcp:bind("127.0.0.1", candidate) then
        bound_port = candidate
        break
      end
    end
  end

  if not bound_port then
    if tcp and not tcp:is_closing() then
      tcp:close()
    end
    return nil, "Could not bind any localhost port in configured port_range"
  end

  local active_clients = {}
  local requests_served = 0

  local function handle_rpc(client, msg)
    requests_served = requests_served + 1
    local id = msg.id
    local method = msg.method

    -- Notifications (no id) require HTTP 202 Accepted with empty body in Streamable HTTP MCP
    if id == nil then
      send_http(client, 202, "")
      return
    end

    if method == "initialize" then
      local client_ver = (type(msg.params) == "table" and msg.params.protocolVersion) or "2025-03-26"
      send_http(
        client,
        200,
        vim.json.encode({
          jsonrpc = "2.0",
          id = id,
          result = {
            protocolVersion = client_ver,
            capabilities = { tools = {} },
            serverInfo = { name = "agy-nvim", version = "0.1.0" },
          },
        })
      )
      return
    end

    if method == "ping" then
      send_http(client, 200, vim.json.encode({ jsonrpc = "2.0", id = id, result = vim.empty_dict() }))
      return
    end

    if method == "tools/list" then
      send_http(
        client,
        200,
        vim.json.encode({
          jsonrpc = "2.0",
          id = id,
          result = { tools = tools.TOOL_SCHEMAS },
        })
      )
      return
    end

    if method == "tools/call" then
      local params = type(msg.params) == "table" and msg.params or {}
      local tool_name = params.name
      local tool_args = params.arguments or {}
      vim.schedule(function()
        tools.call(agy_state, tool_name, tool_args, function(result, rpc_err)
          if rpc_err then
            send_http(
              client,
              200,
              vim.json.encode({
                jsonrpc = "2.0",
                id = id,
                error = rpc_err,
              })
            )
          else
            send_http(
              client,
              200,
              vim.json.encode({
                jsonrpc = "2.0",
                id = id,
                result = result,
              })
            )
          end
        end)
      end)
      return
    end

    send_http(
      client,
      200,
      vim.json.encode({
        jsonrpc = "2.0",
        id = id,
        error = { code = -32601, message = "Method not found: " .. tostring(method) },
      })
    )
  end

  local listen_ok, listen_err = tcp:listen(128, function(err)
    if err then
      return
    end
    local client = uv.new_tcp()
    if not client then
      return
    end
    tcp:accept(client)
    active_clients[client] = true

    local buf = ""
    client:read_start(function(read_err, chunk)
      if read_err or not chunk then
        active_clients[client] = nil
        if not client:is_closing() then
          client:close()
        end
        return
      end

      buf = buf .. chunk
      if #buf > 16 * 1024 * 1024 then
        send_http(client, 400, vim.json.encode({ error = "Payload too large" }))
        return
      end

      local req, complete = try_parse_http_request(buf)
      if not complete then
        return
      end
      client:read_stop()

      if not req then
        send_http(client, 400, vim.json.encode({ error = "Malformed HTTP request" }))
        return
      end

      -- Authenticate every request with our 128-bit Bearer token
      local expected_auth = "Bearer " .. auth_token
      if req.headers["authorization"] ~= expected_auth then
        send_http(client, 401, vim.json.encode({ error = "Unauthorized" }))
        return
      end

      if req.path == "/health" and req.method == "GET" then
        send_http(client, 200, vim.json.encode({ ok = true, pid = vim.fn.getpid(), port = bound_port }))
        return
      end

      if req.path ~= "/mcp" then
        send_http(client, 404, vim.json.encode({ error = "Not Found" }))
        return
      end

      if req.method ~= "POST" then
        send_http(client, 405, vim.json.encode({ error = "Method Not Allowed" }))
        return
      end

      local ok_json, decoded = pcall(vim.json.decode, req.body)
      if not ok_json or type(decoded) ~= "table" then
        send_http(
          client,
          400,
          vim.json.encode({
            jsonrpc = "2.0",
            id = vim.NIL,
            error = { code = -32700, message = "Parse error" },
          })
        )
        return
      end

      handle_rpc(client, decoded)
    end)
  end)

  if not listen_ok then
    if not tcp:is_closing() then
      tcp:close()
    end
    return nil, "Failed to listen on 127.0.0.1:" .. tostring(bound_port) .. ": " .. tostring(listen_err)
  end

  local handle = {
    port = bound_port,
    get_stats = function()
      return { port = bound_port, requests_served = requests_served }
    end,
    stop = function()
      for c, _ in pairs(active_clients) do
        active_clients[c] = nil
        if not c:is_closing() then
          pcall(function()
            c:close()
          end)
        end
      end
      if tcp and not tcp:is_closing() then
        tcp:close()
      end
      return true
    end,
  }

  return handle, bound_port
end

return M
