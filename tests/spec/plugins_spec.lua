local Plugins = require("maintainer.plugins")

describe("maintainer.plugins", function()
  local lazy_root = "/tmp/test-plugins"
  local dev_root = "/tmp/test-dev-plugins"

  before_each(function()
    vim.fn.delete(lazy_root, "rf")
    vim.fn.delete(dev_root, "rf")
    vim.fn.mkdir(lazy_root .. "/eyeliner.nvim", "p")
    vim.fn.mkdir(lazy_root .. "/updater.nvim", "p")
    vim.fn.mkdir(lazy_root .. "/other-plugin", "p")
    vim.fn.mkdir(dev_root .. "/eyeliner.nvim", "p")
    vim.fn.mkdir(dev_root .. "/updater.nvim", "p")
    vim.fn.mkdir(dev_root .. "/lazy.nvim", "p")

    local lazy_config = require("lazy.core.config")
    lazy_config.plugins["eyeliner.nvim"].dir = lazy_root .. "/eyeliner.nvim"
    lazy_config.plugins["updater.nvim"].dir = lazy_root .. "/updater.nvim"
    lazy_config.plugins["other-plugin"].dir = lazy_root .. "/other-plugin"

    -- Reset modules
    package.loaded["maintainer.plugins"] = nil
    package.loaded["maintainer.config"] = nil
    package.loaded["maintainer.state"] = nil

    -- Setup config
    local Config = require("maintainer.config")
    Config.setup({
      github_username = "cosmicbuffalo",
      dev_dir = dev_root,
      additional_plugins = {},
    })

    Plugins = require("maintainer.plugins")
    require("maintainer.state").get().dev_mode = {}
  end)

  after_each(function()
    vim.fn.delete(lazy_root, "rf")
    vim.fn.delete(dev_root, "rf")
  end)

  describe("get_maintained", function()
    it("should detect plugins by github username", function()
      Plugins.refresh({ fetch_remote = false })
      local plugins = Plugins.get_maintained()

      -- Should find cosmicbuffalo's plugins from mock lazy config
      assert.is_not_nil(plugins["eyeliner.nvim"])
      assert.is_not_nil(plugins["updater.nvim"])

      -- Should not include other user's plugins
      assert.is_nil(plugins["other-plugin"])
    end)

    it("should include plugin metadata", function()
      Plugins.refresh({ fetch_remote = false })
      local plugins = Plugins.get_maintained()
      local eyeliner = plugins["eyeliner.nvim"]

      assert.is_not_nil(eyeliner)
      assert.equals("eyeliner.nvim", eyeliner.name)
      assert.matches("github.com/cosmicbuffalo/eyeliner", eyeliner.url)
    end)

    it("should not include plugins only because they exist in dev_dir", function()
      Plugins.refresh({ fetch_remote = false })
      local plugins = Plugins.get_maintained()
      assert.is_nil(plugins["lazy.nvim"])
    end)

    it("should match additional_plugins by exact name only", function()
      local Config = require("maintainer.config")

      Config.setup({
        github_username = "no-such-user",
        dev_dir = dev_root,
        additional_plugins = { "other" },
      })
      Plugins.refresh({ fetch_remote = false })
      local plugins = Plugins.get_maintained()
      assert.is_nil(plugins["other-plugin"])

      Config.setup({
        github_username = "no-such-user",
        dev_dir = dev_root,
        additional_plugins = { "other-plugin" },
      })
      Plugins.refresh({ fetch_remote = false })
      plugins = Plugins.get_maintained()
      assert.is_not_nil(plugins["other-plugin"])
    end)

    it("should derive DEV mode from active lazy path, not just saved toggle", function()
      local lazy_config = require("lazy.core.config")
      local State = require("maintainer.state")
      State.get().dev_mode["eyeliner.nvim"] = true -- requested, but not yet active

      lazy_config.plugins["eyeliner.nvim"].dir = lazy_root .. "/eyeliner.nvim"
      Plugins.refresh({ fetch_remote = false })
      local plugin = Plugins.get("eyeliner.nvim")
      assert.is_false(plugin.dev_mode)
      assert.is_true(plugin.requested_dev_mode)

      lazy_config.plugins["eyeliner.nvim"].dir = dev_root .. "/eyeliner.nvim"
      Plugins.refresh({ fetch_remote = false })
      plugin = Plugins.get("eyeliner.nvim")
      assert.is_true(plugin.dev_mode)
      assert.is_true(plugin.requested_dev_mode)
    end)
  end)

  describe("get", function()
    it("should return a specific plugin", function()
      Plugins.refresh({ fetch_remote = false })
      local plugin = Plugins.get("eyeliner.nvim")
      assert.is_not_nil(plugin)
      assert.equals("eyeliner.nvim", plugin.name)
    end)

    it("should return nil for non-maintained plugin", function()
      Plugins.refresh({ fetch_remote = false })
      local plugin = Plugins.get("other-plugin")
      assert.is_nil(plugin)
    end)
  end)

  describe("count", function()
    it("should return correct count", function()
      Plugins.refresh({ fetch_remote = false })
      local count = Plugins.count()
      assert.equals(2, count) -- eyeliner and updater from mock
    end)
  end)
end)
