local M = {}

local health = vim.health

---Check if gh CLI is available and authenticated
---@return boolean ok
---@return string status
local function check_gh_auth()
  if vim.fn.executable("gh") ~= 1 then
    return false, "not installed"
  end

  local result = vim.fn.system("gh auth status 2>&1")
  if vim.v.shell_error ~= 0 then
    if result:match("not logged in") or result:match("not logged into") then
      return false, "not authenticated"
    end
    return false, "auth check failed"
  end

  return true, "authenticated"
end

function M.check()
  health.start("maintainer.nvim")

  -- Check Neovim version
  local nvim_version = vim.version()
  if nvim_version.major > 0 or (nvim_version.major == 0 and nvim_version.minor >= 10) then
    health.ok("Neovim version " .. tostring(nvim_version) .. " (0.10+ required)")
  else
    health.error("Neovim version " .. tostring(nvim_version) .. " is too old", {
      "maintainer.nvim requires Neovim 0.10 or later",
      "Please upgrade Neovim",
    })
  end

  -- Check git
  if vim.fn.executable("git") == 1 then
    health.ok("git command available")
  else
    health.error("git command not found in PATH", {
      "Install git and ensure it's in your PATH",
      "Git is required for version tracking and remote fetching",
    })
  end

  -- Check gh CLI
  local gh_ok, gh_status = check_gh_auth()
  if gh_ok then
    health.ok("gh CLI authenticated - GitHub API access enabled")
  else
    if gh_status == "not installed" then
      health.warn("gh CLI not installed - using git for remote fetching", {
        "Install gh CLI for better GitHub integration: https://cli.github.com/",
        "Plugin will work with git only, but gh CLI enables additional features",
      })
    elseif gh_status == "not authenticated" then
      health.warn("gh CLI not authenticated - using git for remote fetching", {
        "Run 'gh auth login' for GitHub API access",
        "Plugin will work with git only, but gh CLI enables additional features",
      })
    else
      health.warn("gh CLI auth check failed: " .. gh_status, {
        "Try running 'gh auth status' to diagnose",
      })
    end
  end

  -- Check lazy.nvim
  local lazy_ok, lazy_config = pcall(require, "lazy.core.config")
  if lazy_ok and lazy_config.plugins then
    local plugin_count = vim.tbl_count(lazy_config.plugins)
    health.ok("lazy.nvim detected - " .. plugin_count .. " plugins loaded")
  else
    health.error("lazy.nvim not detected", {
      "maintainer.nvim requires lazy.nvim as the plugin manager",
      "Install lazy.nvim: https://github.com/folke/lazy.nvim",
    })
  end

  -- Check configuration
  local config_ok, Config = pcall(require, "maintainer.config")
  if config_ok then
    local config = Config.get()
    if config then
      health.ok("Configuration loaded")

      if config.github_username and config.github_username ~= "" then
        health.ok("GitHub username configured: " .. config.github_username)
      else
        health.error("GitHub username not configured", {
          "Set github_username in your maintainer.nvim setup",
        })
      end

      if config.dev_dir then
        if vim.fn.isdirectory(config.dev_dir) == 1 then
          health.ok("Dev directory exists: " .. config.dev_dir)
        else
          health.warn("Dev directory does not exist: " .. config.dev_dir, {
            "Create the directory or update dev_dir in your config",
          })
        end
      end
    else
      health.warn("maintainer.nvim not yet configured", {
        "Call require('maintainer').setup({...}) in your config",
      })
    end
  else
    health.error("Failed to load maintainer.config module")
  end

  -- Check backend
  local backend_ok, Backend = pcall(require, "maintainer.backend")
  if backend_ok then
    local backend_path = Backend.get_path()
    if backend_path and backend_path ~= "" then
      if vim.fn.isdirectory(backend_path) == 1 then
        health.ok("Backend directory exists: " .. backend_path)
        if Backend.is_repo() then
          health.ok("Backend directory is a git repo")
          if config and config.sync_backend then
            if Backend.has_remote() then
              health.ok("Backend repo has a remote configured (sync enabled)")
            else
              health.warn("sync_backend is enabled but no remote configured", {
                "Add a git remote to " .. backend_path,
                "Run: cd " .. backend_path .. " && git remote add origin <url>",
              })
            end
          end
        else
          health.warn("Backend directory is not a git repo", {
            "Run require('maintainer').setup() to initialize it",
          })
        end
      else
        health.info("Backend directory does not exist yet: " .. backend_path, {
          "It will be created on first use",
        })
      end
    end
  end

  -- Check maintained plugins
  local plugins_ok, Plugins = pcall(require, "maintainer.plugins")
  if plugins_ok then
    local count = Plugins.count()
    if count > 0 then
      health.ok("Found " .. count .. " maintained plugin(s)")
    else
      health.info("No maintained plugins found", {
        "Make sure your github_username matches your plugin repositories",
        "Or add plugins to additional_plugins in config",
      })
    end
  end
end

return M
