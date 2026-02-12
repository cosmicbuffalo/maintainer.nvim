local M = {}

local Config = require("maintainer.config")
local Backend = require("maintainer.backend")
local State = require("maintainer.state")

---Setup the maintainer.nvim plugin
---@param opts? MaintainerConfig
function M.setup(opts)
  local _, err = Config.setup(opts)
  if err then
    vim.notify("[maintainer.nvim]: " .. err, vim.log.levels.ERROR)
    return
  end

  -- Initialize backend for state persistence
  local config = Config.get()
  Backend.setup(config.backend_path, config.sync_backend)

  -- Load persisted state (dev mode toggles, etc.)
  State.load()

  -- Setup automatic activity tracking (unless disabled)
  if config.activity_limit ~= false then
    local Activity = require("maintainer.activity")
    Activity.setup()
  end

  -- Apply dev mode overrides to lazy.nvim before plugins load
  -- This needs to happen early, ideally before lazy setup
  M.apply_dev_overrides()

  -- Setup user commands
  M.setup_commands()
end

---Check if a plugin should use its dev directory.
---Can be called before setup() — reads dev_mode state file directly.
---Intended for use in lazy.nvim plugin specs:
---   dir = require("maintainer").dev_dir("my-plugin.nvim") or nil,
---@param plugin_name string
---@return string|nil dev_path The dev directory path if dev mode is enabled, nil otherwise
function M.dev_dir(plugin_name)
  -- Load dev mode state directly from file (no full setup needed)
  local dev_mode_file = State.get_dev_mode_file and State.get_dev_mode_file()
    or (vim.fn.stdpath("data") .. "/maintainer_dev_mode.json")
  local file = io.open(dev_mode_file, "r")
  if not file then
    return nil
  end
  local content = file:read("*a")
  file:close()

  local ok, dev_mode = pcall(vim.json.decode, content)
  if not ok or not dev_mode or not dev_mode[plugin_name] then
    return nil
  end

  -- Try to find the dev_dir from config, or fall back to the default (~)
  local config = Config.get()
  local dev_dir = (config and config.dev_dir) or vim.fn.expand("~")

  local dev_path = dev_dir .. "/" .. plugin_name
  if vim.fn.isdirectory(dev_path) == 1 then
    return dev_path
  end

  return nil
end

---Apply dev mode overrides to lazy.nvim plugin paths.
---Note: This only works if called after lazy.nvim has loaded its config
---but before plugins are actually loaded. For most reliable dev mode,
---use the `dir` field in your lazy.nvim plugin spec:
---   { "user/plugin.nvim", dir = require("maintainer").dev_dir("plugin.nvim") }
function M.apply_dev_overrides()
  local config = Config.get()
  if not config then
    return
  end

  local state = State.get()
  if not state.dev_mode then
    return
  end

  -- Patch lazy.nvim plugin directories for plugins in dev mode
  local ok, lazy_config = pcall(require, "lazy.core.config")
  if not ok then
    return
  end

  for plugin_name, enabled in pairs(state.dev_mode) do
    if enabled and lazy_config.plugins[plugin_name] then
      local dev_path = config.dev_dir .. "/" .. plugin_name
      if vim.fn.isdirectory(dev_path) == 1 then
        lazy_config.plugins[plugin_name].dir = dev_path
        lazy_config.plugins[plugin_name]._.is_local = true
      end
    end
  end
end

---Setup user commands
function M.setup_commands()
  vim.api.nvim_create_user_command("Maintainer", function(opts)
    local args = vim.split(opts.args, "%s+", { trimempty = true })
    local cmd = args[1] or "open"

    if cmd == "open" then
      M.open()
    elseif cmd == "refresh" then
      M.refresh()
    elseif cmd == "dev" then
      local plugin = args[2]
      if plugin then
        M.toggle_dev_mode(plugin)
      else
        vim.notify("[maintainer.nvim]: Usage: Maintainer dev <plugin-name>", vim.log.levels.WARN)
      end
    elseif cmd == "list" then
      M.list_plugins()
    else
      vim.notify("[maintainer.nvim]: Unknown command: " .. cmd, vim.log.levels.WARN)
    end
  end, {
    nargs = "*",
    desc = "Maintainer.nvim commands",
    complete = function(arglead, cmdline, _cursorpos)
      local args = vim.split(cmdline, "%s+", { trimempty = true })
      if #args <= 2 then
        return vim.tbl_filter(function(cmd)
          return vim.startswith(cmd, arglead)
        end, { "open", "refresh", "dev", "list" })
      elseif args[2] == "dev" then
        local plugins = require("maintainer.plugins").get_maintained()
        return vim.tbl_filter(function(name)
          return vim.startswith(name, arglead)
        end, vim.tbl_keys(plugins))
      end
      return {}
    end,
  })
end

---Open the maintainer TUI
function M.open()
  require("maintainer.ui").open()
end

---Close the maintainer TUI
function M.close()
  require("maintainer.ui").close()
end

---Refresh plugin data
function M.refresh()
  require("maintainer.plugins").refresh()
end

---Toggle dev mode for a plugin
---@param plugin_name string
function M.toggle_dev_mode(plugin_name)
  local Plugins = require("maintainer.plugins")
  local maintained = Plugins.get_maintained()

  if not maintained[plugin_name] then
    vim.notify("[maintainer.nvim]: " .. plugin_name .. " is not a maintained plugin", vim.log.levels.WARN)
    return
  end

  local state = State.get()
  state.dev_mode = state.dev_mode or {}
  state.dev_mode[plugin_name] = not state.dev_mode[plugin_name]
  State.save()

  local mode = state.dev_mode[plugin_name] and "dev" or "lazy"
  vim.notify(
    "[maintainer.nvim]: " .. plugin_name .. " now using " .. mode .. " version (restart required)",
    vim.log.levels.INFO
  )
end

---List maintained plugins
function M.list_plugins()
  local Plugins = require("maintainer.plugins")
  local maintained = Plugins.get_maintained()

  local lines = { "Maintained plugins:" }
  for name, plugin in pairs(maintained) do
    local status = plugin.dev_mode and "[DEV]" or "[LAZY]"
    table.insert(lines, string.format("  %s %s", status, name))
  end

  vim.notify(table.concat(lines, "\n"), vim.log.levels.INFO)
end

return M
