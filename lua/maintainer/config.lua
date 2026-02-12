local M = {}

---@class MaintainerConfig
---@field github_username string GitHub username to detect maintained plugins
---@field dev_dir string Directory where local dev copies of plugins are stored
---@field additional_plugins? string[] Additional plugin names to track (not auto-detected)
---@field backend_path? string Directory where backend state files are stored (git repo)
---@field sync_backend? boolean Whether to push/pull backend state to/from a remote
---@field activity_limit? number|false Max activities stored per plugin (default 100, 0 = unlimited, false = disable tracking)
---@field timezone_offset? number|nil Offset from UTC in hours (e.g., -5 for EST, 9 for JST). Nil = use system local time.
---@field keymap? MaintainerKeymaps|false Set to false to disable all default keymaps

---@class MaintainerKeymaps
---@field open? string|false Keymap to open the maintainer TUI (false = disable)
---@field close? string|false Keymap to close the TUI (within the buffer)
---@field refresh? string|false Keymap to refresh plugin data
---@field toggle_dev? string|false Keymap to toggle dev mode for a plugin
---@field enter? string|false Keymap to expand/enter plugin details
---@field back? string|false Keymap to go back to list view

---@type MaintainerConfig
local defaults = {
  github_username = "",
  dev_dir = vim.fn.expand("~"),
  additional_plugins = {},
  backend_path = vim.fn.stdpath("state") .. "/maintainer",
  sync_backend = false,
  activity_limit = 100,
  timezone_offset = nil,
  keymap = {
    open = "<leader>M",
    close = "q",
    refresh = "r",
    toggle_dev = "D",
    enter = "<CR>",
    back = "<BS>",
  },
}

---@type MaintainerConfig|nil
local current_config = nil

---Validate configuration
---@param config MaintainerConfig
---@return string|nil error message if invalid
local function validate(config)
  if not config.github_username or config.github_username == "" then
    return "github_username is required"
  end

  if not config.dev_dir or config.dev_dir == "" then
    return "dev_dir is required"
  end

  return nil
end

---Setup configuration
---@param opts? MaintainerConfig
---@return MaintainerConfig|nil config
---@return string|nil error
function M.setup(opts)
  local config = vim.tbl_deep_extend("force", defaults, opts or {})

  local err = validate(config)
  if err then
    return nil, err
  end

  -- Expand paths
  config.dev_dir = vim.fn.expand(config.dev_dir)
  config.backend_path = vim.fn.expand(config.backend_path)

  current_config = config

  -- Setup global keymap if configured (keymap = false or keymap.open = false disables)
  if config.keymap and config.keymap.open then
    vim.keymap.set("n", config.keymap.open, function()
      require("maintainer").open()
    end, { noremap = true, silent = true, desc = "Open Maintainer" })
  end

  return config, nil
end

---Get current configuration
---@return MaintainerConfig|nil
function M.get()
  return current_config
end

---Get default configuration
---@return MaintainerConfig
function M.defaults()
  return vim.deepcopy(defaults)
end

return M
