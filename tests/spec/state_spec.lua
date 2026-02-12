local State = require("maintainer.state")

describe("maintainer.state", function()
  local test_state_file = "/tmp/maintainer_test_state.json"

  before_each(function()
    -- Reset state module
    package.loaded["maintainer.state"] = nil
    State = require("maintainer.state")

    -- Setup config with test state file
    package.loaded["maintainer.config"] = nil
    local Config = require("maintainer.config")
    Config.setup({
      github_username = "testuser",
      dev_dir = "/tmp/dev",
      state_file = test_state_file,
    })

    -- Clean up test state file
    os.remove(test_state_file)
  end)

  after_each(function()
    os.remove(test_state_file)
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

      State.toggle_todo("test-plugin", todo.id)
      local todos = State.get_todos("test-plugin")
      assert.is_true(todos[1].done)
    end)

    it("should remove todo items", function()
      local todo = State.add_todo("test-plugin", "Remove me")
      State.remove_todo("test-plugin", todo.id)

      local todos = State.get_todos("test-plugin")
      assert.equals(0, #todos)
    end)
  end)

  describe("activity", function()
    it("should record and retrieve activity", function()
      State.record_activity("test-plugin", "Working on feature X", "feature/x")

      local activity = State.get_activity("test-plugin")
      assert.is_not_nil(activity)
      assert.equals("Working on feature X", activity.description)
      assert.equals("feature/x", activity.branch)
    end)

    it("should return nil for unrecorded activity", function()
      assert.is_nil(State.get_activity("nonexistent-plugin"))
    end)
  end)

  describe("persistence", function()
    it("should save and load state", function()
      State.set_dev_mode("persist-test", true)
      State.add_todo("persist-test", "Persisted todo")
      State.save()

      -- Reset and reload
      package.loaded["maintainer.state"] = nil
      State = require("maintainer.state")
      State.load()

      assert.is_true(State.is_dev_mode("persist-test"))
      local todos = State.get_todos("persist-test")
      assert.equals(1, #todos)
      assert.equals("Persisted todo", todos[1].text)
    end)
  end)
end)
