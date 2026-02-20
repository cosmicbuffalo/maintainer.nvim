# maintainer.nvim

A TUI for neovim plugin maintainers to manage their plugins from within neovim.

## Features

- **Auto-detection**: Automatically detects your maintained plugins via GitHub username
- **Version tracking**: See lazy, dev, and remote versions side-by-side with ahead/behind indicators
- **Dev/Lazy toggle**: Switch between lazy.nvim installed version and local dev copy without changing your config
- **Clone to dev**: Clone plugins that don't have a local dev copy directly from the TUI
- **Git-backed state backend**: Persists todos/activity per plugin under a backend repo, with optional remote sync
- **Todo tracking**: Per-plugin todo lists to track what needs to be done
- **Activity tracking**: Records edits, branch/commit changes, GitHub events, and TODO lifecycle updates
- **Doc viewer**: View README, CHANGELOG, and LICENSE files without leaving the TUI
- **Async refresh UX**: Auto-refresh on open with animated spinner indicators while remote data is loading
- **Health check**: Run `:checkhealth maintainer` to verify your setup

## Requirements

- Neovim >= 0.10.0
- [lazy.nvim](https://github.com/folke/lazy.nvim) as your plugin manager
- `git` (required)
- `gh` CLI (optional, enables richer GitHub metadata, doc fallbacks, and PR/issue activity events)

## Installation

Add the following to your lazy.nvim plugin specs:

### Basic Installation

```lua
{
  "cosmicbuffalo/maintainer.nvim",
  cmd = "Maintainer",
  keys = {
    { "<leader>M", "<cmd>Maintainer open<cr>", desc = "Open Maintainer" },
  },
  opts = {
    github_username = "your-github-username",
    dev_dir = "~",  -- directory where your plugin dev copies live
  },
}
```

### With Dev Mode Support (Recommended)

`maintainer.nvim` is designed so you can toggle dev mode from the TUI without editing your maintained plugin specs.
To make that work, load maintainer early so it can patch lazy.nvim plugin paths before plugins are loaded:

```lua
{
  "cosmicbuffalo/maintainer.nvim",
  lazy = false,  -- Load early for automatic dev-mode path patching
  priority = 1000,  -- Load before other plugins
  keys = {
    { "<leader>M", "<cmd>Maintainer open<cr>", desc = "Open Maintainer" },
  },
  opts = {
    github_username = "your-github-username",
    dev_dir = "~",  -- directory where your plugin dev copies live
  },
}
```

If you cannot load maintainer early in your setup, `require("maintainer").dev_dir("<plugin>.nvim")` is available as an optional manual fallback.

### Full Configuration Example

```lua
{
  "cosmicbuffalo/maintainer.nvim",
  lazy = false,
  priority = 1000,
  keys = {
    { "<leader>M", "<cmd>Maintainer open<cr>", desc = "Open Maintainer" },
  },
  opts = {
    -- Required: Your GitHub username to auto-detect maintained plugins
    github_username = "your-github-username",

    -- Required: Directory where you keep local dev copies of your plugins
    -- Plugins are expected to be at dev_dir/plugin-name.nvim/
    dev_dir = "~",

    -- Optional: Additional plugin names to track (exact name match)
    additional_plugins = {
      -- "some-fork-you-maintain",
    },
    -- Note: maintainer.nvim only auto-discovers from your active lazy.nvim config.
    -- It does not auto-include repos just because they exist under dev_dir.

    -- Optional: Directory for backend state files (todos/activity), git-initialized
    backend_path = vim.fn.stdpath("state") .. "/maintainer",

    -- Optional: Push/pull backend repo to remote (requires configured git remote)
    sync_backend = false,

    -- Optional: Activity history cap per plugin
    -- 100 = default, 0 = unlimited, false = disable activity tracking
    activity_limit = 100,

    -- Optional: Override timezone used for GitHub event timestamps
    -- nil = system local timezone
    timezone_offset = nil, -- e.g. -5, 0, 9

    -- Optional: Customize keymaps
    -- Set keymap = false to disable all default mappings
    keymap = {
      open = "<leader>M",  -- Global keymap to open the TUI
      close = "q",         -- Close the TUI (buffer-local)
      refresh = "r",       -- Refresh plugin data and fetch remote
      toggle_dev = "D",    -- Toggle dev mode for selected plugin
      enter = "<CR>",      -- View plugin details
      back = "<BS>",       -- Go back to list view
      -- Any individual key can also be disabled with false
      -- e.g. refresh = false
    },
  },
}
```

## Usage

### Commands

| Command | Description |
|---------|-------------|
| `:Maintainer` | Open the maintainer TUI |
| `:Maintainer open` | Open the maintainer TUI |
| `:Maintainer refresh` | Refresh plugin data |
| `:Maintainer dev <plugin>` | Toggle dev mode for a plugin |
| `:Maintainer list` | List all maintained plugins |
| `:checkhealth maintainer` | Check plugin health and configuration |

### TUI Keymaps

**List View:**

| Key | Action |
|-----|--------|
| `q` | Close the TUI |
| `r` | Refresh plugin data (re-fetches remote) |
| `s` | Cycle sort mode (name / todos / updated / activity) |
| `S` | Reverse sort direction |
| `D` | Toggle dev mode for the selected plugin |
| `o` | Open dev directory (clones first if needed) |
| `O` | Open lazy directory (notifies if not installed) |
| `<CR>` | View plugin details |

**Detail View:**

| Key | Action |
|-----|--------|
| `<BS>` / `-` / `<Esc>` | Go back to list view |
| `D` | Toggle dev mode |
| `a` | Add a new todo item |
| `c` | Clone to dev directory |
| `o` | Open dev directory (clones first if needed) |
| `O` | Open lazy directory (notifies if not installed) |
| `<CR>` (on TODO line) | Toggle TODO complete/incomplete |
| `R` | View README |
| `C` | View CHANGELOG |
| `L` | View LICENSE |
| `r` | Refresh plugin data |

**Doc Viewer:**

| Key | Action |
|-----|--------|
| `q` / `<BS>` / `<Esc>` | Close doc viewer |
| `y` | Copy GitHub URL to clipboard |
| `o` | Open file in editor |
| `a` | Add TODO prefilled with doc filename |

`activity` sort falls back to `updated` for plugins with no recorded activity.

### Version Columns

The list view shows three version columns:

| Column | Description |
|--------|-------------|
| **Remote** | Latest version/SHA from the remote repository (source of truth) |
| **Lazy** | Version/SHA from lazy.nvim's installation |
| **Dev** | Version/SHA from your local dev copy |

### Version Indicators

Each version column can show an indicator comparing to remote:

- **`(↓N)`** - N commits behind remote (highlighted yellow)
- **`(↑N)`** - N commits ahead of remote (highlighted blue) - only possible for dev
- No indicator = synced with remote

For plugins without semantic versions, the commit SHA is shown instead.
While remote data is being fetched, spinner frames are shown in place of remote values.

## Dev Mode

The dev mode feature allows you to switch between using the lazy.nvim installed version of a plugin and your local development copy, **without modifying your neovim config**.

### How It Works

1. Your local dev copies should be in `dev_dir/plugin-name.nvim/` (e.g., `~/eyeliner.nvim/`)
2. Toggle dev mode with `D` in the TUI or `:Maintainer dev <plugin-name>`
3. The state is persisted to disk immediately
4. maintainer.nvim attempts a live switch by patching lazy plugin path + reloading the plugin
5. If reload fails (or plugin can't be safely reloaded), restart neovim to guarantee a clean switch
6. On startup, maintainer.nvim applies lazy.nvim path patching for plugins toggled to dev mode
7. No per-plugin spec changes are required when maintainer.nvim is loaded early

### Example Directory Structure

```
~/                              # dev_dir = "~"
├── eyeliner.nvim/              # Your dev copy
├── updater.nvim/               # Your dev copy
└── .local/share/nvim/lazy/     # lazy.nvim's managed plugins
    ├── eyeliner.nvim/          # lazy-installed copy
    └── updater.nvim/           # lazy-installed copy
```

When dev mode is **off** for a plugin, lazy.nvim's copy is used.
When dev mode is **on**, your dev copy is used instead.

## State Backend

Todos and activity logs are stored per plugin under `backend_path`:

```text
<backend_path>/
  <plugin-name>/
    todos.json
    activity.json
```

- `backend_path` defaults to `vim.fn.stdpath("state") .. "/maintainer"`
- The backend directory is automatically initialized as a git repo
- `sync_backend = true` enables pull/push sync (requires a configured git remote)
- Dev mode toggles are intentionally local-only and stored in `maintainer_dev_mode.json`

## Activity Tracking

Activity entries are appended per plugin (not overwritten), including:

- Session starts and debounced file edit summaries
- Branch switches and new commits
- PR/issue opened/closed/merged events (when `gh` is available)
- TODO add/complete/reopen/remove actions

Configuration knobs:

- `activity_limit = 100` (default)
- `activity_limit = 0` for unlimited history
- `activity_limit = false` to disable tracking
- `timezone_offset` to override local timezone for GitHub event timestamps

## Health Check

Run `:checkhealth maintainer` to verify your setup. The health check will:

- Verify Neovim version compatibility
- Check for required tools (git)
- Check for optional tools (gh CLI)
- Verify lazy.nvim is available
- Validate your configuration
- Validate backend repo and sync remote setup (when enabled)
- Count detected maintained plugins

## Development

```bash
# Run tests
make test

# Format code
make format

# Lint code
make lint
```

## License

MIT
