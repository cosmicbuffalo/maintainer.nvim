local M = {}

local Config = require("maintainer.config")
local Backend = require("maintainer.backend")
local State = require("maintainer.state")

---@return string
local function current_plugin_root()
  local src = debug.getinfo(1, "S").source
  if src:sub(1, 1) == "@" then
    src = src:sub(2)
  end
  return vim.fs.normalize(vim.fn.fnamemodify(src, ":p:h:h:h"))
end

---@return string|nil
local function find_self_plugin_name()
  local ok, lazy_config = pcall(require, "lazy.core.config")
  if not ok then
    return nil
  end

  local root = current_plugin_root()
  for name, plugin in pairs(lazy_config.plugins or {}) do
    if plugin and plugin.dir and vim.fs.normalize(plugin.dir) == root then
      return name
    end
  end

  return nil
end

---@param path string|nil
local function remove_from_runtimepath(path)
  if not path or path == "" then
    return
  end

  ---@param candidate string
  ---@return string normalized
  ---@return string|nil realpath
  local function canonicalize(candidate)
    local normalized = vim.fs.normalize(candidate):gsub("/+$", "")
    local realpath = vim.uv.fs_realpath(normalized)
    if realpath and realpath ~= "" then
      realpath = vim.fs.normalize(realpath):gsub("/+$", "")
    end
    return normalized, realpath
  end

  local target, target_real = canonicalize(path)
  local target_after = target .. "/after"
  local target_after_real = target_real and (target_real .. "/after") or nil

  local function matches_target(normalized, realpath)
    return normalized == target
      or normalized == target_after
      or normalized == target_real
      or normalized == target_after_real
      or realpath == target
      or realpath == target_after
      or realpath == target_real
      or realpath == target_after_real
  end

  local rtp = vim.opt.rtp:get()
  local filtered = {}
  for _, entry in ipairs(rtp) do
    local normalized, realpath = canonicalize(entry)
    if not matches_target(normalized, realpath) then
      table.insert(filtered, entry)
    end
  end
  vim.opt.rtp = filtered
end

---@param fn fun()
---@return boolean ok
---@return string|nil err
local function with_command_redefine_compat(fn)
  local orig_create = vim.api.nvim_create_user_command
  local orig_buf_create = vim.api.nvim_buf_create_user_command

  ---@diagnostic disable-next-line: duplicate-set-field
  vim.api.nvim_create_user_command = function(name, command, opts)
    local ok, result = pcall(orig_create, name, command, opts)
    if ok then
      return result
    end
    local err = tostring(result)
    if err:find("E174", 1, true) or err:find("already exists", 1, true) then
      pcall(vim.api.nvim_del_user_command, name)
      return orig_create(name, command, opts)
    end
    error(result)
  end

  ---@diagnostic disable-next-line: duplicate-set-field
  vim.api.nvim_buf_create_user_command = function(buffer, name, command, opts)
    local ok, result = pcall(orig_buf_create, buffer, name, command, opts)
    if ok then
      return result
    end
    local err = tostring(result)
    if err:find("E174", 1, true) or err:find("already exists", 1, true) then
      pcall(vim.api.nvim_buf_del_user_command, buffer, name)
      return orig_buf_create(buffer, name, command, opts)
    end
    error(result)
  end

  local ok, err = pcall(fn)

  vim.api.nvim_create_user_command = orig_create
  vim.api.nvim_buf_create_user_command = orig_buf_create

  if not ok then
    return false, tostring(err)
  end
  return true, nil
end

---@param path string|nil
local function clear_lua_modules_for_path(path)
  if not path or path == "" then
    return
  end

  local ok_util, util = pcall(require, "lazy.core.util")
  if not ok_util or type(util.walkmods) ~= "function" then
    return
  end

  pcall(util.walkmods, path .. "/lua", function(modname)
    package.loaded[modname] = nil
    package.preload[modname] = nil
  end)
end

---@param prefix string|nil
local function clear_module_prefix(prefix)
  if not prefix or prefix == "" then
    return
  end
  local needle = prefix .. "."
  for name, _ in pairs(package.loaded) do
    if name == prefix or vim.startswith(name, needle) then
      package.loaded[name] = nil
    end
  end
  for name, _ in pairs(package.preload) do
    if name == prefix or vim.startswith(name, needle) then
      package.preload[name] = nil
    end
  end
end

local function reset_module_resolution_caches()
  local ok_util, util = pcall(require, "lazy.core.util")
  if ok_util and util and type(util.unloaded_cache) == "table" then
    for key, _ in pairs(util.unloaded_cache) do
      util.unloaded_cache[key] = nil
    end
  end

  if vim.loader and type(vim.loader.reset) == "function" then
    pcall(vim.loader.reset)
  end
end

---@param fn fun(): boolean, string|nil
---@return boolean ok
---@return string|nil err
local function with_module_cache_suspended(fn)
  local restore = nil

  local ok_cache, cache = pcall(require, "lazy.core.cache")
  if ok_cache and cache then
    if vim.loader and cache == vim.loader and type(vim.loader.enable) == "function" then
      if vim.loader.enabled == true then
        pcall(vim.loader.enable, false)
        restore = function()
          pcall(vim.loader.enable, true)
        end
      end
    elseif type(cache.disable) == "function" and type(cache.enable) == "function" and cache.enabled == true then
      pcall(cache.disable)
      restore = function()
        pcall(cache.enable)
      end
    end
  end

  local ok, ret_ok, ret_err = pcall(fn)

  if restore then
    restore()
  end

  if not ok then
    return false, tostring(ret_ok)
  end
  return ret_ok, ret_err
end

---@param loader table
---@param handler table
---@param plugin table
---@param previous_dir string|nil
---@param current_dir string
---@return boolean ok
---@return string|nil err
local function deactivate_plugin(loader, handler, plugin, previous_dir, current_dir)
  plugin.dir = previous_dir or current_dir
  local ok_deactivate, deactivate_err = pcall(loader.deactivate, plugin)
  plugin.dir = current_dir
  if ok_deactivate then
    return true, nil
  end

  local err = tostring(deactivate_err)
  local missing_main_module = err:find("module '", 1, true) and err:find("not found", 1, true)
  if missing_main_module then
    -- If the plugin main module was already purged, emulate lazy's remaining
    -- deactivate steps so a live switch can continue.
    pcall(handler.disable, plugin)
    plugin._.cache = nil
    plugin._.loaded = nil
    return true, nil
  end

  return false, "deactivate failed: " .. err
end

---@param plugin_name string
---@param enabled boolean
---@return boolean ok
---@return string|nil err
local function patch_lazy_plugin_dir(plugin_name, enabled)
  local config = Config.get()
  if not config then
    return false, "configuration not loaded"
  end

  local ok, lazy_config = pcall(require, "lazy.core.config")
  if not ok then
    return false, "lazy.nvim config not available"
  end

  local plugin = lazy_config.plugins and lazy_config.plugins[plugin_name]
  if not plugin then
    return false, "plugin not found in lazy.nvim config"
  end

  plugin._ = plugin._ or {}
  local dev_dir = config.dev_dir .. "/" .. plugin_name

  if enabled then
    if vim.fn.isdirectory(dev_dir) ~= 1 then
      return false, "dev copy not found at " .. dev_dir
    end

    -- Remember lazy-managed path for switching back in this session.
    -- This must happen before changing dir.
    if not plugin._.maintainer_lazy_dir then
      plugin._.maintainer_lazy_dir = plugin.dir
    end

    plugin.dir = dev_dir
    plugin._.is_local = true
    plugin._.installed = true
    return true, nil
  end

  local lazy_dir = plugin._.maintainer_lazy_dir
  if not lazy_dir then
    local root = lazy_config.options and lazy_config.options.root or nil
    if root and root ~= "" then
      lazy_dir = root .. "/" .. plugin_name
    end
  end
  if not lazy_dir then
    return false, "could not determine lazy-managed plugin path"
  end

  plugin.dir = lazy_dir
  plugin._.installed = vim.fn.isdirectory(lazy_dir) == 1
  local root = lazy_config.options and lazy_config.options.root or ""
  local normalized_dir = vim.fs.normalize(lazy_dir)
  local normalized_root = root ~= "" and vim.fs.normalize(root) or ""
  plugin._.is_local = normalized_root == "" or not vim.startswith(normalized_dir, normalized_root .. "/")
  return true, nil
end

---@param plugin_name string
---@return boolean ok
---@return string|nil err
---@param previous_dir? string
local function reload_lazy_plugin(plugin_name, previous_dir)
  local ok_cfg, lazy_config = pcall(require, "lazy.core.config")
  if not ok_cfg then
    return false, "lazy.nvim config not available"
  end
  local plugin = lazy_config.plugins and lazy_config.plugins[plugin_name]
  if not plugin then
    return false, "plugin not found in lazy.nvim config"
  end

  local ok_loader, loader = pcall(require, "lazy.core.loader")
  if not ok_loader then
    return false, "lazy loader not available"
  end

  local ok_handler, handler = pcall(require, "lazy.core.handler")
  if not ok_handler then
    return false, "lazy handler not available"
  end

  local was_loaded = plugin._ and plugin._.loaded ~= nil
  local current_dir = plugin.dir
  local main_candidates = {}
  local function add_main(name)
    if not name or name == "" then
      return
    end
    for _, existing in ipairs(main_candidates) do
      if existing == name then
        return
      end
    end
    table.insert(main_candidates, name)
  end
  add_main(plugin.main)
  local ok_util, util = pcall(require, "lazy.core.util")
  if ok_util and util and util.normname then
    add_main(util.normname(plugin.name))
  end
  if loader.get_main then
    local ok_main, detected = pcall(loader.get_main, plugin)
    if ok_main then
      add_main(detected)
    end
  end

  -- Deactivate before purging package.loaded/rtp so lazy can still access
  -- plugin main modules for optional `deactivate()` hooks.
  if was_loaded then
    local ok_deactivate, deactivate_err = deactivate_plugin(loader, handler, plugin, previous_dir, current_dir)
    if not ok_deactivate then
      return false, deactivate_err
    end
  end

  -- Ensure runtimepath doesn't keep stale old/new entries ahead of reload.
  remove_from_runtimepath(previous_dir)
  remove_from_runtimepath(current_dir)

  -- Always evict Lua modules for both paths so stale package.loaded entries
  -- can't keep serving old code even when lazy marks the plugin unloaded.
  clear_lua_modules_for_path(previous_dir)
  clear_lua_modules_for_path(current_dir)
  for _, main in ipairs(main_candidates) do
    clear_module_prefix(main)
  end
  reset_module_resolution_caches()

  -- Reset lazy module index cache for both paths.
  local ok_cache, cache = pcall(require, "lazy.core.cache")
  if ok_cache then
    pcall(cache.reset)
    if previous_dir and previous_dir ~= "" then
      pcall(cache.reset, previous_dir)
    end
    if current_dir and current_dir ~= "" then
      pcall(cache.reset, current_dir)
    end
  end

  return with_module_cache_suspended(function()
    local ok_enable, enable_err = pcall(handler.enable, plugin)
    if not ok_enable then
      return false, "handler enable failed: " .. tostring(enable_err)
    end

    if plugin.init then
      local ok_init, init_err = pcall(plugin.init, plugin)
      if not ok_init then
        return false, "init failed: " .. tostring(init_err)
      end
    end

    local should_load = was_loaded
    if plugin.lazy == false then
      should_load = true
    end

    local events = plugin._.handlers and plugin._.handlers.event and plugin._.handlers.event or {}
    for _, event in pairs(events) do
      if event.id:find("VimEnter") or event.id:find("UIEnter") or event.id:find("VeryLazy") then
        should_load = true
        break
      end
    end

    if should_load then
      local ok_load, load_err = with_command_redefine_compat(function()
        loader.load(plugin, { start = "reload" })
      end)
      if not ok_load then
        return false, "load failed: " .. tostring(load_err)
      end
    end

    return true, nil
  end)
end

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

  -- If maintainer itself is toggled to dev mode but wasn't loaded from dev_dir,
  -- surface a precise warning about the bootstrap limitation.
  local self_name = find_self_plugin_name()
  if self_name and State.is_dev_mode(self_name) then
    local expected_dev_dir = config.dev_dir .. "/" .. self_name
    if vim.fn.isdirectory(expected_dev_dir) == 1 and vim.fs.normalize(expected_dev_dir) ~= current_plugin_root() then
      vim.notify(
        "[maintainer.nvim]: "
          .. self_name
          .. " is set to DEV mode, but this session loaded it from "
          .. current_plugin_root()
          .. ". Self-hosting maintainer requires a pre-lazy dir bootstrap in your plugin spec.",
        vim.log.levels.WARN
      )
    end
  end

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
        local plugin = lazy_config.plugins[plugin_name]
        plugin._ = plugin._ or {}
        if not plugin._.maintainer_lazy_dir then
          plugin._.maintainer_lazy_dir = plugin.dir
        end
        plugin.dir = dev_path
        plugin._.is_local = true
        plugin._.installed = true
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

  local enabled = state.dev_mode[plugin_name] == true
  local mode = enabled and "dev" or "lazy"

  local self_name = find_self_plugin_name()
  if self_name and plugin_name == self_name then
    if enabled then
      vim.notify(
        "[maintainer.nvim]: Self DEV mode needs spec-level bootstrap (pre-lazy dir resolver in your plugin spec).",
        vim.log.levels.WARN
      )
    end
    vim.notify(
      "[maintainer.nvim]: "
        .. plugin_name
        .. " now requested for "
        .. mode
        .. " mode (restart required for maintainer itself)",
      vim.log.levels.INFO
    )
    return
  end

  -- Best-effort live switch: patch lazy plugin path and reload immediately.
  local ok_cfg, lazy_config = pcall(require, "lazy.core.config")
  local plugin = ok_cfg and lazy_config.plugins and lazy_config.plugins[plugin_name] or nil
  local previous_dir = plugin and plugin.dir or nil

  local patched, patch_err = patch_lazy_plugin_dir(plugin_name, enabled)
  if not patched then
    vim.notify(
      "[maintainer.nvim]: "
        .. plugin_name
        .. " now requested for "
        .. mode
        .. " mode, but live switch failed ("
        .. patch_err
        .. "). Restart required.",
      vim.log.levels.WARN
    )
    return
  end

  local reloaded, reload_err = reload_lazy_plugin(plugin_name, previous_dir)
  if reloaded then
    vim.notify(
      "[maintainer.nvim]: " .. plugin_name .. " switched to " .. mode .. " mode and reloaded",
      vim.log.levels.INFO
    )
  else
    vim.notify(
      "[maintainer.nvim]: "
        .. plugin_name
        .. " now requested for "
        .. mode
        .. " mode, but reload failed ("
        .. reload_err
        .. "). Restart required.",
      vim.log.levels.WARN
    )
  end

  -- Re-scan plugin metadata without re-fetching remote state.
  Plugins.refresh({ fetch_remote = false })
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
