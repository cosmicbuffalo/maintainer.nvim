local M = {}

local Config = require("maintainer.config")
local Git = require("maintainer.git")
local State = require("maintainer.state")

---@class MaintainerPlugin
---@field name string Plugin name (e.g., "eyeliner.nvim")
---@field url string GitHub URL
---@field lazy_dir string|nil Directory where lazy.nvim installed it
---@field dev_dir string|nil Local dev directory
---@field dev_mode boolean Whether currently using dev copy
---@field lazy_installed boolean Whether lazy has it installed
---@field dev_exists boolean Whether dev copy exists
---@field lazy_version string|nil Version/commit in lazy installation
---@field dev_version string|nil Version/commit in dev copy
---@field latest_version string|nil Latest version from remote
---@field last_updated string|nil When latest version was released
---@field has_updates boolean Whether updates are available
---@field lazy_behind number|nil How many commits lazy is behind remote
---@field dev_behind number|nil How many commits dev is behind remote
---@field dev_ahead number|nil How many commits dev is ahead of remote
---@field dev_branch string|nil Current branch in dev copy
---@field dev_dirty number|nil Number of uncommitted changes in dev
---@field remote_commit string|nil Latest commit SHA from remote
---@field remote_date string|nil Date of latest commit on remote (YYYY-MM-DD)
---@field description string|nil Plugin description from GitHub
---@field has_readme boolean|nil Whether plugin has a README
---@field has_changelog boolean|nil Whether plugin has a CHANGELOG
---@field has_license boolean|nil Whether plugin has a LICENSE
---@field stars number|nil GitHub stars
---@field open_issues number|nil Open issue count
---@field open_prs number|nil Open PR count
---@field remote_fetched boolean Whether remote info has been fetched

---@type table<string, MaintainerPlugin>
local maintained_plugins = {}

---Track async fetch operations
local fetch_in_progress = false

local plugins_loaded = false

---Extract owner/repo from a git URL
---@param url string
---@return string|nil owner
---@return string|nil repo
local function parse_github_url(url)
  if not url then
    return nil, nil
  end

  -- Handle various GitHub URL formats
  local patterns = {
    "github%.com[:/]([^/]+)/([^/%.]+)",
    "github%.com[:/]([^/]+)/([^/]+)%.git",
  }

  for _, pattern in ipairs(patterns) do
    local owner, repo = url:match(pattern)
    if owner and repo then
      repo = repo:gsub("%.git$", "")
      return owner, repo
    end
  end

  return nil, nil
end

---Get git info for a directory
---@param dir string
---@return table|nil
local function get_git_info(dir)
  if not Git.is_repo(dir) then
    return nil
  end

  local info = {}
  info.commit = Git.get_commit(dir)
  info.branch = Git.get_branch(dir)
  info.tag = Git.get_latest_tag(dir)
  info.dirty = Git.get_dirty_count(dir)

  -- Get last commit date
  local date_result = Git.run(dir, { "log", "-1", "--format=%ci" })
  if date_result and date_result[1] then
    info.date = date_result[1]:sub(1, 10)
  end

  return info
end

---Get remote version info for a directory (async)
---@param dir string
---@param callback fun(info: table|nil)
local function get_remote_info_async(dir, callback)
  if vim.fn.isdirectory(dir .. "/.git") ~= 1 then
    callback(nil)
    return
  end

  -- Fetch from remote first (also fetch tags, force to handle tag conflicts)
  -- Note: fetch may fail but we still continue with local data
  vim.system({ "git", "-C", dir, "fetch", "--quiet", "--tags", "--force" }, { text = true }, function(_)
    -- Continue regardless of fetch result - use whatever remote refs we have locally
    local info = {}

    -- Calculate ahead/behind based on tag comparison and commit reachability
    local function calculate_ahead_behind(remote_branch, latest_tag)
      if latest_tag then
        -- First get the local tag at HEAD (if any)
        vim.system(
          { "git", "-C", dir, "describe", "--tags", "--abbrev=0", "HEAD" },
          { text = true },
          function(local_tag_result)
            local local_tag = nil
            if local_tag_result.code == 0 and local_tag_result.stdout then
              local_tag = vim.trim(local_tag_result.stdout)
            end

            -- If local tag matches remote tag, check if we're exactly at the tag or ahead
            if local_tag == latest_tag then
              -- Check if HEAD is exactly at the tag
              vim.system(
                { "git", "-C", dir, "rev-list", "--count", latest_tag .. "..HEAD" },
                { text = true },
                function(ahead_result)
                  if ahead_result.code == 0 and ahead_result.stdout then
                    info.ahead = tonumber(vim.trim(ahead_result.stdout)) or 0
                  end
                  info.behind = 0
                  vim.schedule(function()
                    callback(info)
                  end)
                end
              )
            else
              -- Tags don't match - compare versions or use commit comparison
              -- Check if the latest tag commit is reachable from HEAD
              vim.system(
                { "git", "-C", dir, "merge-base", "--is-ancestor", latest_tag, "HEAD" },
                { text = true },
                function(ancestor_result)
                  if ancestor_result.code == 0 then
                    -- Latest tag is ancestor of HEAD - we're ahead
                    vim.system(
                      { "git", "-C", dir, "rev-list", "--count", latest_tag .. "..HEAD" },
                      { text = true },
                      function(ahead_result)
                        if ahead_result.code == 0 and ahead_result.stdout then
                          info.ahead = tonumber(vim.trim(ahead_result.stdout)) or 0
                        end
                        info.behind = 0
                        vim.schedule(function()
                          callback(info)
                        end)
                      end
                    )
                  else
                    -- Latest tag is NOT reachable from HEAD - we're behind
                    -- This happens when on a different branch that hasn't merged the latest release
                    if local_tag then
                      -- Count releases between local and latest by listing all tags sorted by version
                      vim.system(
                        { "git", "-C", dir, "tag", "--list", "--sort=version:refname" },
                        { text = true },
                        function(tag_list_result)
                          if tag_list_result.code == 0 and tag_list_result.stdout and tag_list_result.stdout ~= "" then
                            local tags = vim.split(vim.trim(tag_list_result.stdout), "\n")
                            local local_pos = nil
                            local latest_pos = nil
                            for i, tag in ipairs(tags) do
                              if tag == local_tag then
                                local_pos = i
                              end
                              if tag == latest_tag then
                                latest_pos = i
                              end
                            end
                            if local_pos and latest_pos and latest_pos > local_pos then
                              info.behind = latest_pos - local_pos
                            else
                              info.behind = 1 -- Fallback: at least 1 behind since tags differ
                            end
                          else
                            info.behind = 1 -- Fallback
                          end
                          info.ahead = 0
                          vim.schedule(function()
                            callback(info)
                          end)
                        end
                      )
                    else
                      -- No local tag, just mark as behind
                      info.behind = 1
                      info.ahead = 0
                      vim.schedule(function()
                        callback(info)
                      end)
                    end
                  end
                end
              )
            end
          end
        )
      else
        -- No tag, fall back to branch comparison
        vim.system(
          { "git", "-C", dir, "rev-list", "--left-right", "--count", "HEAD..." .. remote_branch },
          { text = true },
          function(count_result)
            if count_result.code == 0 and count_result.stdout then
              local ahead, behind = count_result.stdout:match("(%d+)%s+(%d+)")
              info.ahead = tonumber(ahead) or 0
              info.behind = tonumber(behind) or 0
            end
            vim.schedule(function()
              callback(info)
            end)
          end
        )
      end
    end

    -- Get latest commit on remote - try main first, then master
    vim.system({ "git", "-C", dir, "rev-parse", "--short", "origin/main" }, { text = true }, function(main_result)
      local remote_branch = "origin/main"
      if main_result.code == 0 and main_result.stdout then
        info.remote_commit = vim.trim(main_result.stdout)
        -- Get remote commit date
        vim.system(
          { "git", "-C", dir, "log", "-1", "--format=%ci", remote_branch },
          { text = true },
          function(date_result)
            if date_result.code == 0 and date_result.stdout then
              info.remote_date = vim.trim(date_result.stdout):sub(1, 10) -- Just the date part
            end
            -- Get latest tag on remote default branch
            vim.system(
              { "git", "-C", dir, "describe", "--tags", "--abbrev=0", remote_branch },
              { text = true },
              function(tag_result)
                if tag_result.code == 0 and tag_result.stdout then
                  info.latest_tag = vim.trim(tag_result.stdout)
                end
                calculate_ahead_behind(remote_branch, info.latest_tag)
              end
            )
          end
        )
      else
        -- Try master branch
        remote_branch = "origin/master"
        vim.system(
          { "git", "-C", dir, "rev-parse", "--short", "origin/master" },
          { text = true },
          function(master_result)
            if master_result.code == 0 and master_result.stdout then
              info.remote_commit = vim.trim(master_result.stdout)
            end
            -- Get remote commit date
            vim.system(
              { "git", "-C", dir, "log", "-1", "--format=%ci", remote_branch },
              { text = true },
              function(date_result)
                if date_result.code == 0 and date_result.stdout then
                  info.remote_date = vim.trim(date_result.stdout):sub(1, 10) -- Just the date part
                end
                -- Get latest tag on remote default branch
                vim.system(
                  { "git", "-C", dir, "describe", "--tags", "--abbrev=0", remote_branch },
                  { text = true },
                  function(tag_result)
                    if tag_result.code == 0 and tag_result.stdout then
                      info.latest_tag = vim.trim(tag_result.stdout)
                    end
                    calculate_ahead_behind(remote_branch, info.latest_tag)
                  end
                )
              end
            )
          end
        )
      end
    end)
  end)
end

---Find a doc file in a directory, return the actual filename if found
---@param dir string
---@param doc_type "readme"|"changelog"|"license"
---@return string|nil filename
local function find_doc_file(dir, doc_type)
  local variations
  if doc_type == "readme" then
    variations = { "README.md", "README.MD", "readme.md", "README", "README.txt" }
  elseif doc_type == "changelog" then
    variations = { "CHANGELOG.md", "CHANGELOG.MD", "changelog.md", "CHANGELOG", "CHANGELOG.txt", "HISTORY.md" }
  elseif doc_type == "license" then
    variations = { "LICENSE", "LICENSE.md", "LICENSE.txt", "license", "license.md", "license.txt", "COPYING" }
  else
    return nil
  end

  for _, name in ipairs(variations) do
    if vim.fn.filereadable(dir .. "/" .. name) == 1 then
      return name
    end
  end
  return nil
end

---Check for doc files in a plugin directory
---@param dir string
---@return boolean has_readme
---@return boolean has_changelog
---@return boolean has_license
local function check_doc_files(dir)
  if not dir or vim.fn.isdirectory(dir) ~= 1 then
    return false, false, false
  end

  return find_doc_file(dir, "readme") ~= nil,
    find_doc_file(dir, "changelog") ~= nil,
    find_doc_file(dir, "license") ~= nil
end

---Fetch GitHub repo info (description, etc.) using gh CLI
---@param owner string
---@param repo string
---@param callback fun(info: table|nil)
local function fetch_github_info(owner, repo, callback)
  if vim.fn.executable("gh") ~= 1 then
    callback(nil)
    return
  end

  vim.system({ "gh", "repo", "view", owner .. "/" .. repo, "--json", "description" }, { text = true }, function(result)
    if result.code ~= 0 then
      vim.schedule(function()
        callback(nil)
      end)
      return
    end

    local ok, data = pcall(vim.json.decode, result.stdout)
    if ok and data then
      vim.schedule(function()
        callback({ description = data.description })
      end)
    else
      vim.schedule(function()
        callback(nil)
      end)
    end
  end)
end

---Get doc file content, either from local or via gh CLI
---@param plugin MaintainerPlugin
---@param doc_type "readme"|"changelog"|"license"
---@param callback fun(content: string|nil, error: string|nil)
function M.get_doc_content(plugin, doc_type, callback)
  -- Try local dev copy first
  if plugin.dev_exists and plugin.dev_dir then
    local filename = find_doc_file(plugin.dev_dir, doc_type)
    if filename then
      local filepath = plugin.dev_dir .. "/" .. filename
      local file = io.open(filepath, "r")
      if file then
        local content = file:read("*a")
        file:close()
        callback(content, nil)
        return
      end
    end
  end

  -- Try local lazy copy
  if plugin.lazy_installed and plugin.lazy_dir then
    local filename = find_doc_file(plugin.lazy_dir, doc_type)
    if filename then
      local filepath = plugin.lazy_dir .. "/" .. filename
      local file = io.open(filepath, "r")
      if file then
        local content = file:read("*a")
        file:close()
        callback(content, nil)
        return
      end
    end
  end

  -- Fall back to gh CLI
  if vim.fn.executable("gh") ~= 1 then
    callback(nil, "gh CLI not available and no local copy exists")
    return
  end

  local owner, repo = parse_github_url(plugin.url)
  if not owner or not repo then
    callback(nil, "Could not parse GitHub URL")
    return
  end

  local filename
  if doc_type == "readme" then
    filename = "README.md"
  elseif doc_type == "changelog" then
    filename = "CHANGELOG.md"
  elseif doc_type == "license" then
    filename = "LICENSE"
  end

  vim.system(
    { "gh", "api", "repos/" .. owner .. "/" .. repo .. "/contents/" .. filename, "--jq", ".content" },
    { text = true },
    function(result)
      if result.code ~= 0 then
        vim.schedule(function()
          callback(nil, filename .. " not found in repository")
        end)
        return
      end

      -- Content is base64 encoded
      local encoded = vim.trim(result.stdout or "")
      if encoded == "" then
        vim.schedule(function()
          callback(nil, "Empty file")
        end)
        return
      end

      -- Decode base64
      vim.schedule(function()
        local decoded = vim.base64.decode(encoded)
        if decoded then
          callback(decoded, nil)
        else
          callback(nil, "Failed to decode file content")
        end
      end)
    end
  )
end

---Exposed for UI
M.find_doc_file = find_doc_file
M.check_doc_files = check_doc_files
M.parse_github_url = parse_github_url

---Check if a plugin is maintained by the configured user
---@param url string
---@return boolean
local function is_maintained_by_user(url)
  local config = Config.get()
  if not config then
    return false
  end

  local owner, _ = parse_github_url(url)
  if owner and owner:lower() == config.github_username:lower() then
    return true
  end

  return false
end

---Create a MaintainerPlugin struct
---@param opts { name: string, url: string, lazy_dir: string|nil, dev_dir: string|nil, dev_mode: boolean, lazy_info: table|nil, dev_info: table|nil, has_updates: boolean }
---@return MaintainerPlugin
local function create_plugin(opts)
  local lazy_dir = opts.lazy_dir
  local dev_dir = opts.dev_dir
  local lazy_info = opts.lazy_info
  local dev_info = opts.dev_info

  return {
    name = opts.name,
    url = opts.url,
    lazy_dir = lazy_dir,
    dev_dir = dev_dir,
    dev_mode = opts.dev_mode,
    lazy_installed = lazy_dir ~= nil and vim.fn.isdirectory(lazy_dir) == 1,
    dev_exists = dev_dir ~= nil,
    lazy_version = lazy_info and (lazy_info.tag or lazy_info.commit) or nil,
    dev_version = dev_info and (dev_info.tag or dev_info.commit) or nil,
    latest_version = nil,
    last_updated = (lazy_info and lazy_info.date) or (dev_info and dev_info.date) or nil,
    has_updates = opts.has_updates,
    lazy_behind = nil,
    dev_behind = nil,
    dev_ahead = nil,
    dev_branch = dev_info and dev_info.branch or nil,
    dev_dirty = dev_info and dev_info.dirty or nil,
    remote_commit = nil,
    remote_date = nil,
    description = nil,
    has_readme = nil,
    has_changelog = nil,
    has_license = nil,
    stars = nil,
    open_issues = nil,
    open_prs = nil,
    remote_fetched = false,
  }
end

---Scan lazy.nvim for maintained plugins
---@return table<string, MaintainerPlugin>
local function scan_lazy_plugins()
  local plugins = {}
  local config = Config.get()
  if not config then
    return plugins
  end

  local ok, lazy_config = pcall(require, "lazy.core.config")
  if not ok then
    vim.notify("[maintainer.nvim]: lazy.nvim not found", vim.log.levels.WARN)
    return plugins
  end

  for name, plugin in pairs(lazy_config.plugins) do
    local url = plugin.url or ""
    local is_maintained = is_maintained_by_user(url)

    -- Also check additional_plugins list
    if not is_maintained then
      for _, additional in ipairs(config.additional_plugins) do
        if name == additional or name:match(additional) then
          is_maintained = true
          break
        end
      end
    end

    if is_maintained then
      local lazy_dir = plugin.dir
      local dev_dir = config.dev_dir .. "/" .. name
      local dev_exists = vim.fn.isdirectory(dev_dir) == 1

      local lazy_info = get_git_info(lazy_dir)
      local dev_info = dev_exists and get_git_info(dev_dir) or nil

      plugins[name] = create_plugin({
        name = name,
        url = url,
        lazy_dir = lazy_dir,
        dev_dir = dev_exists and dev_dir or nil,
        dev_mode = State.is_dev_mode(name),
        lazy_info = lazy_info,
        dev_info = dev_info,
        has_updates = plugin._ and plugin._.updates ~= nil,
      })
    end
  end

  return plugins
end

---Scan dev directory for plugins not in lazy
---@return table<string, MaintainerPlugin>
local function scan_dev_only_plugins()
  local plugins = {}
  local config = Config.get()
  if not config then
    return plugins
  end

  -- List directories in dev_dir that match *.nvim pattern
  local dev_dir = config.dev_dir
  if vim.fn.isdirectory(dev_dir) ~= 1 then
    return plugins
  end

  local entries = vim.fn.readdir(dev_dir)
  for _, entry in ipairs(entries) do
    if entry:match("%.nvim$") then
      local full_path = dev_dir .. "/" .. entry
      if vim.fn.isdirectory(full_path) == 1 then
        -- Check if already tracked via lazy
        if not maintained_plugins[entry] then
          local dev_info = get_git_info(full_path)

          -- Try to get remote URL to verify ownership
          local url = Git.get_remote_url(full_path) or ""

          if is_maintained_by_user(url) then
            plugins[entry] = create_plugin({
              name = entry,
              url = url,
              dev_dir = full_path,
              dev_mode = true,
              dev_info = dev_info,
              has_updates = false,
            })
          end
        end
      end
    end
  end

  return plugins
end

---Load/refresh the list of maintained plugins
---@param opts? { fetch_remote?: boolean }
function M.refresh(opts)
  opts = vim.tbl_extend("keep", opts or {}, { fetch_remote = true })
  local previous_plugins = maintained_plugins

  maintained_plugins = scan_lazy_plugins()

  -- Merge in dev-only plugins
  local dev_only = scan_dev_only_plugins()
  for name, plugin in pairs(dev_only) do
    if not maintained_plugins[name] then
      maintained_plugins[name] = plugin
    end
  end

  -- When doing a local-only refresh, keep previously fetched remote metadata
  -- so version/status columns don't regress to placeholders.
  if not opts.fetch_remote then
    for name, plugin in pairs(maintained_plugins) do
      local prev = previous_plugins[name]
      if prev then
        plugin.latest_version = prev.latest_version
        plugin.remote_commit = prev.remote_commit
        plugin.remote_date = prev.remote_date
        plugin.remote_fetched = prev.remote_fetched
        plugin.lazy_behind = prev.lazy_behind
        plugin.dev_behind = prev.dev_behind
        plugin.dev_ahead = prev.dev_ahead
        plugin.description = prev.description
        plugin.has_readme = prev.has_readme
        plugin.has_changelog = prev.has_changelog
        plugin.has_license = prev.has_license
      end
    end
  end

  plugins_loaded = true

  -- Notify UI if open
  local ui = require("maintainer.ui")
  if ui.is_open() then
    ui.render()
  end

  -- Automatically fetch remote info
  if opts.fetch_remote then
    M.fetch_remote()
  end
end

---Fetch remote info for all plugins asynchronously
function M.fetch_remote()
  if fetch_in_progress then
    return
  end

  fetch_in_progress = true
  local pending = 0

  -- Render immediately so UI can switch to loading indicators.
  do
    local ui = require("maintainer.ui")
    if ui.is_open() then
      ui.render()
    end
  end

  -- Safety timeout: reset fetch_in_progress after 60s in case callbacks are lost
  local safety_timer = vim.uv.new_timer()
  safety_timer:start(60000, 0, vim.schedule_wrap(function()
    safety_timer:close()
    if fetch_in_progress then
      fetch_in_progress = false
      local ui = require("maintainer.ui")
      if ui.is_open() then
        ui.render()
      end
    end
  end))

  local function on_complete()
    pending = pending - 1
    if pending == 0 then
      fetch_in_progress = false
      if not safety_timer:is_closing() then
        safety_timer:stop()
        safety_timer:close()
      end
      local ui = require("maintainer.ui")
      if ui.is_open() then
        ui.render()
      end
    end
  end

  for _, plugin in pairs(maintained_plugins) do
    -- Check for doc files locally
    local check_dir = plugin.dev_dir or plugin.lazy_dir
    if check_dir then
      plugin.has_readme, plugin.has_changelog, plugin.has_license = check_doc_files(check_dir)
    end

    -- Fetch GitHub description
    local owner, repo = parse_github_url(plugin.url)
    if owner and repo then
      pending = pending + 1
      fetch_github_info(owner, repo, function(info)
        if info then
          plugin.description = info.description
        end
        on_complete()
      end)
    end

    -- Fetch remote info: prefer dev dir (has ahead/behind), fall back to lazy dir.
    -- Only fetch from one to avoid redundant git fetches to the same remote.
    local fetch_dir = nil
    local is_dev_fetch = false
    if plugin.dev_dir and plugin.dev_exists then
      fetch_dir = plugin.dev_dir
      is_dev_fetch = true
    elseif plugin.lazy_dir and plugin.lazy_installed then
      fetch_dir = plugin.lazy_dir
    end

    if fetch_dir then
      pending = pending + 1
      get_remote_info_async(fetch_dir, function(info)
        if info then
          plugin.remote_commit = info.remote_commit
          plugin.remote_date = info.remote_date
          if info.latest_tag then
            plugin.latest_version = info.latest_tag
          end
          plugin.remote_fetched = true

          if is_dev_fetch then
            plugin.dev_ahead = info.ahead or 0
            plugin.dev_behind = info.behind or 0

            -- Also compute lazy_behind from version comparison if lazy is installed
            if plugin.lazy_installed and plugin.lazy_version and info.latest_tag then
              if plugin.lazy_version ~= info.latest_tag then
                plugin.lazy_behind = 1 -- At least 1 behind; exact count needs lazy dir fetch
              else
                plugin.lazy_behind = 0
              end
            end

            -- Fallback: if git comparison returned 0/0 but versions differ
            if plugin.dev_ahead == 0 and plugin.dev_behind == 0 then
              local dev_ver = plugin.dev_version
              local remote_ver = plugin.latest_version or info.latest_tag
              if dev_ver and remote_ver and dev_ver ~= remote_ver then
                plugin.dev_behind = 1
              end
            end
          else
            -- Lazy-only fetch
            plugin.lazy_behind = info.behind or 0
          end
        end
        on_complete()
      end)
    end
  end

  if pending == 0 then
    fetch_in_progress = false
    if not safety_timer:is_closing() then
      safety_timer:stop()
      safety_timer:close()
    end
  end
end

---Check if remote fetch is in progress
---@return boolean
function M.is_fetching()
  return fetch_in_progress
end

---Clone a plugin to the dev directory
---@param plugin_name string
---@param callback fun(success: boolean, message: string)
function M.clone_to_dev(plugin_name, callback)
  local plugin = maintained_plugins[plugin_name]
  if not plugin then
    callback(false, "Plugin not found: " .. plugin_name)
    return
  end

  if plugin.dev_exists then
    callback(false, "Dev copy already exists at: " .. plugin.dev_dir)
    return
  end

  if not plugin.url or plugin.url == "" then
    callback(false, "No repository URL available for " .. plugin_name)
    return
  end

  local config = Config.get()
  if not config then
    callback(false, "Configuration not loaded")
    return
  end

  local target_dir = config.dev_dir .. "/" .. plugin_name

  vim.notify("[maintainer.nvim]: Cloning " .. plugin_name .. " to " .. target_dir .. "...", vim.log.levels.INFO)

  vim.system({ "git", "clone", plugin.url, target_dir }, { text = true }, function(result)
    vim.schedule(function()
      if result.code == 0 then
        -- Update plugin state
        plugin.dev_dir = target_dir
        plugin.dev_exists = true

        -- Get git info for the new clone
        plugin.dev_version = Git.get_commit(target_dir)
        plugin.dev_branch = Git.get_branch(target_dir)

        callback(true, "Successfully cloned " .. plugin_name .. " to " .. target_dir)
      else
        local err = result.stderr or "Unknown error"
        callback(false, "Failed to clone: " .. err)
      end
    end)
  end)
end

---Get all maintained plugins
---@return table<string, MaintainerPlugin>
function M.get_maintained()
  if not plugins_loaded then
    M.refresh()
  end
  return maintained_plugins
end

---Get maintained plugins only if already loaded (no scan triggered)
---@return table<string, MaintainerPlugin>|nil
function M.get_maintained_if_loaded()
  if not plugins_loaded then
    return nil
  end
  return maintained_plugins
end

---Get a single maintained plugin
---@param name string
---@return MaintainerPlugin|nil
function M.get(name)
  if not plugins_loaded then
    M.refresh()
  end
  return maintained_plugins[name]
end

---Get plugin count
---@return number
function M.count()
  if not plugins_loaded then
    M.refresh()
  end
  return vim.tbl_count(maintained_plugins)
end

return M
