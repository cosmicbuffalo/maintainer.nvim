local M = {}

---@class MaintainerState
---@field dev_mode table<string, boolean> Plugin name -> dev mode enabled
---@field todos table<string, MaintainerTodo[]> Plugin name -> todo items
---@field last_activity table<string, MaintainerActivity> Plugin name -> last activity

---@class MaintainerTodo
---@field id string Unique ID
---@field text string Todo text
---@field done boolean Completion status
---@field created_at number Timestamp

---@class MaintainerActivity
---@field description string What was being worked on
---@field branch string Git branch
---@field timestamp number When this was recorded

---@type MaintainerState
local state = {
  dev_mode = {},
  todos = {},
  last_activity = {},
}

local state_loaded = false

---Get the state file path
---@return string
local function get_state_file()
  local Config = require("maintainer.config")
  local config = Config.get()
  if config then
    return config.state_file
  end
  return vim.fn.stdpath("data") .. "/maintainer_state.json"
end

---Load state from disk
function M.load()
  if state_loaded then
    return
  end

  local path = get_state_file()
  local file = io.open(path, "r")
  if not file then
    state_loaded = true
    return
  end

  local content = file:read("*a")
  file:close()

  if content and content ~= "" then
    local ok, decoded = pcall(vim.json.decode, content)
    if ok and decoded then
      state = vim.tbl_deep_extend("force", state, decoded)
    end
  end

  state_loaded = true
end

---Save state to disk
function M.save()
  local path = get_state_file()
  local encoded = vim.json.encode(state)

  local file = io.open(path, "w")
  if not file then
    vim.notify("[maintainer.nvim]: Failed to save state", vim.log.levels.ERROR)
    return
  end

  file:write(encoded)
  file:close()
end

---Get current state
---@return MaintainerState
function M.get()
  if not state_loaded then
    M.load()
  end
  return state
end

---Check if a plugin is in dev mode
---@param plugin_name string
---@return boolean
function M.is_dev_mode(plugin_name)
  return state.dev_mode[plugin_name] == true
end

---Set dev mode for a plugin
---@param plugin_name string
---@param enabled boolean
function M.set_dev_mode(plugin_name, enabled)
  state.dev_mode[plugin_name] = enabled
  M.save()
end

---Add a todo item for a plugin
---@param plugin_name string
---@param text string
---@return MaintainerTodo
function M.add_todo(plugin_name, text)
  state.todos[plugin_name] = state.todos[plugin_name] or {}

  local todo = {
    id = tostring(os.time()) .. "_" .. math.random(1000, 9999),
    text = text,
    done = false,
    created_at = os.time(),
  }

  table.insert(state.todos[plugin_name], todo)
  M.save()
  return todo
end

---Toggle a todo item
---@param plugin_name string
---@param todo_id string
function M.toggle_todo(plugin_name, todo_id)
  local todos = state.todos[plugin_name] or {}
  for _, todo in ipairs(todos) do
    if todo.id == todo_id then
      todo.done = not todo.done
      M.save()
      return
    end
  end
end

---Remove a todo item
---@param plugin_name string
---@param todo_id string
function M.remove_todo(plugin_name, todo_id)
  local todos = state.todos[plugin_name] or {}
  for i, todo in ipairs(todos) do
    if todo.id == todo_id then
      table.remove(todos, i)
      M.save()
      return
    end
  end
end

---Get todos for a plugin
---@param plugin_name string
---@return MaintainerTodo[]
function M.get_todos(plugin_name)
  return state.todos[plugin_name] or {}
end

---Record last activity for a plugin
---@param plugin_name string
---@param description string
---@param branch? string
function M.record_activity(plugin_name, description, branch)
  state.last_activity[plugin_name] = {
    description = description,
    branch = branch or "unknown",
    timestamp = os.time(),
  }
  M.save()
end

---Get last activity for a plugin
---@param plugin_name string
---@return MaintainerActivity|nil
function M.get_activity(plugin_name)
  return state.last_activity[plugin_name]
end

return M
