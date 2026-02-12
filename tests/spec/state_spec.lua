local State = require("maintainer.state")

describe("maintainer.state", function()
  local test_backend_path = "/tmp/maintainer_test_state_backend"
  local default_dev_mode_file = vim.fn.stdpath("data") .. "/maintainer_dev_mode.json"
  local fallback_dev_mode_file = "/tmp/maintainer_dev_mode.json"

  local function cleanup_dev_mode_files()
    os.remove(default_dev_mode_file)
    os.remove(fallback_dev_mode_file)
  end

  before_each(function()
    -- Clean up
    vim.fn.delete(test_backend_path, "rf")
    cleanup_dev_mode_files()

    -- Reset modules
    package.loaded["maintainer.state"] = nil
    package.loaded["maintainer.backend"] = nil
    package.loaded["maintainer.config"] = nil

    local Config = require("maintainer.config")
    Config.setup({
      github_username = "testuser",
      dev_dir = "/tmp/dev",
      backend_path = test_backend_path,
      sync_backend = false,
    })

    -- Initialize backend
    local Backend = require("maintainer.backend")
    Backend.setup(test_backend_path, false)

    State = require("maintainer.state")
  end)

  after_each(function()
    vim.fn.delete(test_backend_path, "rf")
    cleanup_dev_mode_files()
  end)

  describe("dev_mode", function()
    it("should default to false", function()
      assert.is_false(State.is_dev_mode("some-plugin"))
    end)

    it("should set and get dev mode", function()
      State.set_dev_mode("test-plugin", true)
      assert.is_true(State.is_dev_mode("test-plugin"))

      State.set_dev_mode("test-plugin", false)
      assert.is_false(State.is_dev_mode("test-plugin"))
    end)
  end)

  describe("todos", function()
    it("should add todo items", function()
      local todo = State.add_todo("test-plugin", "Fix the bug")
      assert.is_not_nil(todo)
      assert.equals("Fix the bug", todo.text)
      assert.is_false(todo.done)
    end)

    it("should get todos for a plugin", function()
      State.add_todo("test-plugin", "Todo 1")
      State.add_todo("test-plugin", "Todo 2")

      local todos = State.get_todos("test-plugin")
      assert.equals(2, #todos)
    end)

    it("should toggle todo completion", function()
      local todo = State.add_todo("test-plugin", "Toggle me")
      assert.is_false(todo.done)
      assert.is_nil(todo.completed_at)

      State.toggle_todo("test-plugin", todo.id)
      local todos = State.get_todos("test-plugin")
      assert.is_true(todos[#todos].done)
      assert.is_not_nil(todos[#todos].completed_at)

      -- Toggle back to incomplete
      State.toggle_todo("test-plugin", todo.id)
      todos = State.get_todos("test-plugin")
      assert.is_false(todos[#todos].done)
      assert.is_nil(todos[#todos].completed_at)
    end)

    it("should remove todo items", function()
      local todo = State.add_todo("test-plugin", "Remove me")
      State.remove_todo("test-plugin", todo.id)

      local todos = State.get_todos("test-plugin")
      assert.equals(0, #todos)
    end)

    it("should record todo actions in activity log", function()
      local todo = State.add_todo("test-plugin", "Track me")
      State.toggle_todo("test-plugin", todo.id) -- complete
      State.toggle_todo("test-plugin", todo.id) -- reopen
      State.remove_todo("test-plugin", todo.id)

      local activities = State.get_activities("test-plugin")
      assert.equals(4, #activities)
      assert.equals("todo_added", activities[1].type)
      assert.equals("Added TODO: Track me", activities[1].description)
      assert.equals("todo_completed", activities[2].type)
      assert.equals("Completed TODO: Track me", activities[2].description)
      assert.equals("todo_reopened", activities[3].type)
      assert.equals("Reopened TODO: Track me", activities[3].description)
      assert.equals("todo_removed", activities[4].type)
      assert.equals("Removed TODO: Track me", activities[4].description)
    end)
  end)

  describe("activity", function()
    it("should record and retrieve activities as a log", function()
      State.record_activity("test-plugin", "session_start", "Started working on test-plugin", "feature/x")
      State.record_activity("test-plugin", "branch", "Switched to branch feature/y", "feature/y")

      local activities = State.get_activities("test-plugin")
      assert.equals(2, #activities)
      assert.equals("session_start", activities[1].type)
      assert.equals("Started working on test-plugin", activities[1].description)
      assert.equals("feature/x", activities[1].branch)
      assert.equals("branch", activities[2].type)
      assert.equals("Switched to branch feature/y", activities[2].description)
    end)

    it("should return empty table for unrecorded activity", function()
      local activities = State.get_activities("nonexistent-plugin")
      assert.same({}, activities)
    end)

    it("should append activities, not replace", function()
      State.record_activity("test-plugin", "session_start", "Session 1", "main")
      State.record_activity("test-plugin", "file_edit", "Edited 2 files: a.lua, b.lua", "main")
      State.record_activity("test-plugin", "commit", "Created commit abc1234", "main")

      local activities = State.get_activities("test-plugin")
      assert.equals(3, #activities)
      assert.equals("session_start", activities[1].type)
      assert.equals("file_edit", activities[2].type)
      assert.equals("commit", activities[3].type)
    end)
  end)

  describe("persistence", function()
    it("should persist todos via backend", function()
      State.add_todo("persist-test", "Persisted todo")

      -- Reset state module (but keep backend)
      package.loaded["maintainer.state"] = nil
      State = require("maintainer.state")

      local todos = State.get_todos("persist-test")
      assert.equals(1, #todos)
      assert.equals("Persisted todo", todos[1].text)
    end)

    it("should persist dev mode locally", function()
      State.set_dev_mode("persist-test", true)

      -- Reset state module
      package.loaded["maintainer.state"] = nil
      State = require("maintainer.state")
      State.load()

      assert.is_true(State.is_dev_mode("persist-test"))
    end)
  end)
end)
