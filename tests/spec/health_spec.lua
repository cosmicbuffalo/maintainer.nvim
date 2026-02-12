describe("maintainer.health", function()
  before_each(function()
    package.loaded["maintainer.health"] = nil
    package.loaded["maintainer.config"] = nil

    -- Setup config so health check has something to validate
    local Config = require("maintainer.config")
    Config.setup({
      github_username = "testuser",
      dev_dir = "/tmp/dev",
      state_file = "/tmp/maintainer_test_health_state.json",
    })
  end)

  it("should load without errors", function()
    local Health = require("maintainer.health")
    assert.is_not_nil(Health)
    assert.is_not_nil(Health.check)
  end)

  it("should run check without errors", function()
    local Health = require("maintainer.health")
    -- health.check() outputs via vim.health API, just ensure it doesn't error
    assert.has_no.errors(function()
      Health.check()
    end)
  end)
end)
