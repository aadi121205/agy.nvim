---@module 'agy.utils'
local M = {}

local uv = vim.uv or vim.loop

---Discover the root directory of agy.nvim (with trailing slash).
---@return string|nil
function M.plugin_root()
  local src = debug.getinfo(1, "S").source
  if type(src) == "string" and src:sub(1, 1) == "@" then
    local path = src:sub(2)
    local root = path:match("^(.-)lua[/\\]agy[/\\]utils%.lua$")
    if root then
      return root
    end
  end
  return nil
end

---Expand leading `~` or `~/` to the user's home directory.
---@param path string
---@return string
function M.expand_tilde(path)
  if type(path) ~= "string" then
    return path
  end
  if path == "~" then
    return uv.os_homedir() or vim.fn.expand("~")
  end
  if path:sub(1, 2) == "~/" then
    local home = uv.os_homedir() or vim.fn.expand("~")
    return home .. path:sub(2)
  end
  return path
end

---Generate a cryptographically random hex token (128-bit default).
---@param num_bytes? integer
---@return string
function M.generate_token(num_bytes)
  local n = num_bytes or 16
  local f = io.open("/dev/urandom", "rb")
  if f then
    local bytes = f:read(n)
    f:close()
    if bytes and #bytes == n then
      local hex = {}
      for i = 1, #bytes do
        hex[i] = string.format("%02x", bytes:byte(i))
      end
      return table.concat(hex)
    end
  end
  -- Fallback when /dev/urandom is unavailable (e.g. non-Unix)
  math.randomseed(uv.hrtime() + vim.fn.getpid())
  local hex = {}
  for i = 1, n do
    hex[i] = string.format("%02x", math.random(0, 255))
  end
  return table.concat(hex)
end

---Strip ANSI escape sequences and carriage-return spinner noise from CLI output.
---@param text string
---@return string
function M.strip_ansi(text)
  if type(text) ~= "string" then
    return ""
  end
  -- Strip CSI sequences, OSC sequences, and single-char ESC codes
  local cleaned = text
    :gsub("\27%[[0-9;?]*[ -/]*[@-~]", "")
    :gsub("\27%][^\7\27]*(?:\7|\27\\)", "")
    :gsub("\27[@-_]", "")
  -- Handle carriage-return spinner overwrites on each line: keep text after last \r before \n
  local lines = {}
  for raw_line in (cleaned .. "\n"):gmatch("(.-)\n") do
    local after_cr = raw_line:match(".*\r(.+)$")
    if after_cr then
      raw_line = after_cr
    else
      raw_line = raw_line:gsub("\r", "")
    end
    lines[#lines + 1] = raw_line
  end
  return table.concat(lines, "\n")
end

---Resolve workspace root (git top-level or current working directory).
---@param start_dir? string
---@param use_git_root? boolean
---@return string
function M.resolve_cwd(start_dir, use_git_root)
  local base = (type(start_dir) == "string" and start_dir ~= "") and M.expand_tilde(start_dir) or vim.fn.getcwd()
  if use_git_root then
    local out = vim.fn.systemlist({ "git", "-C", base, "rev-parse", "--show-toplevel" })
    if vim.v.shell_error == 0 and out and out[1] and out[1] ~= "" then
      return out[1]
    end
  end
  return vim.fn.fnamemodify(base, ":p"):gsub("/+$", "")
end

---Format a file or directory path (with optional 1-based line range) into an `@mention`
---suitable for pasting into the `agy` CLI prompt.
---Uses a workspace-relative path when inside `base_cwd` for concise readability in `agy`,
---and falls back to an absolute path when outside `base_cwd`.
---@param file_path string
---@param start_line? integer
---@param end_line? integer
---@param base_cwd? string
---@return { mention: string, abs_path: string, rel_path: string, is_dir: boolean, start_line: integer|nil, end_line: integer|nil }|nil
---@return string|nil err
function M.format_mention(file_path, start_line, end_line, base_cwd)
  if type(file_path) ~= "string" or vim.trim(file_path) == "" then
    return nil, "file_path must be a non-empty string"
  end

  local expanded = M.expand_tilde(file_path)
  local abs_path = vim.fn.fnamemodify(expanded, ":p")
  local is_dir = vim.fn.isdirectory(abs_path) == 1
  local is_file = vim.fn.filereadable(abs_path) == 1

  if not is_dir and not is_file and not vim.g.agy_test_allow_missing_paths then
    return nil, "Path does not exist: " .. tostring(file_path)
  end

  if is_dir then
    if not abs_path:match("/$") then
      abs_path = abs_path .. "/"
    end
    start_line = nil
    end_line = nil
  else
    abs_path = abs_path:gsub("/+$", "")
  end

  local cwd = (type(base_cwd) == "string" and base_cwd ~= "") and vim.fn.fnamemodify(base_cwd, ":p")
    or vim.fn.fnamemodify(vim.fn.getcwd(), ":p")
  if not cwd:match("/$") then
    cwd = cwd .. "/"
  end

  local display_path = abs_path
  if abs_path:sub(1, #cwd) == cwd and #abs_path > #cwd then
    display_path = abs_path:sub(#cwd + 1)
  end

  -- Escape spaces in path if needed
  local safe_path = display_path:find("%s") and string.format('"%s"', display_path) or display_path

  local line_suffix = ""
  if start_line and type(start_line) == "number" and start_line > 0 then
    local s = math.floor(start_line)
    local e = (end_line and type(end_line) == "number" and end_line >= s) and math.floor(end_line) or s
    if e > s then
      line_suffix = string.format("#L%d-%d", s, e)
    else
      line_suffix = string.format("#L%d", s)
    end
    start_line, end_line = s, e
  else
    start_line, end_line = nil, nil
  end

  local mention = "@" .. safe_path .. line_suffix
  return {
    mention = mention,
    abs_path = abs_path,
    rel_path = display_path,
    is_dir = is_dir,
    start_line = start_line,
    end_line = end_line,
  }, nil
end

return M
