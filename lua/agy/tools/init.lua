---@module 'agy.tools'
local M = {}

local diff = require("agy.diff")
local selection = require("agy.selection")

M.TOOL_SCHEMAS = {
  {
    name = "openDiff",
    description = "Open a side-by-side diff in Neovim proposing changes to a file, and block until the user accepts or rejects the changes.",
    inputSchema = {
      type = "object",
      properties = {
        filePath = { type = "string", description = "Path to the file being modified or created" },
        old_file_path = { type = "string", description = "Alias for filePath" },
        newContent = { type = "string", description = "Full proposed contents of the file" },
        new_file_contents = { type = "string", description = "Alias for newContent" },
        tab_name = { type = "string", description = "Optional label for the diff" },
      },
    },
  },
  {
    name = "openFile",
    description = "Open a file in the user's Neovim editor, optionally positioning the cursor at a line or range.",
    inputSchema = {
      type = "object",
      properties = {
        filePath = { type = "string", description = "Path to the file to open" },
        line = { type = "integer", description = "Optional 1-based line number to jump to" },
        startLine = { type = "integer", description = "Optional 1-based start line" },
        endLine = { type = "integer", description = "Optional 1-based end line" },
      },
      required = { "filePath" },
    },
  },
  {
    name = "getCurrentSelection",
    description = "Get the user's current cursor position or active visual selection in Neovim.",
    inputSchema = { type = "object", properties = {} },
  },
  {
    name = "getLatestSelection",
    description = "Get the user's most recent cursor position or visual selection in Neovim (even when focus is in the terminal).",
    inputSchema = { type = "object", properties = {} },
  },
  {
    name = "getOpenEditors",
    description = "List all open file buffers currently loaded in Neovim.",
    inputSchema = { type = "object", properties = {} },
  },
  {
    name = "getDiagnostics",
    description = "Get LSP diagnostics (errors, warnings, hints) from Neovim, optionally filtered to a specific file URI or path.",
    inputSchema = {
      type = "object",
      properties = {
        uri = { type = "string", description = "Optional file:// URI or file path to filter diagnostics" },
      },
    },
  },
  {
    name = "getWorkspaceFolders",
    description = "Get the workspace folder(s) currently open in Neovim.",
    inputSchema = { type = "object", properties = {} },
  },
  {
    name = "checkDocumentDirty",
    description = "Check whether a file buffer in Neovim has unsaved modifications.",
    inputSchema = {
      type = "object",
      properties = {
        filePath = { type = "string", description = "Path to the file" },
      },
      required = { "filePath" },
    },
  },
  {
    name = "saveDocument",
    description = "Save an open file buffer in Neovim to disk.",
    inputSchema = {
      type = "object",
      properties = {
        filePath = { type = "string", description = "Path to the file to save" },
      },
      required = { "filePath" },
    },
  },
  {
    name = "closeAllDiffTabs",
    description = "Close all pending Agy diff views in Neovim.",
    inputSchema = { type = "object", properties = {} },
  },
}

---@param payload any
---@param is_error? boolean
---@return table
local function mcp_text_result(payload, is_error)
  local text = type(payload) == "string" and payload or vim.json.encode(payload)
  return {
    content = {
      { type = "text", text = text },
    },
    isError = is_error == true,
  }
end

local SEVERITY_NAMES = {
  [vim.diagnostic.severity.ERROR] = "Error",
  [vim.diagnostic.severity.WARN] = "Warning",
  [vim.diagnostic.severity.INFO] = "Information",
  [vim.diagnostic.severity.HINT] = "Hint",
}

---Execute an MCP tool call on Neovim's main loop and invoke `respond(result_or_nil, rpc_err_or_nil)`.
---@param agy_state table
---@param tool_name string
---@param args table
---@param respond fun(result: table|nil, err: { code: integer, message: string }|nil)
function M.call(agy_state, tool_name, args, respond)
  args = type(args) == "table" and args or {}

  if tool_name == "openDiff" then
    local path = args.filePath or args.old_file_path or args.new_file_path
    local contents = args.newContent
    if contents == nil then
      contents = args.new_file_contents
    end
    if type(path) ~= "string" or path == "" then
      respond(mcp_text_result("Missing required parameter: filePath", true), nil)
      return
    end
    if type(contents) ~= "string" then
      respond(mcp_text_result("Missing required parameter: newContent", true), nil)
      return
    end
    diff.open_diff(agy_state, {
      file_path = path,
      new_contents = contents,
      tab_name = args.tab_name,
    }, function(res)
      respond(mcp_text_result({
        status = res.accepted and "accepted" or "rejected",
        accepted = res.accepted,
        filePath = vim.fn.fnamemodify(path, ":p"),
        content = res.content,
        message = res.message,
      }), nil)
    end)
    return
  end

  if tool_name == "openFile" then
    local path = args.filePath
    if type(path) ~= "string" or path == "" then
      respond(mcp_text_result("Missing filePath", true), nil)
      return
    end
    local abs = vim.fn.fnamemodify(path, ":p")
    -- Pick a non-terminal window if possible
    local target_win = nil
    for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
      local buf = vim.api.nvim_win_get_buf(win)
      local wcfg = vim.api.nvim_win_get_config(win)
      if (not wcfg.relative or wcfg.relative == "") and vim.bo[buf].buftype == "" then
        target_win = win
        break
      end
    end
    if target_win then
      vim.api.nvim_set_current_win(target_win)
    else
      vim.cmd("topleft vsplit")
    end
    vim.cmd("edit " .. vim.fn.fnameescape(abs))
    local line = tonumber(args.line or args.startLine)
    if line and line > 0 then
      local max_line = vim.api.nvim_buf_line_count(0)
      pcall(vim.api.nvim_win_set_cursor, 0, { math.min(line, max_line), 0 })
    end
    respond(mcp_text_result({ opened = abs, line = line }), nil)
    return
  end

  if tool_name == "getCurrentSelection" then
    respond(mcp_text_result(selection.get_current_selection()), nil)
    return
  end

  if tool_name == "getLatestSelection" then
    respond(mcp_text_result(selection.get_latest_selection()), nil)
    return
  end

  if tool_name == "getOpenEditors" then
    local cur_buf = vim.api.nvim_get_current_buf()
    local editors = {}
    for _, buf in ipairs(vim.api.nvim_list_bufs()) do
      if vim.api.nvim_buf_is_loaded(buf) and vim.bo[buf].buflisted and vim.bo[buf].buftype == "" then
        local name = vim.api.nvim_buf_get_name(buf)
        if name and name ~= "" then
          editors[#editors + 1] = {
            filePath = name,
            fileUrl = "file://" .. name,
            isDirty = vim.bo[buf].modified == true,
            isActive = buf == cur_buf,
            filetype = vim.bo[buf].filetype,
          }
        end
      end
    end
    respond(mcp_text_result({ editors = editors }), nil)
    return
  end

  if tool_name == "getDiagnostics" then
    local filter_path = nil
    if type(args.uri) == "string" and args.uri ~= "" then
      local raw = args.uri:gsub("^file://", "")
      filter_path = vim.fn.fnamemodify(raw, ":p")
    end

    local result = {}
    for _, buf in ipairs(vim.api.nvim_list_bufs()) do
      if vim.api.nvim_buf_is_loaded(buf) and vim.bo[buf].buftype == "" then
        local bname = vim.api.nvim_buf_get_name(buf)
        if bname ~= "" and (not filter_path or vim.fn.fnamemodify(bname, ":p") == filter_path) then
          local diags = vim.diagnostic.get(buf)
          if #diags > 0 then
            local items = {}
            for _, d in ipairs(diags) do
              items[#items + 1] = {
                line = (d.lnum or 0) + 1,
                column = (d.col or 0) + 1,
                endLine = (d.end_lnum or d.lnum or 0) + 1,
                endColumn = (d.end_col or d.col or 0) + 1,
                severity = SEVERITY_NAMES[d.severity] or "Information",
                source = d.source or "",
                code = d.code,
                message = d.message,
              }
            end
            result[#result + 1] = {
              filePath = bname,
              uri = "file://" .. bname,
              diagnostics = items,
            }
          end
        end
      end
    end
    respond(mcp_text_result({ files = result }), nil)
    return
  end

  if tool_name == "getWorkspaceFolders" then
    local cwd = vim.fn.fnamemodify(vim.fn.getcwd(), ":p"):gsub("/+$", "")
    respond(
      mcp_text_result({
        folders = {
          { name = vim.fn.fnamemodify(cwd, ":t"), path = cwd, uri = "file://" .. cwd },
        },
      }),
      nil
    )
    return
  end

  if tool_name == "checkDocumentDirty" then
    local abs = vim.fn.fnamemodify(args.filePath or "", ":p")
    local bufnr = vim.fn.bufnr(abs)
    local dirty = (bufnr ~= -1 and vim.api.nvim_buf_is_valid(bufnr)) and (vim.bo[bufnr].modified == true) or false
    respond(mcp_text_result({ filePath = abs, isDirty = dirty }), nil)
    return
  end

  if tool_name == "saveDocument" then
    local abs = vim.fn.fnamemodify(args.filePath or "", ":p")
    local bufnr = vim.fn.bufnr(abs)
    if bufnr == -1 or not vim.api.nvim_buf_is_valid(bufnr) then
      respond(mcp_text_result("Buffer is not open in Neovim: " .. abs, true), nil)
      return
    end
    local ok, err = pcall(function()
      vim.api.nvim_buf_call(bufnr, function()
        vim.cmd("write")
      end)
    end)
    if not ok then
      respond(mcp_text_result("Failed to save buffer: " .. tostring(err), true), nil)
      return
    end
    respond(mcp_text_result({ saved = true, filePath = abs }), nil)
    return
  end

  if tool_name == "closeAllDiffTabs" then
    local closed = diff.close_all_diffs(agy_state)
    respond(mcp_text_result({ closedCount = closed }), nil)
    return
  end

  respond(nil, { code = -32601, message = "Unknown tool: " .. tostring(tool_name) })
end

return M
