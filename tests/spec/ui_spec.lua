describe("maintainer.ui", function()
  local UI, State, Plugins
  local state_file = vim.fn.tempname() .. "_maintainer_ui_state.json"
  local original_confirm = vim.fn.confirm

  local function press(keys)
    vim.api.nvim_feedkeys(vim.keycode(keys), "mx", false)
  end

  local function line_of(pattern)
    local lines = vim.api.nvim_buf_get_lines(0, 0, -1, false)
    for i, line in ipairs(lines) do
      if line:find(pattern, 1, true) then
        return i
      end
    end
  end

  local function plugin_line(name)
    for line_num, plugin_name in pairs(UI._state().plugin_lines) do
      if plugin_name == name then
        return line_num
      end
    end
  end

  before_each(function()
    for _, mod in ipairs({
      "maintainer",
      "maintainer.config",
      "maintainer.state",
      "maintainer.plugins",
      "maintainer.ui",
    }) do
      package.loaded[mod] = nil
    end
    vim.fn.delete(state_file)
    pcall(vim.api.nvim_del_user_command, "Maintainer")

    require("maintainer").setup({
      github_username = "cosmicbuffalo",
      dev_dir = "/tmp/test-dev-plugins",
      state_file = state_file,
    })
    State = require("maintainer.state")
    Plugins = require("maintainer.plugins")
    Plugins.fetch_remote = function() end
    UI = require("maintainer.ui")
    UI.open()
  end)

  after_each(function()
    vim.fn.confirm = original_confirm
    UI.close()
    vim.fn.delete(state_file)
  end)

  local function open_detail(name)
    vim.api.nvim_win_set_cursor(0, { plugin_line(name), 0 })
    press("<CR>")
    assert.equals("detail", UI._state().view)
    assert.equals(name, UI._state().selected_plugin)
  end

  it("toggles dev mode for the plugin shown in the detail view", function()
    local other_line = plugin_line("eyeliner.nvim")
    open_detail("updater.nvim")

    -- Put the cursor on the line that held a different plugin in the list view
    vim.api.nvim_win_set_cursor(0, { other_line, 0 })
    press("D")

    local dev_mode = State.get().dev_mode
    assert.is_true(dev_mode["updater.nvim"])
    assert.is_nil(dev_mode["eyeliner.nvim"])
  end)

  it("does not switch plugins when <CR> is pressed in the detail view", function()
    local other_line = plugin_line("eyeliner.nvim")
    open_detail("updater.nvim")
    vim.api.nvim_win_set_cursor(0, { other_line, 0 })
    press("<CR>")
    assert.equals("updater.nvim", UI._state().selected_plugin)
  end)

  it("checks off and deletes the todo under the cursor", function()
    State.add_todo("updater.nvim", "first todo")
    State.add_todo("updater.nvim", "second todo")
    open_detail("updater.nvim")

    vim.api.nvim_win_set_cursor(0, { line_of("[ ] second todo"), 0 })
    press("x")
    local todos = State.get_todos("updater.nvim")
    assert.is_false(todos[1].done)
    assert.is_true(todos[2].done)
    assert.is_not_nil(line_of("[x] second todo"))

    press("x")
    assert.is_false(State.get_todos("updater.nvim")[2].done)

    -- Declining the confirmation keeps the todo
    vim.fn.confirm = function()
      return 2
    end
    vim.api.nvim_win_set_cursor(0, { line_of("first todo"), 0 })
    press("d")
    assert.equals(2, #State.get_todos("updater.nvim"))

    vim.fn.confirm = function()
      return 1
    end
    press("d")
    todos = State.get_todos("updater.nvim")
    assert.equals(1, #todos)
    assert.equals("second todo", todos[1].text)
    assert.is_nil(line_of("first todo"))
  end)

  it("ignores x and d away from todo lines", function()
    State.add_todo("updater.nvim", "only todo")
    open_detail("updater.nvim")
    vim.fn.confirm = function()
      error("should not ask")
    end
    vim.api.nvim_win_set_cursor(0, { 1, 0 })
    press("x")
    press("d")
    local todos = State.get_todos("updater.nvim")
    assert.equals(1, #todos)
    assert.is_false(todos[1].done)
  end)
end)
