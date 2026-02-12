local Plugins = require("maintainer.plugins")

describe("maintainer.plugins", function()
  before_each(function()
    -- Reset modules
    package.loaded["maintainer.plugins"] = nil
    package.loaded["maintainer.config"] = nil
    package.loaded["maintainer.state"] = nil

    -- Setup config
    local Config = require("maintainer.config")
    Config.setup({
      github_username = "cosmicbuffalo",
      dev_dir = "/tmp/test-dev-plugins",
      state_file = "/tmp/maintainer_test_state.json",
    })

    Plugins = require("maintainer.plugins")
  end)

  describe("get_maintained", function()
    it("should detect plugins by github username", function()
      local plugins = Plugins.get_maintained()

      -- Should find cosmicbuffalo's plugins from mock lazy config
      assert.is_not_nil(plugins["eyeliner.nvim"])
      assert.is_not_nil(plugins["updater.nvim"])

      -- Should not include other user's plugins
      assert.is_nil(plugins["other-plugin"])
    end)

    it("should include plugin metadata", function()
      local plugins = Plugins.get_maintained()
      local eyeliner = plugins["eyeliner.nvim"]

      assert.is_not_nil(eyeliner)
      assert.equals("eyeliner.nvim", eyeliner.name)
      assert.matches("github.com/cosmicbuffalo/eyeliner", eyeliner.url)
    end)
  end)

  describe("get", function()
    it("should return a specific plugin", function()
      local plugin = Plugins.get("eyeliner.nvim")
      assert.is_not_nil(plugin)
      assert.equals("eyeliner.nvim", plugin.name)
    end)

    it("should return nil for non-maintained plugin", function()
      local plugin = Plugins.get("other-plugin")
      assert.is_nil(plugin)
    end)
  end)

  describe("count", function()
    it("should return correct count", function()
      local count = Plugins.count()
      assert.equals(2, count) -- eyeliner and updater from mock
    end)
  end)
end)
