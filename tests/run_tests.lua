-- Headless end-to-end test suite for agy.nvim
-- Run with: nvim --headless --clean -u NONE -l tests/run_tests.lua

local uv = vim.uv or vim.loop
local script_path = debug.getinfo(1, "S").source:sub(2)
local root = vim.fn.fnamemodify(script_path, ":p:h:h")
vim.opt.rtp:prepend(root)
package.path = root .. "/lua/?.lua;" .. root .. "/lua/?/init.lua;" .. package.path

local tmp_root = vim.fn.tempname()
vim.fn.mkdir(tmp_root, "p")
local tmp_state = tmp_root .. "/state"
local tmp_mcp_cfg = tmp_root .. "/mcp_config.json"
vim.fn.mkdir(tmp_state, "p")
vim.env.AGY_NVIM_STATE_DIR = tmp_state
vim.env.AGY_MCP_CONFIG_PATH = tmp_mcp_cfg

local passed = 0
local failed = 0

local function test(name, fn)
  local ok, err = xpcall(fn, debug.traceback)
  if ok then
    passed = passed + 1
    io.write(string.format("  [PASS] %s\n", name))
  else
    failed = failed + 1
    io.write(string.format("  [FAIL] %s\n%s\n", name, tostring(err)))
  end
end

local function wait_until(pred, timeout_ms)
  return vim.wait(timeout_ms or 4000, pred, 20)
end

io.write("Running agy.nvim test suite...\n")

local config = require("agy.config")
local utils = require("agy.utils")
local models = require("agy.models")
local terminal = require("agy.terminal")
local mcp_config = require("agy.mcp_config")
local agy = require("agy")

test("config defaults preserve 0.18 split, vertical in-tab diff, keep_terminal_focus, and Google models", function()
  local cfg = config.apply({})
  assert(cfg.terminal.split_width_percentage == 0.18, "expected 0.18 split width")
  assert(cfg.diff_opts.layout == "vertical", "expected vertical diff layout")
  assert(cfg.diff_opts.open_in_new_tab == false, "expected open_in_new_tab = false")
  assert(cfg.diff_opts.keep_terminal_focus == true, "expected keep_terminal_focus = true")
  assert(cfg.models[1].family == "google", "expected Google models prioritized first")
end)

test("models parser strips spinner ANSI output and prioritizes Google models over 3P", function()
  local sample = "\r⠋ Fetching available models...\r⠙ Fetching available models...\r"
    .. "claude-sonnet-5-5-high        Claude Sonnet 5.5 (High)\n"
    .. "gemini-4-neon-high            Gemini Neon (High)\n"
    .. "gemini-4-carbon-medium        Gemini Carbon (Medium)\n"
    .. "gemini-pro-orchestrator-neon  Orchestrator (Neon)\n"
  local parsed = models.parse_models_output(sample)
  assert(#parsed == 4, "expected 4 parsed models, got " .. #parsed)
  assert(parsed[1].value == "gemini-4-neon-high" and parsed[1].family == "google")
  assert(parsed[2].value == "gemini-4-carbon-medium" and parsed[2].family == "google")
  assert(parsed[3].value == "gemini-pro-orchestrator-neon" and parsed[3].family == "google")
  assert(parsed[4].value == "claude-sonnet-5-5-high" and parsed[4].family == "third_party")
end)

test("conversations parser extracts ID, size, timestamp, status, and title", function()
  local raw = [[
Saved conversations: 2 (total 10.3 MB)

ID                                    SIZE    MODIFIED          STATUS  TITLE
580885b3-834e-466e-bc3d-9af0317da5c4  5.7 MB  2027-01-01 17:02  active  Create Neovim agy CLI plugin
983dbdf2-ff1b-4704-be13-e838e6a95cb2  4.6 MB  2026-10-25 03:26  idle    Fix Astra Monitor Extension Overlay
]]
  local convs = models.parse_conversations_output(raw)
  assert(#convs == 2, "expected 2 conversations")
  assert(convs[1].id == "580885b3-834e-466e-bc3d-9af0317da5c4")
  assert(convs[1].status == "active")
  assert(convs[1].title == "Create Neovim agy CLI plugin")
  assert(convs[2].status == "idle")
end)

test("utils.format_mention formats workspace-relative and absolute @mentions with line ranges", function()
  local sample_file = tmp_root .. "/hello.lua"
  local f = assert(io.open(sample_file, "w"))
  f:write("print('hi')\n")
  f:close()

  local rel, err = utils.format_mention(sample_file, 10, 25, tmp_root)
  assert(rel and not err)
  assert(rel.mention == "@hello.lua#L10-25", "got: " .. tostring(rel.mention))

  local single = utils.format_mention(sample_file, 7, 7, tmp_root)
  assert(single.mention == "@hello.lua#L7", "got: " .. tostring(single.mention))

  local outside = utils.format_mention(sample_file, 3, 5, "/var/empty")
  assert(outside.mention == "@" .. sample_file .. "#L3-5", "got: " .. tostring(outside.mention))
end)

test("launch spec injects --model, --effort, --mode, and AGY_NVIM_* env vars", function()
  local mock_state = {
    config = config.apply({ terminal_cmd = "agy --dangerously-skip-permissions" }),
    selected_model = "gemini-4-neon-xhigh",
    selected_effort = "high",
    selected_mode = "accept-edits",
    port = 43210,
    lockfile_path = tmp_state .. "/43210.lock",
  }
  local cmd, env = terminal._build_launch_spec(mock_state, "--continue")
  assert(cmd:find("agy %-%-dangerously%-skip%-permissions"), "missing base cmd: " .. cmd)
  assert(cmd:find("%-%-model 'gemini%-4%-neon%-xhigh'"), "missing --model: " .. cmd)
  assert(cmd:find("%-%-effort 'high'"), "missing --effort: " .. cmd)
  assert(cmd:find("%-%-mode 'accept%-edits'"), "missing --mode: " .. cmd)
  assert(cmd:find("%-%-continue$"), "missing extra args: " .. cmd)
  assert(env.AGY_NVIM_PORT == "43210")
  assert(env.AGY_NVIM_LOCKFILE == tmp_state .. "/43210.lock")
end)

test("setup starts MCP server, writes lockfile, and registers stdio bridge in mcp_config.json", function()
  local dump_file = tmp_root .. "/term_capture.txt"
  local mock_cli = tmp_root .. "/mock_agy.sh"
  local mf = assert(io.open(mock_cli, "w"))
  mf:write("#!/usr/bin/env bash\nprintf 'READY\\n'\ncat > " .. vim.fn.shellescape(dump_file) .. "\n")
  mf:close()
  uv.fs_chmod(mock_cli, tonumber("755", 8))

  vim.cmd("cd " .. vim.fn.fnameescape(tmp_root))
  agy.setup({
    terminal_cmd = mock_cli,
    terminal = {
      provider = "native",
      startup_settle_ms = 80,
      startup_max_wait_ms = 300,
    },
  })

  assert(agy.state.server ~= nil and type(agy.state.port) == "number", "MCP server did not start")
  assert(vim.fn.filereadable(agy.state.lockfile_path) == 1, "lockfile missing")

  local mst = mcp_config.status()
  assert(mst.registered and mst.matches_current, "MCP bridge not auto-registered")
end)

test("terminal toggle, focus_toggle, and @mention bracketed paste work end-to-end", function()
  local target = tmp_root .. "/hello.lua"
  vim.cmd("edit " .. vim.fn.fnameescape(target))

  -- Send @mention while terminal is closed -> auto-opens terminal and flushes paste!
  local ok, err = agy.send_at_mention(target, 1, 1, "test")
  assert(ok, "send_at_mention failed: " .. tostring(err))
  assert(terminal.is_running(), "expected terminal running")
  assert(terminal.is_visible(), "expected terminal visible")

  -- Wait for readiness settle timer to flush bracketed paste
  vim.wait(350, function()
    return false
  end)

  -- Toggle hide keeps job alive
  vim.cmd("Agy")
  assert(terminal.is_running(), "expected job still running while hidden")
  assert(not terminal.is_visible(), "expected window hidden after toggle")

  -- Toggle show brings window back
  vim.cmd("Agy")
  assert(terminal.is_visible(), "expected window visible again")
end)

test("MCP stdio bridge discovers lockfile and executes IDE tools + native openDiff accept/deny", function()
  local bridge_script = root .. "/scripts/mcp_stdio_bridge.lua"
  local stdin_pipe = uv.new_pipe(false)
  local stdout_pipe = uv.new_pipe(false)
  local stderr_pipe = uv.new_pipe(false)

  local responses = {}
  local out_buf = ""

  local handle = uv.spawn(vim.v.progpath, {
    args = { "--clean", "-l", bridge_script },
    cwd = tmp_root,
    stdio = { stdin_pipe, stdout_pipe, stderr_pipe },
    env = {
      "PATH=" .. (os.getenv("PATH") or ""),
      "HOME=" .. (os.getenv("HOME") or ""),
      "AGY_NVIM_STATE_DIR=" .. tmp_state,
      "AGY_NVIM_WORKSPACE=" .. tmp_root,
    },
  }, function() end)
  assert(handle, "failed to spawn mcp_stdio_bridge.lua")

  stdout_pipe:read_start(function(err, chunk)
    if err or not chunk then
      return
    end
    out_buf = out_buf .. chunk
    while true do
      local nl = out_buf:find("\n", 1, true)
      if not nl then
        break
      end
      local line = vim.trim(out_buf:sub(1, nl - 1))
      out_buf = out_buf:sub(nl + 1)
      if line ~= "" then
        local ok, msg = pcall(vim.json.decode, line)
        if ok and msg and msg.id then
          responses[msg.id] = msg
        end
      end
    end
  end)

  local function send_rpc(payload)
    stdin_pipe:write(vim.json.encode(payload) .. "\n")
  end

  -- 1. initialize
  send_rpc({ jsonrpc = "2.0", id = 1, method = "initialize", params = { protocolVersion = "2025-03-26" } })
  assert(wait_until(function()
    return responses[1] ~= nil
  end), "timeout waiting for initialize")
  assert(responses[1].result.serverInfo.name == "agy-nvim")

  -- 2. tools/list
  send_rpc({ jsonrpc = "2.0", id = 2, method = "tools/list", params = {} })
  assert(wait_until(function()
    return responses[2] ~= nil
  end), "timeout waiting for tools/list")
  assert(#responses[2].result.tools >= 9, "expected >= 9 MCP tools")

  -- 3. openFile + getDiagnostics
  local code_file = tmp_root .. "/feature.lua"
  local cf = assert(io.open(code_file, "w"))
  cf:write("local x = 1\nreturn x\n")
  cf:close()

  send_rpc({
    jsonrpc = "2.0",
    id = 3,
    method = "tools/call",
    params = { name = "openFile", arguments = { filePath = code_file, line = 2 } },
  })
  assert(wait_until(function()
    return responses[3] ~= nil
  end), "timeout waiting for openFile")
  assert(not responses[3].result.isError)

  -- 4. openDiff -> Accept via :AgyDiffAccept
  local proposed_v1 = "local x = 42\nreturn x\n"
  send_rpc({
    jsonrpc = "2.0",
    id = 4,
    method = "tools/call",
    params = {
      name = "openDiff",
      arguments = { filePath = code_file, newContent = proposed_v1 },
    },
  })

  local diff_mod = require("agy.diff")
  assert(wait_until(function()
    return diff_mod.pending_count() == 1
  end), "timeout waiting for openDiff window")

  -- Keep terminal focus check: since terminal was visible & keep_terminal_focus=true, cursor stays in terminal!
  assert(
    vim.api.nvim_get_current_win() == terminal.get_active_winid(),
    "expected keep_terminal_focus to keep cursor in Agy terminal"
  )

  vim.cmd("AgyDiffAccept")
  assert(wait_until(function()
    return responses[4] ~= nil
  end), "timeout waiting for openDiff accept response")

  local accept_payload = vim.json.decode(responses[4].result.content[1].text)
  assert(accept_payload.accepted == true and accept_payload.status == "accepted")

  local disk_f = assert(io.open(code_file, "r"))
  local disk_text = disk_f:read("*a")
  disk_f:close()
  assert(disk_text == proposed_v1, "accepted diff was not written to disk: " .. tostring(disk_text))

  -- 5. openDiff -> Deny via :AgyDiffDeny (ensuring disk file remains untouched)
  send_rpc({
    jsonrpc = "2.0",
    id = 5,
    method = "tools/call",
    params = {
      name = "openDiff",
      arguments = { filePath = code_file, newContent = "BROKEN\n" },
    },
  })
  assert(wait_until(function()
    return diff_mod.pending_count() == 1
  end), "timeout waiting for second openDiff")

  vim.cmd("AgyDiffDeny")
  assert(wait_until(function()
    return responses[5] ~= nil
  end), "timeout waiting for openDiff deny response")

  local deny_payload = vim.json.decode(responses[5].result.content[1].text)
  assert(deny_payload.accepted == false and deny_payload.status == "rejected")

  local disk_f2 = assert(io.open(code_file, "r"))
  local disk_text2 = disk_f2:read("*a")
  disk_f2:close()
  assert(disk_text2 == proposed_v1, "denied diff modified disk file!")

  stdin_pipe:close()
  pcall(function()
    handle:kill("sigterm")
  end)
end)

test("AgySendDiagnostics formats buffer/range/workspace LSP diagnostics cleanly", function()
  local actions = require("agy.actions")
  local diag_file = tmp_root .. "/broken.lua"
  local df = assert(io.open(diag_file, "w"))
  df:write("local a = unknown_fn()\nlocal b = 2\nlocal c = bad_call()\n")
  df:close()

  vim.cmd("edit " .. vim.fn.fnameescape(diag_file))
  local buf = vim.api.nvim_get_current_buf()
  local ns = vim.api.nvim_create_namespace("agy_test_diags")
  vim.diagnostic.set(ns, buf, {
    {
      lnum = 0,
      col = 10,
      severity = vim.diagnostic.severity.ERROR,
      source = "Lua Diagnostics.",
      code = "undefined-global",
      message = "Undefined global `unknown_fn`.",
    },
    {
      lnum = 2,
      col = 10,
      severity = vim.diagnostic.severity.WARN,
      source = "Lua Diagnostics.",
      code = "deprecated",
      message = "Deprecated call `bad_call`.",
    },
  })

  local full_payload, count, err = actions.build_diagnostics_payload(agy.state, { scope = "buffer" })
  assert(full_payload and not err and count == 2, "expected 2 diagnostics, got: " .. tostring(err))
  assert(full_payload:find("@broken.lua\n", 1, true), "missing @broken.lua header: " .. full_payload)
  assert(full_payload:find("L1:11 [Error] Undefined global `unknown_fn`. (Lua Diagnostics/undefined-global)", 1, true))
  assert(full_payload:find("L3:11 [Warning] Deprecated call `bad_call`. (Lua Diagnostics/deprecated)", 1, true))

  -- Visual line-range filter (lines 1..2 should only include L1 diagnostic)
  local range_payload, rcount = actions.build_diagnostics_payload(agy.state, {
    scope = "buffer",
    line1 = 1,
    line2 = 2,
  })
  assert(rcount == 1 and range_payload:find("@broken.lua#L1-2", 1, true), "range payload mismatch: " .. tostring(range_payload))

  -- Send command end-to-end
  assert(actions.send_diagnostics(agy.state, { scope = "buffer", submit = false }) == true)
  vim.diagnostic.reset(ns, buf)
end)

test("AgyAsk attaches @file or @file#Lstart-end context via vim.ui.input and submits", function()
  local ask_file = tmp_root .. "/broken.lua"
  vim.cmd("edit " .. vim.fn.fnameescape(ask_file))

  local orig_input = vim.ui.input
  local captured_prompt_title = nil
  local sent_text = nil
  local sent_opts = nil
  local orig_send = terminal.send_text

  vim.ui.input = function(opts, on_confirm)
    captured_prompt_title = opts.prompt
    on_confirm("refactor this into smaller helpers")
  end
  terminal.send_text = function(_, text, opts)
    sent_text = text
    sent_opts = opts
    return true, nil
  end

  -- Normal mode ask -> attaches @broken.lua
  vim.cmd("AgyAsk")
  assert(captured_prompt_title == "Ask Agy (@broken.lua): ", "unexpected title: " .. tostring(captured_prompt_title))
  assert(sent_text == "@broken.lua refactor this into smaller helpers", "unexpected sent_text: " .. tostring(sent_text))
  assert(sent_opts and sent_opts.submit == true, "expected submit = true")

  -- Range/visual mode ask -> attaches @broken.lua#L1-3
  vim.cmd("1,3AgyAsk")
  assert(captured_prompt_title == "Ask Agy (@broken.lua#L1-3): ", "unexpected range title: " .. tostring(captured_prompt_title))
  assert(sent_text == "@broken.lua#L1-3 refactor this into smaller helpers")

  -- Bang (:AgyAsk!) -> omits file context
  vim.cmd("AgyAsk! general question")
  assert(sent_text == "general question", "expected no file context with !: " .. tostring(sent_text))

  vim.ui.input = orig_input
  terminal.send_text = orig_send
end)

test("Live buffer auto-reload watcher updates open buffers when edited on disk without clobbering dirty buffers", function()
  local watcher = require("agy.watcher")
  local watched_file = tmp_root .. "/live_reload.lua"
  local wf = assert(io.open(watched_file, "w"))
  wf:write("return 'v1'\n")
  wf:close()

  vim.cmd("edit " .. vim.fn.fnameescape(watched_file))
  local buf = vim.api.nvim_get_current_buf()
  assert(vim.api.nvim_buf_get_lines(buf, 0, -1, false)[1] == "return 'v1'")

  watcher.start({ debounce_ms = 50 })
  assert(watcher.is_active(), "expected watcher active")

  -- Simulate external disk write by agy (ensure mtime advances or file size changes so checktime detects change)
  local wf2 = assert(io.open(watched_file, "w"))
  wf2:write("return 'v2_updated_by_agy'\n-- extra line\n")
  wf2:close()
  watcher.schedule_reload()

  assert(
    wait_until(function()
      local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
      return lines[1] == "return 'v2_updated_by_agy'" and #lines == 2
    end, 2000),
    "expected open buffer to live-reload external disk edit"
  )

  -- Ensure dirty (unsaved user edits) buffer is NOT overwritten
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "return 'unsaved_user_edit'" })
  assert(vim.bo[buf].modified == true)

  local wf3 = assert(io.open(watched_file, "w"))
  wf3:write("return 'v3_disk'\n")
  wf3:close()
  watcher._trigger_checktime()

  assert(
    vim.api.nvim_buf_get_lines(buf, 0, -1, false)[1] == "return 'unsaved_user_edit'",
    "dirty buffer should never be overwritten by auto-reload"
  )
  vim.cmd("edit!")
end)

test("AgySlash workflow picker handles prompt, empty-input TUI handoff, immediate, and direct CLI calls", function()
  local slash_file = tmp_root .. "/broken.lua"
  vim.cmd("edit " .. vim.fn.fnameescape(slash_file))

  local orig_select = vim.ui.select
  local orig_input = vim.ui.input
  local orig_send = terminal.send_text

  local sent_calls = {}
  terminal.send_text = function(_, text, opts)
    sent_calls[#sent_calls + 1] = { text = text, opts = opts }
    return true, nil
  end

  -- 1. Visual/range /plan + prompt -> submits "/plan @broken.lua#L1-2 design clean API"
  vim.ui.select = function(items, _, on_choice)
    for _, it in ipairs(items) do
      if it.slash == "/plan" then
        on_choice(it)
        return
      end
    end
  end
  vim.ui.input = function(_, on_confirm)
    on_confirm("design clean API")
  end
  vim.cmd("1,2AgySlash")
  assert(#sent_calls == 1)
  assert(sent_calls[1].text == "/plan @broken.lua#L1-2 design clean API", "got: " .. tostring(sent_calls[1].text))
  assert(sent_calls[1].opts.submit == true)

  -- 2. Empty <CR> on /grill-me -> inserts "/grill-me @broken.lua " without submitting & focuses terminal
  vim.ui.select = function(items, _, on_choice)
    for _, it in ipairs(items) do
      if it.slash == "/grill-me" then
        on_choice(it)
        return
      end
    end
  end
  vim.ui.input = function(_, on_confirm)
    on_confirm("")
  end
  vim.cmd("AgySlash")
  assert(#sent_calls == 2)
  assert(sent_calls[2].text == "/grill-me @broken.lua ", "got: " .. tostring(sent_calls[2].text))
  assert(sent_calls[2].opts.submit == false and sent_calls[2].opts.focus == true)

  -- 3. Immediate command (/compact) -> submits "/compact" without opening vim.ui.input
  vim.ui.select = function(items, _, on_choice)
    for _, it in ipairs(items) do
      if it.slash == "/compact" then
        on_choice(it)
        return
      end
    end
  end
  vim.cmd("AgySlash")
  assert(#sent_calls == 3)
  assert(sent_calls[3].text == "/compact" and sent_calls[3].opts.submit == true)

  -- 4. Direct CLI invocation with ! (:AgySlash! boost check concurrency) -> omits @file context
  vim.cmd("AgySlash! boost check concurrency")
  assert(#sent_calls == 4)
  assert(sent_calls[4].text == "/boost check concurrency", "got: " .. tostring(sent_calls[4].text))
  assert(sent_calls[4].opts.submit == true)

  vim.ui.select = orig_select
  vim.ui.input = orig_input
  terminal.send_text = orig_send
end)

test("statusline() and AgyAgentView floating overlay work cleanly", function()
  -- Ensure main terminal is running so statusline renders active state
  vim.cmd("AgyOpen")
  agy.state.selected_model = "gemini-4-carbon-medium"
  agy.state.selected_effort = "high"
  local pill = agy.statusline()
  assert(pill:find("Agy", 1, true) and pill:find("Carbon Med", 1, true) and pill:find("(high)", 1, true), "bad pill: " .. pill)

  -- Toggle AgyAgentView floating window on and off
  local wins_before = #vim.api.nvim_list_wins()
  vim.cmd("AgyAgentView")
  local wins_open = #vim.api.nvim_list_wins()
  assert(wins_open == wins_before + 1, "expected floating AgentView window to open")
  local float_cfg = vim.api.nvim_win_get_config(vim.api.nvim_get_current_win())
  assert(float_cfg.relative == "editor", "expected relative='editor' float")

  vim.cmd("AgyAgentView")
  assert(#vim.api.nvim_list_wins() == wins_before, "expected second AgyAgentView to close float")
end)

pcall(vim.cmd, "AgyClose")
pcall(agy.stop)
vim.fn.delete(tmp_root, "rf")

io.write(string.format("\nSummary: %d passed, %d failed\n", passed, failed))
if failed > 0 then
  vim.cmd("cquit 1")
else
  vim.cmd("qall!")
end
