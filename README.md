# agy.nvim

First-class Neovim integration for **Google Antigravity CLI (`agy`)** and **Google Gemini / Orchestrator models** (`Gemini Neon`, `Gemini Carbon`, `Gemini Helium`, `Gemini Hydrogen`, `Orchestrator`).

Modeled after the streamlined `claudecode.nvim` side-panel workflow — with native `agy` CLI capabilities, Google-first model/effort/mode switching, inline quick-ask prompts, LSP diagnostic forwarding, conversation resuming, quota dashboards, `@file#Lstart-end` context mentions, and an auto-registered zero-dependency MCP IDE bridge for native side-by-side Neovim diff review.

## Highlights

- **Dedicated `0.18` Right Split Panel** — Works seamlessly with `folke/snacks.nvim` (or native Neovim `:terminal` fallback), preserving window layout, `winfixwidth`, and multi-line `<S-CR>` prompt editing without `<C-j>` window-navigation collisions.
- **Live Real-Time Buffer Auto-Reload** — Combines debounced terminal output listeners with `libuv` directory `fs_event` watchers so files edited on disk by `agy` (in `accept-edits` / `auto` mode or background subagents) update live in open Neovim splits even while your cursor stays in the `agy` terminal (never overwriting unsaved buffers).
- **Google-First Model, Effort & Mode Pickers** — Instant picker (`<leader>am` / `:AgySelectModel`) prioritizing **Gemini Neon**, **Gemini Carbon**, **Gemini Helium**, **Gemini Hydrogen**, and **Orchestrator**, with live background sync from `agy models`. Switching models while `agy` is running seamlessly continues your active conversation (`--continue --model <id>`). Also includes `:AgySelectEffort` (`none`..`max`) and `:AgySelectMode` (`accept-edits`, `auto`, `plan`).
- **`agy` Workflow Slash Picker (`<leader>a/` / `:AgySlash`)** — Trigger native `agy` workflows (`/plan`, `/fast`, `/goal`, `/grill-me`, `/boost`, `/teamwork`, `/browser`, `/learn`, `/schedule`, `/compact`, `/clear`, `/resume`, `/agents`, `/context`, `/usage`, `/mcp`) directly from Normal or Visual mode with automatic `@file` / `@file#Lstart-end` context.
- **Inline Quick-Ask (`<leader>ap` / `:AgyAsk`)** — Pop open an inline prompt right over your code in Normal or Visual mode; automatically attaches `@file` or `@file#Lstart-end` and submits straight to `agy` without leaving your code window.
- **Send LSP Diagnostics (`<leader>ax` / `:AgySendDiagnostics`)** — Collect LSP errors/warnings from the current buffer, visual range, cursor line, or all open workspace buffers, format them cleanly with `@file` + line/column/severity, and send (or auto-submit with `!`) to `agy`.
- **Saved Conversations, Floating Agent View & Quota Dashboard** — Browse and resume past `agy` conversations (`<leader>al` / `:AgyConversations`), pop open `agy agentview` in a centered floating overlay (`<leader>av` / `:AgyAgentView`, or `<leader>aV` for `--needs-you`), or inspect your live Google AI 5-hour & weekly quota remaining (`<leader>au` / `:AgyUsage`).
- **Statusline / Lualine Integration** — `require("agy").statusline()` and `require("agy").is_active()` render a compact status pill (`󱚣 Agy · Carbon Med [diff:1]`) whenever a session or diff is active.
- **`@file#Lstart-end` Context Sending** — Send the current buffer (`<leader>ab`), visual selection (`<leader>as`), or selected files from `Snacks.explorer` / `Snacks.picker`, `neo-tree`, `nvim-tree`, `oil.nvim`, `mini.files`, or `netrw` directly into the `agy` prompt via bracketed paste (auto-launching `agy` if closed).
- **Zero-Setup MCP IDE Tools & Side-by-Side Diffs** — Automatically registers a lightweight `nvim --clean -l` stdio MCP bridge (`agy-nvim`) in `~/.gemini/config/mcp_config.json` connected to an authenticated localhost HTTP server per Neovim instance:
  - `openDiff`: opens a native vertical side-by-side diff next to your code while keeping cursor focus in the `agy` terminal (`keep_terminal_focus = true`); accept with `<leader>aa` / `:w` or reject with `<leader>ad` / `:q`.
  - `openFile`, `getCurrentSelection`, `getLatestSelection`, `getOpenEditors`, `getDiagnostics`, `getWorkspaceFolders`, `checkDocumentDirty`, `saveDocument`, `closeAllDiffTabs`.

## Requirements

- Neovim >= 0.9.0 (0.10+ recommended)
- [Google Antigravity CLI (`agy`)](https://antigravity.google/docs/getting-started) installed and authenticated
- Optional: [folke/snacks.nvim](https://github.com/folke/snacks.nvim) for enhanced terminal windows and pickers

## Installation (`lazy.nvim`)

```lua
return {
  {
    "aadi121205/agy.nvim",
    dependencies = { "folke/snacks.nvim" },
    lazy = false,
    opts = {
      terminal = {
        split_width_percentage = 0.18,
      },
      diff_opts = {
        layout = "vertical",
        open_in_new_tab = false,
        keep_terminal_focus = true,
      },
    },
    keys = {
      { "<leader>a", nil, desc = "AI/Agy" },
      { "<leader>ac", "<cmd>Agy<cr>", desc = "Toggle Agy" },
      { "<leader>ag", "<cmd>Agy<cr>", desc = "Toggle Agy" },
      { "<leader>af", "<cmd>AgyFocus<cr>", desc = "Focus Agy" },
      { "<leader>ar", "<cmd>Agy --resume<cr>", desc = "Resume Agy" },
      { "<leader>aC", "<cmd>Agy --continue<cr>", desc = "Continue Agy" },
      { "<leader>am", "<cmd>AgySelectModel<cr>", desc = "Select Google/Agy model" },
      { "<leader>ae", "<cmd>AgySelectEffort<cr>", desc = "Select reasoning effort" },
      { "<leader>aM", "<cmd>AgySelectMode<cr>", desc = "Select execution mode" },
      { "<leader>al", "<cmd>AgyConversations<cr>", desc = "Pick/resume conversation" },
      { "<leader>au", "<cmd>AgyUsage<cr>", desc = "Show Agy quota usage" },
      { "<leader>av", "<cmd>AgyAgentView<cr>", desc = "Agy Agent View (float)" },
      { "<leader>aV", "<cmd>AgyAgentView!<cr>", desc = "Agy Agent View (needs you)" },
      { "<leader>ap", "<cmd>AgyAsk<cr>", mode = { "n", "v" }, desc = "Ask Agy (inline prompt)" },
      { "<leader>a/", "<cmd>AgySlash<cr>", mode = { "n", "v" }, desc = "Agy workflow (/plan, /grill-me, ...)" },
      { "<leader>ax", "<cmd>AgySendDiagnostics<cr>", mode = { "n", "v" }, desc = "Send LSP diagnostics" },
      { "<leader>aX", "<cmd>AgySendDiagnostics! workspace<cr>", desc = "Fix workspace diagnostics" },
      { "<leader>ab", "<cmd>AgyAdd %<cr>", desc = "Add buffer" },
      { "<leader>as", "<cmd>AgySend<cr>", mode = "v", desc = "Send selection" },
      {
        "<leader>as",
        "<cmd>AgyTreeAdd<cr>",
        ft = { "neo-tree", "NvimTree", "oil", "minifiles", "netrw", "snacks_picker_list" },
        desc = "Add file",
      },
      { "<leader>aa", "<cmd>AgyDiffAccept<cr>", desc = "Accept diff" },
      { "<leader>ad", "<cmd>AgyDiffDeny<cr>", desc = "Deny diff" },
    },
  },
}
```

## Commands

| Command | Description |
| --- | --- |
| `:Agy [args]` | Toggle the Agy terminal split (passes optional flags like `--resume`, `--continue`) |
| `:AgyFocus [args]` | Focus Agy if unfocused, or hide if already focused |
| `:AgyOpen [args]` / `:AgyClose` | Open or stop/close the Agy terminal session |
| `:AgyAsk[!] [prompt]` | Inline prompt with automatic `@file` or `@file#Lstart-end` context (`!` omits file context) |
| `:AgySlash[!] [cmd] [prompt]` | Pick or run an `agy` workflow (`/plan`, `/fast`, `/goal`, `/grill-me`, `/boost`, `/compact`, etc.) |
| `:AgySendDiagnostics[!] [buffer\|line\|workspace]` | Send LSP diagnostics to Agy (`!` auto-submits a fix request) |
| `:AgySelectModel[!] [args]` | Pick a Google Gemini / Orchestrator model (`!` starts fresh without `--continue`) |
| `:AgyRefreshModels` | Force-refresh model list from `agy models` and open picker |
| `:AgySelectEffort[!]` | Pick reasoning effort (`none`, `low`, `medium`, `high`, `xhigh`, `max`) |
| `:AgySelectMode[!]` | Pick execution mode (`accept-edits`, `auto`, `plan`) |
| `:AgyConversations` | Browse and resume saved `agy` conversations |
| `:AgyAgentView[!] [args]` | Toggle centered floating `agy agentview` overlay (`!` passes `--needs-you`) |
| `:AgyUsage` | Open floating Google Antigravity quota dashboard |
| `:AgyAdd [file] [start] [end]` | Add file/directory (default `%`) as an `@mention` |
| `:AgySend` | Send active visual range or explorer selection to Agy |
| `:AgySendText[!] {text}` | Send text to Agy and submit (`!` inserts without submitting) |
| `:AgyTreeAdd` | Add selected file(s) from explorer / Snacks picker |
| `:AgyDiffAccept` / `:AgyDiffDeny` | Accept or reject the active proposed diff |
| `:AgyCloseAllDiffs` | Reject and close all pending diffs |
| `:AgyStatus` | Show MCP server port, bridge registration, model, effort, and terminal state |
| `:AgyStart` / `:AgyStop` | Start or stop the embedded MCP HTTP IDE server |
| `:AgyMcpInstall` / `:AgyMcpUninstall` | Manually install/remove the `agy-nvim` entry in `~/.gemini/config/mcp_config.json` |
| `:checkhealth agy` | Verify Neovim, `agy` binary, `snacks.nvim`, lockfile, and MCP registration |

## Running Tests

```bash
nvim --headless --clean -u NONE -l tests/run_tests.lua
```
