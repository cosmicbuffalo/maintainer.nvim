local M = {}

local Git = require("maintainer.git")
local State = require("maintainer.state")

local DEBOUNCE_MS = 15 * 60 * 1000 -- 15 minutes
local BRANCH_POLL_INTERVAL = 15 * 60 * 1000 -- 15 minutes
local BRANCH_POLL_INITIAL_DELAY = 10 * 1000 -- 10 seconds
local GITHUB_POLL_INTERVAL = 10 * 60 * 1000 -- 10 minutes
local GITHUB_POLL_INITIAL_DELAY = 30 * 1000 -- 30 seconds

---Per-plugin tracking state (in-memory only)
local SESSION_COOLDOWN = 3600 -- 1 hour in seconds

---@type table<string, { last_branch: string|nil, last_head: string|nil, pending_files: table<string, boolean>, debounce_timer: any|nil, active: boolean, last_session_start: number|nil, last_github_poll: number|nil, seen_github_events: table<string, boolean> }>
local plugin_state = {}

---Get or create per-plugin state
---@param plugin_name string
---@return table
local function get_plugin_state(plugin_name)
  if not plugin_state[plugin_name] then
    plugin_state[plugin_name] = {
      last_branch = nil,
      last_head = nil,
      pending_files = {},
      debounce_timer = nil,
      active = false,
      last_session_start = nil,
      last_github_poll = nil,
      seen_github_events = {},
    }
  end
  return plugin_state[plugin_name]
end

---Get the system's local-to-UTC offset in seconds
---@return number
local function get_utc_offset()
  local now = os.time()
  local utc = os.date("!*t", now)
  local local_t = os.date("*t", now)
  ---@diagnostic disable-next-line: param-type-mismatch
  return os.difftime(os.time(local_t), os.time(utc))
end

---Parse an ISO 8601 timestamp (e.g. "2026-02-12T14:30:00Z") to unix epoch
---Correctly handles UTC input by compensating for os.time's local-time assumption.
---If timezone_offset is configured, uses that instead of system timezone.
---@param str string
---@return number|nil
local function parse_iso8601(str)
  if not str or str == "" then
    return nil
  end
  local y, m, d, h, min, s = str:match("(%d+)-(%d+)-(%d+)T(%d+):(%d+):(%d+)")
  if not y then
    return nil
  end
  -- os.time interprets fields as local time, but input is UTC.
  -- Subtract the UTC offset to get the correct epoch value.
  local raw = os.time({ year = tonumber(y), month = tonumber(m), day = tonumber(d), hour = tonumber(h), min = tonumber(min), sec = tonumber(s) })
  local utc_offset = get_utc_offset()
  local epoch_utc = raw - utc_offset

  -- Apply user's configured timezone offset if set
  local Config = require("maintainer.config")
  local config = Config.get()
  if config and config.timezone_offset then
    return epoch_utc + (config.timezone_offset * 3600)
  end

  return epoch_utc
end

---Resolve a file path to a maintained plugin name, or nil.
---Does NOT trigger a plugin scan — if plugins haven't loaded yet, returns nil.
---@param filepath string
---@return string|nil plugin_name
---@return string|nil plugin_dir
function M.resolve_plugin(filepath)
  if not filepath or filepath == "" then
    return nil, nil
  end

  local Plugins = require("maintainer.plugins")

  -- Avoid triggering a full plugin scan on early BufEnter events;
  -- get_maintained_if_loaded returns nil if plugins haven't been scanned yet.
  local maintained = Plugins.get_maintained_if_loaded()
  if not maintained then
    return nil, nil
  end

  for name, plugin in pairs(maintained) do
    if plugin.dev_dir and vim.startswith(filepath, plugin.dev_dir .. "/") then
      return name, plugin.dev_dir
    end
    if plugin.lazy_dir and vim.startswith(filepath, plugin.lazy_dir .. "/") then
      return name, plugin.lazy_dir
    end
  end

  return nil, nil
end

---Check branch and HEAD for a single plugin, recording activities on change (async)
---@param plugin_name string
---@param dir string
local function check_branch_and_head(plugin_name, dir)
  local ps = get_plugin_state(plugin_name)

  Git.run_async(dir, { "branch", "--show-current" }, function(err, result)
    local branch = (not err and result and result[1]) and result[1] or nil
    if branch and ps.last_branch and branch ~= ps.last_branch then
      State.record_activity(plugin_name, "branch", "Switched to branch " .. branch, branch)
    end
    if branch then
      ps.last_branch = branch
    end

    Git.run_async(dir, { "rev-parse", "--short", "HEAD" }, function(err2, result2)
      local head = (not err2 and result2 and result2[1]) and result2[1] or nil
      if head and ps.last_head and head ~= ps.last_head then
        State.record_activity(plugin_name, "commit", "Created commit " .. head, branch or "unknown")
      end
      if head then
        ps.last_head = head
      end
    end)
  end)
end

---Poll branch and HEAD for all active plugins
local function poll_branch_and_head()
  local Plugins = require("maintainer.plugins")
  for name, ps in pairs(plugin_state) do
    if ps.active then
      local plugin = Plugins.get(name)
      if plugin then
        local dir = plugin.dev_dir or plugin.lazy_dir
        if dir then
          check_branch_and_head(name, dir)
        end
      end
    end
  end
end

---Poll GitHub for PR/issue events on all maintained plugins
local function poll_github_events()
  if vim.fn.executable("gh") ~= 1 then
    return
  end

  local Plugins = require("maintainer.plugins")
  local maintained = Plugins.get_maintained_if_loaded()
  if not maintained then
    return
  end

  -- Collect plugins with URLs
  local queue = {}
  for name, plugin in pairs(maintained) do
    if plugin.url and plugin.url ~= "" then
      local owner, repo = Plugins.parse_github_url(plugin.url)
      if owner and repo then
        table.insert(queue, { name = name, owner = owner, repo = repo })
      end
    end
  end

  -- Process plugins serially to avoid hammering the API
  local function process_next(index)
    if index > #queue then
      return
    end

    local item = queue[index]
    local ps = get_plugin_state(item.name)
    local cutoff = ps.last_github_poll or os.time()
    local repo_slug = item.owner .. "/" .. item.repo

    -- Helper: record a GitHub event only if not already seen
    local function record_event(event_key, activity_type, desc, ts)
      if ps.seen_github_events[event_key] then
        return
      end
      ps.seen_github_events[event_key] = true
      vim.schedule(function()
        State.record_activity(item.name, activity_type, desc, "unknown", ts)
      end)
    end

    -- Fetch PRs
    vim.system(
      { "gh", "pr", "list", "--repo", repo_slug, "--state", "all", "--json", "number,title,state,mergedAt,createdAt,closedAt", "--limit", "10" },
      { text = true },
      function(pr_result)
        if pr_result.code == 0 and pr_result.stdout then
          local ok, prs = pcall(vim.json.decode, pr_result.stdout)
          if ok and prs then
            for _, pr in ipairs(prs) do
              if pr.mergedAt and pr.mergedAt ~= "" then
                local ts = parse_iso8601(pr.mergedAt)
                if ts and ts > cutoff then
                  record_event("pr_merged_" .. pr.number, "pr_merged", "PR #" .. pr.number .. " merged: " .. pr.title, ts)
                end
              elseif pr.state == "CLOSED" and pr.closedAt and pr.closedAt ~= "" then
                local ts = parse_iso8601(pr.closedAt)
                if ts and ts > cutoff then
                  record_event("pr_closed_" .. pr.number, "pr_closed", "PR #" .. pr.number .. " closed: " .. pr.title, ts)
                end
              elseif pr.state == "OPEN" and pr.createdAt and pr.createdAt ~= "" then
                local ts = parse_iso8601(pr.createdAt)
                if ts and ts > cutoff then
                  record_event("pr_opened_" .. pr.number, "pr_opened", "PR #" .. pr.number .. " opened: " .. pr.title, ts)
                end
              end
            end
          end
        end

        -- Fetch issues
        vim.system(
          { "gh", "issue", "list", "--repo", repo_slug, "--state", "all", "--json", "number,title,state,createdAt,closedAt", "--limit", "10" },
          { text = true },
          function(issue_result)
            if issue_result.code == 0 and issue_result.stdout then
              local ok2, issues = pcall(vim.json.decode, issue_result.stdout)
              if ok2 and issues then
                for _, issue in ipairs(issues) do
                  if issue.state == "CLOSED" and issue.closedAt and issue.closedAt ~= "" then
                    local ts = parse_iso8601(issue.closedAt)
                    if ts and ts > cutoff then
                      record_event("issue_closed_" .. issue.number, "issue_closed", "Issue #" .. issue.number .. " closed: " .. issue.title, ts)
                    end
                  elseif issue.state == "OPEN" and issue.createdAt and issue.createdAt ~= "" then
                    local ts = parse_iso8601(issue.createdAt)
                    if ts and ts > cutoff then
                      record_event("issue_opened_" .. issue.number, "issue_opened", "Issue #" .. issue.number .. " opened: " .. issue.title, ts)
                    end
                  end
                end
              end
            end

            -- Update last poll time and move to next plugin
            ps.last_github_poll = os.time()
            process_next(index + 1)
          end
        )
      end
    )
  end

  process_next(1)
end

---Flush pending file edits for a plugin, recording a single file_edit activity
---@param plugin_name string
function M.flush_pending_files(plugin_name)
  local ps = plugin_state[plugin_name]
  if not ps then
    return
  end

  local files = {}
  for f, _ in pairs(ps.pending_files) do
    table.insert(files, f)
  end

  if #files == 0 then
    return
  end

  table.sort(files)
  local desc
  if #files == 1 then
    desc = "Edited 1 file: " .. files[1]
  else
    local shown = {}
    for i = 1, math.min(#files, 5) do
      table.insert(shown, files[i])
    end
    local summary = table.concat(shown, ", ")
    if #files > 5 then
      summary = summary .. " (+" .. (#files - 5) .. " more)"
    end
    desc = "Edited " .. #files .. " files: " .. summary
  end

  local dir = nil
  local Plugins = require("maintainer.plugins")
  local plugin = Plugins.get(plugin_name)
  if plugin then
    dir = plugin.dev_dir or plugin.lazy_dir
  end

  ps.pending_files = {}
  if ps.debounce_timer then
    ps.debounce_timer:stop()
    ps.debounce_timer:close()
    ps.debounce_timer = nil
  end

  if dir then
    Git.run_async(dir, { "branch", "--show-current" }, function(err, result)
      local branch = (not err and result and result[1]) and result[1] or "unknown"
      State.record_activity(plugin_name, "file_edit", desc, branch)
    end)
  else
    State.record_activity(plugin_name, "file_edit", desc, "unknown")
  end
end

---Handle BufEnter event
---@param buf number
local function on_buf_enter(buf)
  local filepath = vim.api.nvim_buf_get_name(buf)
  local plugin_name, dir = M.resolve_plugin(filepath)
  if not plugin_name or not dir then
    return
  end

  local ps = get_plugin_state(plugin_name)

  -- Seed initial branch/head so the poller can detect changes (async)
  if not ps.active then
    ps.active = true
    Git.run_async(dir, { "branch", "--show-current" }, function(err, result)
      if not err and result and result[1] then
        ps.last_branch = result[1]
      else
        ps.last_branch = "unknown"
      end
    end)
    Git.run_async(dir, { "rev-parse", "--short", "HEAD" }, function(err, result)
      if not err and result and result[1] then
        ps.last_head = result[1]
      end
    end)
  end
end

---Handle BufWritePost event
---@param buf number
local function on_buf_write(buf)
  local filepath = vim.api.nvim_buf_get_name(buf)
  local plugin_name, dir = M.resolve_plugin(filepath)
  if not plugin_name or not dir then
    return
  end

  local ps = get_plugin_state(plugin_name)

  -- Session start detection on first write (at most once per hour, async)
  local now = os.time()
  if not ps.last_session_start or (now - ps.last_session_start) >= SESSION_COOLDOWN then
    ps.last_session_start = now
    Git.run_async(dir, { "branch", "--show-current" }, function(err, result)
      local branch = (not err and result and result[1]) and result[1] or "unknown"
      State.record_activity(plugin_name, "session_start", "Started working on " .. plugin_name, branch)
    end)
  end

  -- Track file edit with debounce
  local relative = filepath:sub(#dir + 2) -- strip dir prefix + "/"
  ps.pending_files[relative] = true

  -- Reset debounce timer
  if ps.debounce_timer then
    ps.debounce_timer:stop()
    ps.debounce_timer:close()
  end
  ps.debounce_timer = vim.uv.new_timer()
  ps.debounce_timer:start(DEBOUNCE_MS, 0, vim.schedule_wrap(function()
    M.flush_pending_files(plugin_name)
  end))
end

---Handle BufLeave event
---@param buf number
local function on_buf_leave(buf)
  local filepath = vim.api.nvim_buf_get_name(buf)
  local plugin_name, _ = M.resolve_plugin(filepath)
  if not plugin_name then
    return
  end

  local ps = plugin_state[plugin_name]
  if not ps or not ps.active then
    return
  end

  -- Defer to check if the next buffer is still in the same plugin
  vim.schedule(function()
    local next_buf = vim.api.nvim_get_current_buf()
    local next_filepath = vim.api.nvim_buf_get_name(next_buf)
    local next_plugin, _ = M.resolve_plugin(next_filepath)

    if next_plugin ~= plugin_name then
      -- Leaving this plugin repo — flush pending edits but don't log session_end
      M.flush_pending_files(plugin_name)
      ps.active = false
    end
  end)
end

---Setup autocommands and polling timers for activity tracking
function M.setup()
  local group = vim.api.nvim_create_augroup("MaintainerActivity", { clear = true })

  vim.api.nvim_create_autocmd("BufEnter", {
    group = group,
    callback = function(args)
      on_buf_enter(args.buf)
    end,
  })

  vim.api.nvim_create_autocmd("BufWritePost", {
    group = group,
    callback = function(args)
      on_buf_write(args.buf)
    end,
  })

  vim.api.nvim_create_autocmd("BufLeave", {
    group = group,
    callback = function(args)
      on_buf_leave(args.buf)
    end,
  })

  vim.api.nvim_create_autocmd("VimLeavePre", {
    group = group,
    callback = function()
      for name, ps in pairs(plugin_state) do
        if ps.active then
          M.flush_pending_files(name)
        end
      end
    end,
  })

  -- Stop any existing timers (in case setup() is called again)
  if M._branch_timer then
    M._branch_timer:stop()
    M._branch_timer:close()
  end
  if M._github_timer then
    M._github_timer:stop()
    M._github_timer:close()
  end

  -- Periodic branch/HEAD polling (every 15 minutes, initial delay 10s)
  M._branch_timer = vim.uv.new_timer()
  M._branch_timer:start(BRANCH_POLL_INITIAL_DELAY, BRANCH_POLL_INTERVAL, vim.schedule_wrap(function()
    poll_branch_and_head()
  end))

  -- Periodic GitHub event polling (every 10 minutes, initial delay 30s)
  M._github_timer = vim.uv.new_timer()
  M._github_timer:start(GITHUB_POLL_INITIAL_DELAY, GITHUB_POLL_INTERVAL, vim.schedule_wrap(function()
    poll_github_events()
  end))
end

---Exposed for testing
M._plugin_state = plugin_state
M._get_plugin_state = get_plugin_state
M._check_branch_and_head = check_branch_and_head
M._parse_iso8601 = parse_iso8601
M._poll_github_events = poll_github_events

return M
