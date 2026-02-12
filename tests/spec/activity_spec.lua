describe("maintainer.activity", function()
  local Activity
  local test_backend_path = "/tmp/maintainer_test_activity_backend"

  before_each(function()
    vim.fn.delete(test_backend_path, "rf")

    -- Reset modules
    package.loaded["maintainer.activity"] = nil
    package.loaded["maintainer.state"] = nil
    package.loaded["maintainer.backend"] = nil
    package.loaded["maintainer.config"] = nil
    package.loaded["maintainer.plugins"] = nil

    local Config = require("maintainer.config")
    Config.setup({
      github_username = "testuser",
      dev_dir = "/tmp/maintainer_test_dev",
      backend_path = test_backend_path,
      sync_backend = false,
    })

    local Backend = require("maintainer.backend")
    Backend.setup(test_backend_path, false)

    Activity = require("maintainer.activity")
  end)

  after_each(function()
    -- Clean up autocommands
    pcall(vim.api.nvim_del_augroup_by_name, "MaintainerActivity")
    vim.fn.delete(test_backend_path, "rf")
  end)

  describe("resolve_plugin", function()
    it("should return nil for non-plugin paths", function()
      local name, dir = Activity.resolve_plugin("/some/random/path/file.lua")
      assert.is_nil(name)
      assert.is_nil(dir)
    end)

    it("should return nil for empty paths", function()
      local name, dir = Activity.resolve_plugin("")
      assert.is_nil(name)
      assert.is_nil(dir)
    end)

    it("should return nil for nil paths", function()
      local name, dir = Activity.resolve_plugin(nil)
      assert.is_nil(name)
      assert.is_nil(dir)
    end)
  end)

  describe("setup", function()
    it("should create the MaintainerActivity augroup", function()
      Activity.setup()
      -- Verify the augroup exists by trying to get its ID
      local ok, id = pcall(vim.api.nvim_create_augroup, "MaintainerActivity", { clear = false })
      assert.is_true(ok)
      assert.is_number(id)
    end)
  end)

  describe("flush_pending_files", function()
    it("should do nothing when no pending files", function()
      Activity.flush_pending_files("test-plugin")
      local State = require("maintainer.state")
      local activities = State.get_activities("test-plugin")
      assert.equals(0, #activities)
    end)

    it("should record a file_edit activity when files are pending", function()
      local ps = Activity._get_plugin_state("test-plugin")
      ps.pending_files["init.lua"] = true
      ps.pending_files["config.lua"] = true

      -- We need a mock plugin for the branch lookup to work
      -- Since there's no real plugin, branch will be "unknown"
      Activity.flush_pending_files("test-plugin")

      local State = require("maintainer.state")
      local activities = State.get_activities("test-plugin")
      assert.equals(1, #activities)
      assert.equals("file_edit", activities[1].type)
      assert.truthy(activities[1].description:match("Edited 2 files"))

      -- Pending files should be cleared
      local count = 0
      for _ in pairs(ps.pending_files) do
        count = count + 1
      end
      assert.equals(0, count)
    end)
  end)

  describe("parse_iso8601", function()
    it("should parse a valid ISO 8601 timestamp", function()
      local ts = Activity._parse_iso8601("2026-02-12T14:30:00Z")
      assert.is_number(ts)
      -- Verify the components by converting back
      local t = os.date("*t", ts)
      assert.equals(2026, t.year)
      assert.equals(2, t.month)
      assert.equals(12, t.day)
      assert.equals(14, t.hour)
      assert.equals(30, t.min)
      assert.equals(0, t.sec)
    end)

    it("should return nil for empty string", function()
      assert.is_nil(Activity._parse_iso8601(""))
    end)

    it("should return nil for nil", function()
      assert.is_nil(Activity._parse_iso8601(nil))
    end)

    it("should return nil for invalid format", function()
      assert.is_nil(Activity._parse_iso8601("not-a-date"))
    end)

    it("should handle timestamps without trailing Z", function()
      local ts = Activity._parse_iso8601("2025-06-15T08:00:00+00:00")
      assert.is_number(ts)
      local t = os.date("*t", ts)
      assert.equals(2025, t.year)
      assert.equals(6, t.month)
      assert.equals(15, t.day)
    end)
  end)

  describe("check_branch_and_head", function()
    it("should record branch switch when branch changes", function()
      local State = require("maintainer.state")
      local Git = require("maintainer.git")

      -- Set up plugin state with a known branch
      local ps = Activity._get_plugin_state("test-plugin")
      ps.last_branch = "main"
      ps.last_head = "abc1234"

      -- Stub Git.run_async to return fake branch/commit
      local orig_run_async = Git.run_async
      Git.run_async = function(_, args, callback)
        if args[1] == "branch" then
          callback(nil, { "feature-branch" })
        elseif args[1] == "rev-parse" then
          callback(nil, { "abc1234" })
        end
      end

      Activity._check_branch_and_head("test-plugin", "/fake/dir")

      local activities = State.get_activities("test-plugin")
      assert.equals(1, #activities)
      assert.equals("branch", activities[1].type)
      assert.truthy(activities[1].description:match("feature%-branch"))
      assert.equals("feature-branch", ps.last_branch)

      -- Restore
      Git.run_async = orig_run_async
    end)

    it("should record commit when HEAD changes", function()
      local State = require("maintainer.state")
      local Git = require("maintainer.git")

      local ps = Activity._get_plugin_state("test-plugin2")
      ps.last_branch = "main"
      ps.last_head = "abc1234"

      local orig_run_async = Git.run_async
      Git.run_async = function(_, args, callback)
        if args[1] == "branch" then
          callback(nil, { "main" })
        elseif args[1] == "rev-parse" then
          callback(nil, { "def5678" })
        end
      end

      Activity._check_branch_and_head("test-plugin2", "/fake/dir")

      local activities = State.get_activities("test-plugin2")
      assert.equals(1, #activities)
      assert.equals("commit", activities[1].type)
      assert.truthy(activities[1].description:match("def5678"))
      assert.equals("def5678", ps.last_head)

      Git.run_async = orig_run_async
    end)

    it("should not record anything when nothing changes", function()
      local State = require("maintainer.state")
      local Git = require("maintainer.git")

      local ps = Activity._get_plugin_state("test-plugin3")
      ps.last_branch = "main"
      ps.last_head = "abc1234"

      local orig_run_async = Git.run_async
      Git.run_async = function(_, args, callback)
        if args[1] == "branch" then
          callback(nil, { "main" })
        elseif args[1] == "rev-parse" then
          callback(nil, { "abc1234" })
        end
      end

      Activity._check_branch_and_head("test-plugin3", "/fake/dir")

      local activities = State.get_activities("test-plugin3")
      assert.equals(0, #activities)

      Git.run_async = orig_run_async
    end)
  end)
end)
