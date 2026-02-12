describe("maintainer.init", function()
  before_each(function()
    -- Reset all modules
    package.loaded["maintainer"] = nil
    package.loaded["maintainer.config"] = nil
    package.loaded["maintainer.state"] = nil

    -- Clean up any user commands from prior tests
    pcall(vim.api.nvim_del_user_command, "Maintainer")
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
        state_file = "/tmp/maintainer_init_test_state.json",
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
        state_file = "/tmp/maintainer_init_test_state.json",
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
        dev_dir = "/tmp/test-dev-plugins",
        state_file = "/tmp/maintainer_init_test_state.json",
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
        dev_dir = "/tmp/test-dev-plugins",
        state_file = "/tmp/maintainer_init_test_state.json",
      })

      -- Force plugins to load
      local Plugins = require("maintainer.plugins")
      Plugins.refresh({ fetch_remote = false })

      -- Should not crash
      assert.has_no.errors(function()
        M.toggle_dev_mode("nonexistent-plugin")
      end)
    end)
  end)

  describe("list_plugins", function()
    it("should not crash when listing plugins", function()
      local M = require("maintainer")
      M.setup({
        github_username = "cosmicbuffalo",
        dev_dir = "/tmp/test-dev-plugins",
        state_file = "/tmp/maintainer_init_test_state.json",
      })

      assert.has_no.errors(function()
        M.list_plugins()
      end)
    end)
  end)
end)
