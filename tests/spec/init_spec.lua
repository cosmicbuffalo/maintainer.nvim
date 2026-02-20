describe("maintainer.init", function()
  local init_test_dev_dir = "/tmp/maintainer_init_test_dev_plugins"

  before_each(function()
    -- Reset all modules
    package.loaded["maintainer"] = nil
    package.loaded["maintainer.config"] = nil
    package.loaded["maintainer.state"] = nil
    package.loaded["lazy.core.loader"] = nil
    package.loaded["lazy.core.handler"] = nil
    package.loaded["lazy.core.util"] = nil
    package.loaded["lazy.core.cache"] = nil

    -- Clean up any user commands from prior tests
    pcall(vim.api.nvim_del_user_command, "Maintainer")
    vim.fn.delete(init_test_dev_dir, "rf")
  end)

  describe("setup", function()
    it("should error without github_username", function()
      local M = require("maintainer")
      -- Should notify error but not crash
      assert.has_no.errors(function()
        M.setup({})
      end)
      -- Config should not be set
      local Config = require("maintainer.config")
      assert.is_nil(Config.get())
    end)

    it("should setup successfully with valid config", function()
      local M = require("maintainer")
      M.setup({
        github_username = "testuser",
        dev_dir = "/tmp/dev",
        backend_path = "/tmp/maintainer_init_test_backend",
      })
      local Config = require("maintainer.config")
      assert.is_not_nil(Config.get())
      assert.equals("testuser", Config.get().github_username)
    end)

    it("should register the Maintainer command", function()
      local M = require("maintainer")
      M.setup({
        github_username = "testuser",
        dev_dir = "/tmp/dev",
        backend_path = "/tmp/maintainer_init_test_backend",
      })
      -- Verify command exists by checking it doesn't error
      local commands = vim.api.nvim_get_commands({})
      assert.is_not_nil(commands["Maintainer"])
    end)
  end)

  describe("toggle_dev_mode", function()
    it("should toggle dev mode for a maintained plugin", function()
      local M = require("maintainer")
      M.setup({
        github_username = "cosmicbuffalo",
        dev_dir = init_test_dev_dir,
        backend_path = "/tmp/maintainer_init_test_backend",
      })

      -- Force plugins to load
      local Plugins = require("maintainer.plugins")
      Plugins.refresh({ fetch_remote = false })

      local State = require("maintainer.state")
      assert.is_false(State.is_dev_mode("eyeliner.nvim"))

      M.toggle_dev_mode("eyeliner.nvim")
      assert.is_true(State.is_dev_mode("eyeliner.nvim"))

      M.toggle_dev_mode("eyeliner.nvim")
      assert.is_false(State.is_dev_mode("eyeliner.nvim"))
    end)

    it("should warn for non-maintained plugins", function()
      local M = require("maintainer")
      M.setup({
        github_username = "cosmicbuffalo",
        dev_dir = init_test_dev_dir,
        backend_path = "/tmp/maintainer_init_test_backend",
      })

      -- Force plugins to load
      local Plugins = require("maintainer.plugins")
      Plugins.refresh({ fetch_remote = false })

      -- Should not crash
      assert.has_no.errors(function()
        M.toggle_dev_mode("nonexistent-plugin")
      end)
    end)

    it("should patch lazy dir and reload immediately when loader is available", function()
      local M = require("maintainer")
      M.setup({
        github_username = "cosmicbuffalo",
        dev_dir = init_test_dev_dir,
        backend_path = "/tmp/maintainer_init_test_backend",
      })

      -- Create dev copy path for toggle target
      vim.fn.mkdir(init_test_dev_dir .. "/eyeliner.nvim", "p")

      -- Force plugins to load
      local Plugins = require("maintainer.plugins")
      Plugins.refresh({ fetch_remote = false })

      local lazy_config = require("lazy.core.config")
      local original_dir = lazy_config.plugins["eyeliner.nvim"].dir

      package.loaded["lazy.core.loader"] = {
        deactivate = function(plugin)
          plugin._maintainer_deactivated_from = plugin.dir
          plugin._.loaded = nil
        end,
        load = function(plugin)
          plugin._maintainer_reloaded = true
        end,
      }
      package.loaded["lazy.core.handler"] = {
        enable = function(plugin)
          plugin._maintainer_handler_enabled = true
        end,
      }

      M.toggle_dev_mode("eyeliner.nvim")

      local expected_dev_dir = init_test_dev_dir .. "/eyeliner.nvim"
      assert.equals(expected_dev_dir, lazy_config.plugins["eyeliner.nvim"].dir)
      assert.equals(original_dir, lazy_config.plugins["eyeliner.nvim"]._maintainer_deactivated_from)
      assert.is_true(lazy_config.plugins["eyeliner.nvim"]._maintainer_handler_enabled)
      assert.is_true(lazy_config.plugins["eyeliner.nvim"]._maintainer_reloaded)

      -- Mark loaded again so switching back also follows reload path
      lazy_config.plugins["eyeliner.nvim"]._.loaded = true
      M.toggle_dev_mode("eyeliner.nvim")
      assert.equals(original_dir, lazy_config.plugins["eyeliner.nvim"].dir)
      assert.equals(expected_dev_dir, lazy_config.plugins["eyeliner.nvim"]._maintainer_deactivated_from)
    end)

    it("should clear lazy unloaded module cache during live dir switch", function()
      local M = require("maintainer")
      M.setup({
        github_username = "cosmicbuffalo",
        dev_dir = init_test_dev_dir,
        backend_path = "/tmp/maintainer_init_test_backend",
      })

      vim.fn.mkdir(init_test_dev_dir .. "/eyeliner.nvim", "p")

      local Plugins = require("maintainer.plugins")
      Plugins.refresh({ fetch_remote = false })

      local util_stub = {
        unloaded_cache = {
          eyeliner = { "/tmp/old-eyeliner-dir" },
          updater = { "/tmp/keep-updater-dir" },
        },
        normname = function(name)
          return name == "eyeliner.nvim" and "eyeliner" or name
        end,
        topmod = function(modname)
          return modname:match("^[^./]+") or modname
        end,
        walkmods = function(_, fn)
          fn("eyeliner")
        end,
      }
      package.loaded["lazy.core.util"] = util_stub
      package.loaded["lazy.core.cache"] = {
        reset = function() end,
      }
      package.loaded["lazy.core.loader"] = {
        deactivate = function(plugin)
          plugin._.loaded = nil
        end,
        load = function(plugin)
          plugin._.loaded = { start = "reload" }
        end,
      }
      package.loaded["lazy.core.handler"] = {
        enable = function() end,
      }

      local original_loader_reset = vim.loader and vim.loader.reset or nil
      local loader_reset_calls = 0
      if vim.loader then
        vim.loader.reset = function()
          loader_reset_calls = loader_reset_calls + 1
        end
      end

      M.toggle_dev_mode("eyeliner.nvim")

      if vim.loader then
        vim.loader.reset = original_loader_reset
      end

      assert.is_nil(util_stub.unloaded_cache.eyeliner)
      assert.is_nil(util_stub.unloaded_cache.updater)
      if original_loader_reset ~= nil then
        assert.is_true(loader_reset_calls > 0)
      end
    end)

    it("should suspend and restore module cache loader during live reload", function()
      local M = require("maintainer")
      M.setup({
        github_username = "cosmicbuffalo",
        dev_dir = init_test_dev_dir,
        backend_path = "/tmp/maintainer_init_test_backend",
      })

      vim.fn.mkdir(init_test_dev_dir .. "/eyeliner.nvim", "p")

      local Plugins = require("maintainer.plugins")
      Plugins.refresh({ fetch_remote = false })

      local old_vim_loader = vim.loader
      local enable_calls = {}
      local loader_stub = {
        enabled = true,
        enable = function(flag)
          table.insert(enable_calls, flag)
          loader_stub.enabled = flag ~= false
        end,
        reset = function() end,
      }
      vim.loader = loader_stub
      package.loaded["lazy.core.cache"] = loader_stub
      package.loaded["lazy.core.util"] = {
        unloaded_cache = {},
        normname = function(name)
          return name == "eyeliner.nvim" and "eyeliner" or name
        end,
        walkmods = function(_, fn)
          fn("eyeliner")
        end,
      }
      package.loaded["lazy.core.loader"] = {
        deactivate = function(plugin)
          plugin._.loaded = nil
        end,
        load = function(plugin)
          plugin._.loaded = { start = "reload" }
        end,
      }
      package.loaded["lazy.core.handler"] = {
        enable = function() end,
      }

      local ok, err = pcall(M.toggle_dev_mode, "eyeliner.nvim")

      vim.loader = old_vim_loader
      package.loaded["lazy.core.cache"] = nil

      assert.is_true(ok)
      assert.is_nil(err)
      assert.equals(2, #enable_calls)
      assert.equals(false, enable_calls[1])
      assert.equals(true, enable_calls[2])
    end)

    it("should continue reload when lazy deactivate fails with missing module", function()
      local M = require("maintainer")
      M.setup({
        github_username = "cosmicbuffalo",
        dev_dir = init_test_dev_dir,
        backend_path = "/tmp/maintainer_init_test_backend",
      })

      vim.fn.mkdir(init_test_dev_dir .. "/eyeliner.nvim", "p")

      local Plugins = require("maintainer.plugins")
      Plugins.refresh({ fetch_remote = false })

      local lazy_config = require("lazy.core.config")
      lazy_config.plugins["eyeliner.nvim"]._.loaded = { source = "test" }

      local disabled = false
      package.loaded["lazy.core.util"] = {
        unloaded_cache = {},
        normname = function(name)
          return name == "eyeliner.nvim" and "eyeliner" or name
        end,
        walkmods = function(_, fn)
          fn("eyeliner")
        end,
      }
      package.loaded["lazy.core.cache"] = {
        reset = function() end,
      }
      package.loaded["lazy.core.loader"] = {
        deactivate = function()
          error("module 'eyeliner' not found: no file './eyeliner.lua'")
        end,
        load = function(plugin)
          plugin._maintainer_reloaded = true
        end,
      }
      package.loaded["lazy.core.handler"] = {
        disable = function()
          disabled = true
        end,
        enable = function() end,
      }

      assert.has_no.errors(function()
        M.toggle_dev_mode("eyeliner.nvim")
      end)

      assert.is_true(disabled)
      assert.is_true(lazy_config.plugins["eyeliner.nvim"]._maintainer_reloaded)
      assert.equals(init_test_dev_dir .. "/eyeliner.nvim", lazy_config.plugins["eyeliner.nvim"].dir)
    end)
  end)

  describe("list_plugins", function()
    it("should not crash when listing plugins", function()
      local M = require("maintainer")
      M.setup({
        github_username = "cosmicbuffalo",
        dev_dir = init_test_dev_dir,
        backend_path = "/tmp/maintainer_init_test_backend",
      })

      assert.has_no.errors(function()
        M.list_plugins()
      end)
    end)
  end)
end)
