local M = {}

---Run a git command in a directory
---@param dir string
---@param args string[]
---@param callback fun(err: string|nil, result: string[]|nil)
function M.run_async(dir, args, callback)
  local cmd = { "git", "-C", dir }
  vim.list_extend(cmd, args)

  vim.system(cmd, { text = true }, function(obj)
    vim.schedule(function()
      if obj.code ~= 0 then
        callback(obj.stderr or "git command failed", nil)
      else
        local lines = vim.split(obj.stdout or "", "\n", { trimempty = true })
        callback(nil, lines)
      end
    end)
  end)
end

---Run a git command synchronously
---@param dir string
---@param args string[]
---@return string[]|nil result
---@return string|nil error
function M.run(dir, args)
  local cmd = { "git", "-C", dir }
  vim.list_extend(cmd, args)

  local obj = vim.system(cmd, { text = true }):wait()
  if obj.code ~= 0 then
    return nil, obj.stderr or "git command failed"
  end

  local lines = vim.split(obj.stdout or "", "\n", { trimempty = true })
  return lines, nil
end

---Get current branch
---@param dir string
---@return string|nil
function M.get_branch(dir)
  local result = M.run(dir, { "branch", "--show-current" })
  return result and result[1] or nil
end

---Get current commit SHA (short)
---@param dir string
---@return string|nil
function M.get_commit(dir)
  local result = M.run(dir, { "rev-parse", "--short", "HEAD" })
  return result and result[1] or nil
end

---Get latest tag
---@param dir string
---@return string|nil
function M.get_latest_tag(dir)
  local result = M.run(dir, { "describe", "--tags", "--abbrev=0" })
  return result and result[1] or nil
end

---Get remote URL
---@param dir string
---@return string|nil
function M.get_remote_url(dir)
  local result = M.run(dir, { "remote", "get-url", "origin" })
  return result and result[1] or nil
end

---Check if directory is a git repo
---@param dir string
---@return boolean
function M.is_repo(dir)
  return vim.fn.isdirectory(dir .. "/.git") == 1
end

---Get list of tags with dates
---@param dir string
---@param limit? number
---@return table[] tags
function M.get_tags(dir, limit)
  limit = limit or 10
  local result = M.run(dir, {
    "for-each-ref",
    "--sort=-creatordate",
    "--format=%(refname:short)|%(creatordate:short)|%(subject)",
    "--count=" .. limit,
    "refs/tags",
  })

  if not result then
    return {}
  end

  local tags = {}
  for _, line in ipairs(result) do
    local name, date, subject = line:match("([^|]+)|([^|]*)|?(.*)")
    if name then
      table.insert(tags, {
        name = name,
        date = date or "",
        subject = subject or "",
      })
    end
  end

  return tags
end

---Check if local is behind remote
---@param dir string
---@param callback fun(behind: boolean, ahead: number, behind_count: number)
function M.check_remote_status(dir, callback)
  -- First fetch
  M.run_async(dir, { "fetch", "--quiet" }, function(err)
    if err then
      callback(false, 0, 0)
      return
    end

    -- Then check rev-list
    M.run_async(dir, { "rev-list", "--left-right", "--count", "HEAD...@{upstream}" }, function(err2, result)
      if err2 or not result or not result[1] then
        callback(false, 0, 0)
        return
      end

      local ahead, behind = result[1]:match("(%d+)%s+(%d+)")
      ahead = tonumber(ahead) or 0
      behind = tonumber(behind) or 0

      callback(behind > 0, ahead, behind)
    end)
  end)
end

---Check if the repo has a remote configured
---@param dir string
---@return boolean
function M.has_remote(dir)
  local result = M.run(dir, { "remote" })
  return result ~= nil and #result > 0
end

---Stage all changes and commit
---@param dir string
---@param message string
---@return boolean success
---@return string|nil error
function M.add_and_commit(dir, message)
  local _, add_err = M.run(dir, { "add", "-A" })
  if add_err then
    return false, add_err
  end

  -- Check if there's anything to commit
  local status = M.run(dir, { "status", "--porcelain" })
  if not status or #status == 0 then
    return true, nil -- Nothing to commit, that's fine
  end

  local _, commit_err = M.run(dir, { "commit", "-m", message })
  if commit_err then
    return false, commit_err
  end

  return true, nil
end

---Push to remote asynchronously
---@param dir string
---@param callback? fun(err: string|nil)
function M.push_async(dir, callback)
  M.run_async(dir, { "push" }, function(err)
    if callback then
      callback(err)
    end
  end)
end

---Pull from remote asynchronously
---@param dir string
---@param callback? fun(err: string|nil)
function M.pull_async(dir, callback)
  M.run_async(dir, { "pull", "--rebase" }, function(err)
    if callback then
      callback(err)
    end
  end)
end

---Initialize a git repo in the given directory
---@param dir string
---@return boolean success
---@return string|nil error
function M.init(dir)
  local _, err = M.run(dir, { "init" })
  if err then
    return false, err
  end
  return true, nil
end

---Get uncommitted changes count
---@param dir string
---@return number
function M.get_dirty_count(dir)
  local result = M.run(dir, { "status", "--porcelain" })
  return result and #result or 0
end

return M
