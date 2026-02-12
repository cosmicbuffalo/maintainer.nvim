local Config = require("maintainer.config")

describe("maintainer.config", function()
  before_each(function()
    -- Reset config state between tests
    package.loaded["maintainer.config"] = nil
    Config = require("maintainer.config")
  end)

  describe("setup", function()
    it("should require github_username", function()
      local config, err = Config.setup({})
      assert.is_nil(config)
      assert.is_not_nil(err)
      assert.matches("github_username", err)
    end)

    it("should accept valid config", function()
      local config, err = Config.setup({
        github_username = "testuser",
        dev_dir = "/tmp/dev",
      })
      assert.is_nil(err)
      assert.is_not_nil(config)
      assert.equals("testuser", config.github_username)
    end)

    it("should merge with defaults", function()
      local config, err = Config.setup({
        github_username = "testuser",
        dev_dir = "/tmp/dev",
      })
      assert.is_nil(err)
      assert.is_not_nil(config.keymap)
      assert.equals("q", config.keymap.close)
    end)

    it("should expand dev_dir path", function()
      local config, err = Config.setup({
        github_username = "testuser",
        dev_dir = "~/plugins",
      })
      assert.is_nil(err)
      assert.not_matches("~", config.dev_dir)
    end)

    it("should have default backend_path", function()
      local config, err = Config.setup({
        github_username = "testuser",
        dev_dir = "/tmp/dev",
      })
      assert.is_nil(err)
      assert.is_not_nil(config.backend_path)
      assert.is_truthy(config.backend_path:match("maintainer"))
    end)

    it("should default sync_backend to false", function()
      local config, err = Config.setup({
        github_username = "testuser",
        dev_dir = "/tmp/dev",
      })
      assert.is_nil(err)
      assert.is_false(config.sync_backend)
    end)

    it("should expand backend_path", function()
      local config, err = Config.setup({
        github_username = "testuser",
        dev_dir = "/tmp/dev",
        backend_path = "~/maintainer_state",
      })
      assert.is_nil(err)
      assert.not_matches("~", config.backend_path)
    end)
  end)

  describe("get", function()
    it("should return nil before setup", function()
      assert.is_nil(Config.get())
    end)

    it("should return config after setup", function()
      Config.setup({
        github_username = "testuser",
        dev_dir = "/tmp/dev",
      })
      local config = Config.get()
      assert.is_not_nil(config)
      assert.equals("testuser", config.github_username)
    end)
  end)

  describe("defaults", function()
    it("should return a copy of defaults", function()
      local defaults1 = Config.defaults()
      local defaults2 = Config.defaults()
      assert.is_not.equals(defaults1, defaults2)
    end)
  end)
end)
