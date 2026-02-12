local M = {}

local Backend = require("maintainer.backend")

---@class MaintainerState
---@field dev_mode table<string, boolean> Plugin name -> dev mode enabled
---@field todos table<string, MaintainerTodo[]> Plugin name -> todo items (array)
---@field activities table<string, MaintainerActivity[]> Plugin name -> activity log

---@class MaintainerTodo
---@field id string Unique ID
---@field text string Todo text
---@field done boolean Completion status
---@field created_at number Timestamp
---@field completed_at number|nil Timestamp when completed (nil if not done)

---@class MaintainerActivity
---@field type string "branch"|"commit"|"file_edit"|"session_start"|"pr_opened"|"pr_merged"|"pr_closed"|"issue_opened"|"issue_closed"|"todo_added"|"todo_completed"|"todo_reopened"|"todo_removed"
---@field description string Human-readable description
---@field branch string Git branch at time of activity
---@field timestamp number Unix timestamp

---@type MaintainerState
local state = {
  dev_mode = {},
  todos = {},
  activities = {},
}

local state_loaded = false

---Get the local dev mode file path (machine-specific, not synced)
---@return string
local function get_dev_mode_file()
  local default_path = vim.fn.stdpath("data") .. "/maintainer_dev_mode.json"
  local fallback_path = "/tmp/maintainer_dev_mode.json"
  if vim.fn.filereadable(default_path) == 1 then
    return default_path
  end
  if vim.fn.filereadable(fallback_path) == 1 then
    return fallback_path
  end
  return default_path
end

---@param path string
---@return file*|nil
local function open_for_write(path)
  local dir = vim.fn.fnamemodify(path, ":h")
  if dir and dir ~= "" then
    vim.fn.mkdir(dir, "p")
  end
  return io.open(path, "w")
end

---Save dev mode state to local file
local function save_dev_mode()
  local path = vim.fn.stdpath("data") .. "/maintainer_dev_mode.json"
  local encoded = vim.json.encode(state.dev_mode)

  local file = open_for_write(path)
  if not file then
    path = "/tmp/maintainer_dev_mode.json"
    file = open_for_write(path)
  end
  if not file then
    vim.notify("[maintainer.nvim]: Failed to save dev mode state", vim.log.levels.ERROR)
    return
  end

  file:write(encoded)
  file:close()
end

---Load dev mode state from local file
local function load_dev_mode()
  local candidates = {
    vim.fn.stdpath("data") .. "/maintainer_dev_mode.json",
    "/tmp/maintainer_dev_mode.json",
  }

  for _, path in ipairs(candidates) do
    local file = io.open(path, "r")
    if file then
      local content = file:read("*a")
      file:close()

      if content and content ~= "" then
        local ok, decoded = pcall(vim.json.decode, content)
        if ok and decoded then
          state.dev_mode = decoded
          return
        end
      end
    end
  end
end

---Convert a todos map (id -> object) from backend to an array for internal use
---@param todos_map table<string, table>
---@return MaintainerTodo[]
local function todos_map_to_array(todos_map)
  local result = {}
  for id, todo in pairs(todos_map) do
    table.insert(result, {
      id = id,
      text = todo.text,
      done = todo.completed_at ~= nil,
      created_at = todo.created_at,
      completed_at = todo.completed_at,
    })
  end
  -- Sort by created_at for consistent ordering
  table.sort(result, function(a, b)
    return a.created_at < b.created_at
  end)
  return result
end

---Convert a todos array to a map (id -> object) for backend storage
---@param todos MaintainerTodo[]
---@return table<string, table>
local function todos_array_to_map(todos)
  local result = {}
  for _, todo in ipairs(todos) do
    result[todo.id] = {
      text = todo.text,
      created_at = todo.created_at,
      completed_at = todo.completed_at,
    }
  end
  return result
end

---Load state from backend and local files
function M.load()
  if state_loaded then
    return
  end

  -- Load dev mode from local file (machine-specific)
  load_dev_mode()

  state_loaded = true
end

---Load todos for a specific plugin from backend into cache
---@param plugin_name string
local function ensure_todos_loaded(plugin_name)
  if state.todos[plugin_name] then
    return
  end
  local todos_map = Backend.read_todos(plugin_name)
  state.todos[plugin_name] = todos_map_to_array(todos_map)
end

---Load activities for a specific plugin from backend into cache
---@param plugin_name string
local function ensure_activities_loaded(plugin_name)
  if state.activities[plugin_name] then
    return
  end
  state.activities[plugin_name] = Backend.read_activity(plugin_name)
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

---Set dev mode for a plugin (local only, not synced)
---@param plugin_name string
---@param enabled boolean
function M.set_dev_mode(plugin_name, enabled)
  state.dev_mode[plugin_name] = enabled
  save_dev_mode()
end

---@type fun(plugin_name: string, activity_type: string, description: string, branch?: string, timestamp?: number, do_commit?: boolean)
local append_activity

---Add a todo item for a plugin
---@param plugin_name string
---@param text string
---@return MaintainerTodo
function M.add_todo(plugin_name, text)
  ensure_todos_loaded(plugin_name)

  local todo = {
    id = string.format("%d_%d", vim.uv.hrtime(), math.random(1000, 9999)),
    text = text,
    done = false,
    created_at = os.time(),
    completed_at = nil,
  }

  table.insert(state.todos[plugin_name], todo)

  -- Write to backend and commit
  Backend.write_todos(plugin_name, todos_array_to_map(state.todos[plugin_name]))
  append_activity(plugin_name, "todo_added", "Added TODO: " .. text, "unknown", nil, false)
  Backend.commit_and_sync(plugin_name .. " - Add TODO: " .. text)

  return todo
end

---Toggle a todo item
---@param plugin_name string
---@param todo_id string
function M.toggle_todo(plugin_name, todo_id)
  ensure_todos_loaded(plugin_name)

  local todos = state.todos[plugin_name] or {}
  for _, todo in ipairs(todos) do
    if todo.id == todo_id then
      if todo.done then
        todo.done = false
        todo.completed_at = nil
        Backend.write_todos(plugin_name, todos_array_to_map(todos))
        append_activity(plugin_name, "todo_reopened", "Reopened TODO: " .. todo.text, "unknown", nil, false)
        Backend.commit_and_sync(plugin_name .. " - Reopened TODO: " .. todo.text)
      else
        todo.done = true
        todo.completed_at = os.time()
        Backend.write_todos(plugin_name, todos_array_to_map(todos))
        append_activity(plugin_name, "todo_completed", "Completed TODO: " .. todo.text, "unknown", nil, false)
        Backend.commit_and_sync(plugin_name .. " - Completed TODO: " .. todo.text)
      end
      return
    end
  end
end

---Remove a todo item
---@param plugin_name string
---@param todo_id string
function M.remove_todo(plugin_name, todo_id)
  ensure_todos_loaded(plugin_name)

  local todos = state.todos[plugin_name] or {}
  for i, todo in ipairs(todos) do
    if todo.id == todo_id then
      local text = todo.text
      table.remove(todos, i)

      Backend.write_todos(plugin_name, todos_array_to_map(todos))
      append_activity(plugin_name, "todo_removed", "Removed TODO: " .. text, "unknown", nil, false)
      Backend.commit_and_sync(plugin_name .. " - Remove TODO: " .. text)
      return
    end
  end
end

---Get todos for a plugin
---@param plugin_name string
---@return MaintainerTodo[]
function M.get_todos(plugin_name)
  ensure_todos_loaded(plugin_name)
  return state.todos[plugin_name] or {}
end

---Append an activity entry and persist it.
---@param plugin_name string
---@param activity_type string
---@param description string
---@param branch? string
---@param timestamp? number
---@param do_commit? boolean
append_activity = function(plugin_name, activity_type, description, branch, timestamp, do_commit)
  local Config = require("maintainer.config")
  local config = Config.get()
  local limit = config and config.activity_limit

  -- activity_limit = false means tracking is disabled
  if limit == false then
    return
  end

  ensure_activities_loaded(plugin_name)

  local activity = {
    type = activity_type,
    description = description,
    branch = branch or "unknown",
    timestamp = timestamp or os.time(),
  }

  table.insert(state.activities[plugin_name], activity)

  -- Trim to limit (0 = unlimited)
  if limit and limit > 0 then
    local activities = state.activities[plugin_name]
    while #activities > limit do
      table.remove(activities, 1)
    end
  end

  Backend.write_activity(plugin_name, state.activities[plugin_name])

  if do_commit then
    Backend.commit_and_sync(plugin_name .. " - " .. description)
  end
end

---Record an activity for a plugin (appends to log)
---@param plugin_name string
---@param activity_type string "branch"|"commit"|"file_edit"|"session_start"|"pr_opened"|"pr_merged"|"pr_closed"|"issue_opened"|"issue_closed"|"todo_added"|"todo_completed"|"todo_reopened"|"todo_removed"
---@param description string
---@param branch? string
---@param timestamp? number Unix timestamp (defaults to os.time())
function M.record_activity(plugin_name, activity_type, description, branch, timestamp)
  append_activity(plugin_name, activity_type, description, branch, timestamp, true)
end

---Get activity log for a plugin
---@param plugin_name string
---@return MaintainerActivity[]
function M.get_activities(plugin_name)
  ensure_activities_loaded(plugin_name)
  return state.activities[plugin_name] or {}
end

---Save state (compatibility - now a no-op since each mutation persists immediately)
function M.save()
  save_dev_mode()
end

---Expose the resolved dev mode file path
---@return string
function M.get_dev_mode_file()
  return get_dev_mode_file()
end

return M
