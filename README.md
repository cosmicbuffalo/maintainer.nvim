# maintainer.nvim

A TUI for neovim plugin maintainers to manage their plugins from within neovim.

## Features

- **Auto-detection**: Automatically detects your maintained plugins via GitHub username
- **Version tracking**: See lazy, dev, and remote versions side-by-side with ahead/behind indicators
- **Dev/Lazy toggle**: Switch between lazy.nvim installed version and local dev copy without changing your config
- **Clone to dev**: Clone plugins that don't have a local dev copy directly from the TUI
- **Persistent state**: Maintains state across sessions (dev mode toggles, todos)
- **Todo tracking**: Per-plugin todo lists to track what needs to be done
- **Doc viewer**: View README, CHANGELOG, and LICENSE files without leaving the TUI
- **Health check**: Run `:checkhealth maintainer` to verify your setup

## Requirements

- Neovim >= 0.10.0
- [lazy.nvim](https://github.com/folke/lazy.nvim) as your plugin manager
- `git` (required)
- `gh` CLI (optional, for enhanced GitHub integration)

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

If you want to use the **dev mode toggle** feature (switching between lazy-installed and local dev copies), you need to load maintainer.nvim early so it can patch lazy.nvim before other plugins load:

```lua
{
  "cosmicbuffalo/maintainer.nvim",
  lazy = false,  -- Load early for dev mode patching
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

    -- Optional: Additional plugins to track that aren't under your username
    additional_plugins = {
      -- "some-fork-you-maintain",
    },

    -- Optional: Custom path for the state file
    state_file = vim.fn.stdpath("data") .. "/maintainer_state.json",

    -- Optional: Customize keymaps
    keymap = {
      open = "<leader>M",  -- Global keymap to open the TUI
      close = "q",         -- Close the TUI (buffer-local)
      refresh = "r",       -- Refresh plugin data and fetch remote
      toggle_dev = "D",    -- Toggle dev mode for selected plugin
      enter = "<CR>",      -- View plugin details
      back = "<BS>",       -- Go back to list view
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
| `s` | Cycle sort mode (name / updated / todos) |
| `S` | Reverse sort direction |
| `D` | Toggle dev mode for the selected plugin |
| `o` | Open dev directory (clones first if needed) |
| `O` | Open lazy directory (notifies if not installed) |
| `<CR>` | View plugin details |

**Detail View:**

| Key | Action |
|-----|--------|
| `<BS>` | Go back to list view |
| `D` | Toggle dev mode for this plugin |
| `a` | Add a new todo item |
| `x` | Check off (or un-check) the todo under the cursor |
| `d` | Delete the todo under the cursor (asks first) |
| `c` | Clone to dev directory |
| `o` | Open dev directory (clones first if needed) |
| `O` | Open lazy directory (notifies if not installed) |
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

### Version Columns

The list view shows three version columns:

| Column | Description |
|--------|-------------|
| **Remote** | Latest version/SHA from the remote repository (source of truth) |
| **Lazy** | Version/SHA from lazy.nvim's installation |
| **Dev** | Version/SHA from your local dev copy |

### Version Indicators

Each version column can show an indicator comparing to remote:

- **`(↓N)`** - N behind remote (highlighted yellow): releases behind the latest tag for tagged plugins, otherwise commits
- **`(↑N)`** - N commits ahead of remote (highlighted blue) - only possible for dev
- No indicator = synced with remote

For plugins without semantic versions, the commit SHA is shown instead.

## Dev Mode

The dev mode feature allows you to switch between using the lazy.nvim installed version of a plugin and your local development copy, **without modifying your neovim config**.

### How It Works

1. Your local dev copies should be in `dev_dir/plugin-name.nvim/` (e.g., `~/eyeliner.nvim/`)
2. Toggle dev mode with `D` in the TUI or `:Maintainer dev <plugin-name>`
3. The state is persisted to disk immediately
4. **Restart neovim** for the change to take effect
5. On startup, maintainer.nvim patches lazy.nvim's plugin paths before plugins load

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

## Health Check

Run `:checkhealth maintainer` to verify your setup. The health check will:

- Verify Neovim version compatibility
- Check for required tools (git)
- Check for optional tools (gh CLI)
- Verify lazy.nvim is available
- Validate your configuration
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
