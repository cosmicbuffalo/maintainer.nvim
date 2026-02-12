local M = {}

local Git = require("maintainer.git")

---@type string
local backend_path = ""

---@type boolean
local sync_enabled = false

---@type any|nil Timer handle for debounced push
local push_timer = nil

---@type boolean Whether a push is currently in flight
local push_in_flight = false

local PUSH_DEBOUNCE_MS = 5000 -- 5 seconds

---Setup the backend
---@param path string Backend directory path
---@param sync boolean Whether to sync with remote
function M.setup(path, sync)
  backend_path = path
  sync_enabled = sync

  -- Ensure backend directory exists
  vim.fn.mkdir(path, "p")

  -- Initialize git repo if not already one (must be synchronous so
  -- subsequent reads/writes work immediately)
  if not Git.is_repo(path) then
    local ok, err = Git.init(path)
    if not ok then
      vim.notify("[maintainer.nvim]: Failed to init backend repo: " .. (err or "unknown error"), vim.log.levels.ERROR)
      return
    end
  end

  -- Defer sync validation and pull to avoid blocking startup
  if sync_enabled then
    vim.schedule(function()
      if not Git.has_remote(path) then
        vim.notify(
          "[maintainer.nvim]: sync_backend is enabled but no git remote configured in " .. path,
          vim.log.levels.ERROR
        )
        sync_enabled = false
        return
      end

      Git.pull_async(path)
    end)
  end
end

---Encode a value as pretty-printed JSON with 2-space indent
---@param value any
---@return string
local function json_pretty(value)
  local encoded = vim.json.encode(value)
  -- Use vim.fn.json_decode/json_encode roundtrip won't help;
  -- instead, shell out to a simple Lua-based formatter
  local ok, decoded = pcall(vim.json.decode, encoded)
  if not ok then
    return encoded
  end
  -- vim.inspect with a JSON-compatible output isn't ideal;
  -- use a simple recursive approach
  local parts = {}
  local function emit(v, indent)
    local prefix = string.rep("  ", indent)
    local t = type(v)
    if t == "table" then
      if vim.islist(v) then
        if #v == 0 then
          table.insert(parts, "[]")
        else
          table.insert(parts, "[\n")
          for i, item in ipairs(v) do
            table.insert(parts, prefix .. "  ")
            emit(item, indent + 1)
            if i < #v then
              table.insert(parts, ",")
            end
            table.insert(parts, "\n")
          end
          table.insert(parts, prefix .. "]")
        end
      else
        local keys = vim.tbl_keys(v)
        table.sort(keys)
        if #keys == 0 then
          table.insert(parts, "{}")
        else
          table.insert(parts, "{\n")
          for i, k in ipairs(keys) do
            table.insert(parts, prefix .. "  " .. vim.json.encode(k) .. ": ")
            emit(v[k], indent + 1)
            if i < #keys then
              table.insert(parts, ",")
            end
            table.insert(parts, "\n")
          end
          table.insert(parts, prefix .. "}")
        end
      end
    else
      table.insert(parts, vim.json.encode(v))
    end
  end
  emit(decoded, 0)
  return table.concat(parts)
end

---Ensure a plugin subdirectory exists
---@param plugin_name string
function M.ensure_plugin_dir(plugin_name)
  local dir = backend_path .. "/" .. plugin_name
  vim.fn.mkdir(dir, "p")
end

---Read todos for a plugin from the backend
---@param plugin_name string
---@return table<string, MaintainerTodo> Map of id -> todo object
function M.read_todos(plugin_name)
  local path = backend_path .. "/" .. plugin_name .. "/todos.json"
  local file = io.open(path, "r")
  if not file then
    return {}
  end

  local content = file:read("*a")
  file:close()

  if not content or content == "" then
    return {}
  end

  local ok, decoded = pcall(vim.json.decode, content)
  if not ok or not decoded then
    return {}
  end

  return decoded
end

---Write todos for a plugin to the backend
---@param plugin_name string
---@param todos_map table<string, table> Map of id -> todo object
function M.write_todos(plugin_name, todos_map)
  M.ensure_plugin_dir(plugin_name)
  local path = backend_path .. "/" .. plugin_name .. "/todos.json"
  local encoded = json_pretty(todos_map)

  local file = io.open(path, "w")
  if not file then
    vim.notify("[maintainer.nvim]: Failed to write todos for " .. plugin_name, vim.log.levels.ERROR)
    return
  end

  file:write(encoded)
  file:close()
end

---Read activity log for a plugin from the backend
---@param plugin_name string
---@return MaintainerActivity[]
function M.read_activity(plugin_name)
  local path = backend_path .. "/" .. plugin_name .. "/activity.json"
  local file = io.open(path, "r")
  if not file then
    return {}
  end

  local content = file:read("*a")
  file:close()

  if not content or content == "" then
    return {}
  end

  local ok, decoded = pcall(vim.json.decode, content)
  if not ok or not decoded then
    return {}
  end

  -- Migrate from old single-object format to array
  if not vim.islist(decoded) then
    return { decoded }
  end

  return decoded
end

---Write activity log for a plugin to the backend
---@param plugin_name string
---@param activities MaintainerActivity[]
function M.write_activity(plugin_name, activities)
  M.ensure_plugin_dir(plugin_name)
  local path = backend_path .. "/" .. plugin_name .. "/activity.json"
  local encoded = json_pretty(activities)

  local file = io.open(path, "w")
  if not file then
    vim.notify("[maintainer.nvim]: Failed to write activity for " .. plugin_name, vim.log.levels.ERROR)
    return
  end

  file:write(encoded)
  file:close()
end

---Actually perform the push, serializing concurrent attempts
local function do_push()
  if push_in_flight then
    -- A push is already running; schedule another after it completes
    -- (the timer will re-fire since we don't clear it here)
    return
  end

  push_in_flight = true
  Git.push_async(backend_path, function(push_err)
    push_in_flight = false
    if push_err then
      -- Retry once after pulling to resolve remote divergence
      Git.pull_async(backend_path, function(pull_err)
        if not pull_err then
          Git.push_async(backend_path, function(retry_err)
            if retry_err then
              vim.notify("[maintainer.nvim]: Failed to push backend: " .. retry_err, vim.log.levels.WARN)
            end
          end)
        else
          vim.notify("[maintainer.nvim]: Failed to push backend: " .. push_err, vim.log.levels.WARN)
        end
      end)
    end
  end)
end

---@type any|nil Timer handle for debounced commit
local commit_timer = nil

local COMMIT_DEBOUNCE_MS = 30000 -- 30 seconds

---@type string|nil Last commit message (used by debounced commit)
local pending_commit_message = nil

---Actually perform the commit (called after debounce)
local function do_commit()
  local message = pending_commit_message or "Update state"
  pending_commit_message = nil

  local ok, err = Git.add_and_commit(backend_path, message)
  if not ok then
    vim.notify("[maintainer.nvim]: Failed to commit backend: " .. (err or "unknown error"), vim.log.levels.WARN)
    return
  end

  if sync_enabled then
    if push_timer then
      push_timer:stop()
      push_timer:close()
    end
    push_timer = vim.uv.new_timer()
    push_timer:start(PUSH_DEBOUNCE_MS, 0, vim.schedule_wrap(function()
      push_timer = nil
      do_push()
    end))
  end
end

---Stage all changes, commit, and optionally push (commit is debounced)
---@param message string Commit message
function M.commit_and_sync(message)
  pending_commit_message = message

  -- Debounce commit: batch rapid-fire writes into a single commit
  if commit_timer then
    commit_timer:stop()
    commit_timer:close()
  end
  commit_timer = vim.uv.new_timer()
  commit_timer:start(COMMIT_DEBOUNCE_MS, 0, vim.schedule_wrap(function()
    commit_timer = nil
    do_commit()
  end))
end

---Pull latest changes from remote
---@param callback? fun() Called when pull completes (or immediately if sync disabled)
function M.pull(callback)
  if not sync_enabled then
    if callback then
      callback()
    end
    return
  end

  Git.pull_async(backend_path, function(err)
    if err then
      vim.notify("[maintainer.nvim]: Failed to pull backend: " .. err, vim.log.levels.WARN)
    end
    if callback then
      callback()
    end
  end)
end

---Check if the backend repo has a remote configured
---@return boolean
function M.has_remote()
  return Git.has_remote(backend_path)
end

---Check if the backend path is a git repo
---@return boolean
function M.is_repo()
  return Git.is_repo(backend_path)
end

---Get the backend path
---@return string
function M.get_path()
  return backend_path
end

---Check if sync is enabled
---@return boolean
function M.is_sync_enabled()
  return sync_enabled
end

---Flush any pending debounced commit immediately (for testing)
function M.flush()
  if commit_timer then
    commit_timer:stop()
    commit_timer:close()
    commit_timer = nil
    do_commit()
  end
end

return M
