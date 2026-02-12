local Backend = require("maintainer.backend")

describe("maintainer.backend", function()
  local test_backend_path = "/tmp/maintainer_test_backend"

  before_each(function()
    -- Clean up test directory
    vim.fn.delete(test_backend_path, "rf")

    -- Reset modules
    package.loaded["maintainer.backend"] = nil
    package.loaded["maintainer.config"] = nil
    Backend = require("maintainer.backend")

    local Config = require("maintainer.config")
    Config.setup({
      github_username = "testuser",
      dev_dir = "/tmp/dev",
      backend_path = test_backend_path,
      sync_backend = false,
    })
  end)

  after_each(function()
    vim.fn.delete(test_backend_path, "rf")
  end)

  describe("setup", function()
    it("should create the backend directory", function()
      Backend.setup(test_backend_path, false)
      assert.equals(1, vim.fn.isdirectory(test_backend_path))
    end)

    it("should initialize a git repo", function()
      Backend.setup(test_backend_path, false)
      assert.is_true(Backend.is_repo())
    end)

    it("should disable sync when no remote is configured", function()
      Backend.setup(test_backend_path, true)
      -- Sync validation is deferred via vim.schedule; flush the scheduler
      vim.wait(100, function() return not Backend.is_sync_enabled() end)
      assert.is_false(Backend.is_sync_enabled())
    end)
  end)

  describe("ensure_plugin_dir", function()
    it("should create plugin subdirectory", function()
      Backend.setup(test_backend_path, false)
      Backend.ensure_plugin_dir("test-plugin")
      assert.equals(1, vim.fn.isdirectory(test_backend_path .. "/test-plugin"))
    end)
  end)

  describe("read_todos / write_todos", function()
    it("should return empty table when no file exists", function()
      Backend.setup(test_backend_path, false)
      local todos = Backend.read_todos("nonexistent-plugin")
      assert.same({}, todos)
    end)

    it("should write and read todos", function()
      Backend.setup(test_backend_path, false)
      local todos_map = {
        ["todo_1"] = {
          text = "Fix the bug",
          done = false,
          created_at = 1234567890,
        },
        ["todo_2"] = {
          text = "Add feature",
          done = true,
          created_at = 1234567891,
        },
      }

      Backend.write_todos("test-plugin", todos_map)
      local result = Backend.read_todos("test-plugin")

      assert.equals("Fix the bug", result["todo_1"].text)
      assert.is_false(result["todo_1"].done)
      assert.equals("Add feature", result["todo_2"].text)
      assert.is_true(result["todo_2"].done)
    end)
  end)

  describe("read_activity / write_activity", function()
    it("should return empty table when no file exists", function()
      Backend.setup(test_backend_path, false)
      local activities = Backend.read_activity("nonexistent-plugin")
      assert.same({}, activities)
    end)

    it("should write and read activity array", function()
      Backend.setup(test_backend_path, false)
      local activities = {
        {
          type = "session_start",
          description = "Started working on test-plugin",
          branch = "main",
          timestamp = 1234567890,
        },
        {
          type = "branch",
          description = "Switched to branch feature/x",
          branch = "feature/x",
          timestamp = 1234567891,
        },
      }

      Backend.write_activity("test-plugin", activities)
      local result = Backend.read_activity("test-plugin")

      assert.equals(2, #result)
      assert.equals("session_start", result[1].type)
      assert.equals("Started working on test-plugin", result[1].description)
      assert.equals("main", result[1].branch)
      assert.equals("branch", result[2].type)
      assert.equals("Switched to branch feature/x", result[2].description)
    end)

    it("should migrate old single-object format to array", function()
      Backend.setup(test_backend_path, false)
      -- Write old format manually
      Backend.ensure_plugin_dir("legacy-plugin")
      local path = test_backend_path .. "/legacy-plugin/activity.json"
      local file = io.open(path, "w")
      file:write(vim.json.encode({
        description = "Old activity",
        branch = "main",
        timestamp = 1234567890,
      }))
      file:close()

      local result = Backend.read_activity("legacy-plugin")
      assert.equals(1, #result)
      assert.equals("Old activity", result[1].description)
    end)
  end)

  describe("commit_and_sync", function()
    it("should commit changes to the backend repo", function()
      Backend.setup(test_backend_path, false)
      Backend.write_todos("test-plugin", {
        ["todo_1"] = { text = "Test", done = false, created_at = 123 },
      })
      Backend.commit_and_sync("test commit")
      Backend.flush()

      -- Verify commit was made
      local Git = require("maintainer.git")
      local result = Git.run(test_backend_path, { "log", "--oneline", "-1" })
      assert.is_not_nil(result)
      assert.is_true(result[1]:match("test commit") ~= nil)
    end)
  end)

  describe("multiple plugins", function()
    it("should store todos in separate directories", function()
      Backend.setup(test_backend_path, false)

      Backend.write_todos("plugin-a", {
        ["a1"] = { text = "Todo A", done = false, created_at = 100 },
      })
      Backend.write_todos("plugin-b", {
        ["b1"] = { text = "Todo B", done = true, created_at = 200 },
      })

      local todos_a = Backend.read_todos("plugin-a")
      local todos_b = Backend.read_todos("plugin-b")

      assert.equals("Todo A", todos_a["a1"].text)
      assert.equals("Todo B", todos_b["b1"].text)

      -- Verify directories are separate
      assert.equals(1, vim.fn.isdirectory(test_backend_path .. "/plugin-a"))
      assert.equals(1, vim.fn.isdirectory(test_backend_path .. "/plugin-b"))
    end)
  end)

  describe("has_remote / is_repo", function()
    it("should report no remote for a fresh repo", function()
      Backend.setup(test_backend_path, false)
      assert.is_false(Backend.has_remote())
    end)

    it("should report is_repo correctly", function()
      Backend.setup(test_backend_path, false)
      assert.is_true(Backend.is_repo())
    end)
  end)
end)
