local M = {}

---@class MaintainerConfig
---@field github_username string GitHub username to detect maintained plugins
---@field dev_dir string Directory where local dev copies of plugins are stored
---@field additional_plugins? string[] Additional plugin names to track (not auto-detected)
---@field state_file? string Path to state file for persistence
---@field keymap? MaintainerKeymaps

---@class MaintainerKeymaps
---@field open? string Keymap to open the maintainer TUI
---@field close? string Keymap to close the TUI (within the buffer)
---@field refresh? string Keymap to refresh plugin data
---@field toggle_dev? string Keymap to toggle dev mode for a plugin
---@field enter? string Keymap to expand/enter plugin details
---@field back? string Keymap to go back to list view

---@type MaintainerConfig
local defaults = {
  github_username = "",
  dev_dir = vim.fn.expand("~"),
  additional_plugins = {},
  state_file = vim.fn.stdpath("data") .. "/maintainer_state.json",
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

  -- Expand dev_dir path
  config.dev_dir = vim.fn.expand(config.dev_dir)

  current_config = config

  -- Setup global keymap if configured
  if config.keymap.open then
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
