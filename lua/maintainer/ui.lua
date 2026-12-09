local M = {}

local Config = require("maintainer.config")
local State = require("maintainer.state")
local Plugins = require("maintainer.plugins")

---@class MaintainerUIState
---@field buf number|nil Buffer handle
---@field win number|nil Window handle
---@field view "list"|"detail" Current view
---@field selected_plugin string|nil Currently selected plugin
---@field cursor_line number Current cursor line
---@field plugin_lines table<number, string> Line number to plugin name mapping (list view)
---@field todo_lines table<number, string> Line number to todo id mapping (detail view)

---@type MaintainerUIState
local ui_state = {
  buf = nil,
  win = nil,
  view = "list",
  selected_plugin = nil,
  cursor_line = 1,
  plugin_lines = {},
  todo_lines = {},
  previous_win = nil, -- Window we were in before opening TUI
  doc_viewer_buf = nil, -- Buffer for doc viewer
  doc_viewer_win = nil, -- Window for doc viewer (separate floating window)
  doc_header_win = nil, -- Header window for doc viewer
  header_buf = nil, -- Buffer for main header
  header_win = nil, -- Window for main header
  sort_by = "name", -- "name", "updated", "todos"
  sort_ascending = false, -- false = descending (default: A-Z for name, newest first for updated)
}

-- Column width settings for the main table
local COLUMNS = {
  plugin = 22,
  mode = 7,
  remote = 13,
  lazy = 13,
  dev = 13,
  todos = 8,
  updated = 13,
  version_max_len = 8, -- Max length for version string before truncation
}

---Render a button row into a buffer
---@param buf number Buffer to render into
---@param line_num number Line number (0-indexed)
---@param buttons table[] Array of {label, key} pairs, e.g., {{"Back", "q"}, {"Refresh", "R"}}
---@param ns number|nil Namespace for highlights (creates one if nil)
---@param dimmed boolean|nil If true, use Comment highlight instead of normal button highlights
---@return number ns The namespace used
local function render_button_row(buf, line_num, buttons, ns, dimmed)
  ns = ns or vim.api.nvim_create_namespace("maintainer_buttons")

  -- Clear existing extmarks on this line
  vim.api.nvim_buf_clear_namespace(buf, ns, line_num, line_num + 1)

  -- Build the button line string
  local parts = {}
  for _, button in ipairs(buttons) do
    local label, key = button[1], button[2]
    table.insert(parts, string.format(" %s (%s)", label, key))
  end
  local button_line = " " .. table.concat(parts, " ")

  -- Set the line
  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_set_lines(buf, line_num, line_num + 1, false, { button_line })
  vim.bo[buf].modifiable = false

  -- Apply highlights
  local col = 1 -- Start after leading space
  for _, button in ipairs(buttons) do
    local label, key = button[1], button[2]
    -- Format is " Label (k)" - calculate positions
    local button_text = string.format(" %s (%s)", label, key)
    local button_len = #button_text
    local key_start = col + #label + 2 -- Position of "("
    local key_end = key_start + #key + 2 -- Position after ")"

    if dimmed then
      -- Use Comment highlight for entire button when dimmed
      vim.api.nvim_buf_set_extmark(buf, ns, line_num, col, {
        end_col = col + button_len,
        hl_group = "Comment",
        priority = 200,
      })
    else
      -- CursorLine highlight for whole button
      vim.api.nvim_buf_set_extmark(buf, ns, line_num, col, {
        end_col = col + button_len,
        hl_group = "CursorLine",
        priority = 200,
      })
      -- Delimiter highlight for "(key)"
      vim.api.nvim_buf_set_extmark(buf, ns, line_num, key_start, {
        end_col = key_end,
        hl_group = "Delimiter",
        priority = 201,
      })
    end

    col = col + button_len + 1 -- Move to next button (with space separator)
  end

  return ns
end

local ns_id = vim.api.nvim_create_namespace("maintainer")

---Check if UI is open
---@return boolean
---Internal UI state, exposed for tests
---@return MaintainerUIState
function M._state()
  return ui_state
end

function M.is_open()
  return ui_state.win ~= nil and vim.api.nvim_win_is_valid(ui_state.win)
end

---Create the floating window with header
---@return number buf, number win, number header_buf, number header_win
local function create_window()
  local width = math.floor(vim.o.columns * 0.8)
  local height = math.floor(vim.o.lines * 0.8)
  local row = math.floor((vim.o.lines - height) / 2)
  local col = math.floor((vim.o.columns - width) / 2)

  -- Create header buffer and window (2 lines: buttons + blank)
  local header_buf = vim.api.nvim_create_buf(false, true)
  vim.bo[header_buf].buftype = "nofile"
  vim.bo[header_buf].bufhidden = "wipe"

  local header_win = vim.api.nvim_open_win(header_buf, false, {
    relative = "editor",
    width = width,
    height = 2,
    row = row,
    col = col,
    style = "minimal",
    border = { "╭", "─", "╮", "│", "", "", "", "│" }, -- Top and sides only
    title = " maintainer.nvim ",
    title_pos = "center",
  })

  -- Create main content buffer and window
  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].buftype = "nofile"
  vim.bo[buf].bufhidden = "hide" -- Use "hide" so buffer persists when switching to doc viewer
  vim.bo[buf].filetype = "maintainer"

  local win = vim.api.nvim_open_win(buf, true, {
    relative = "editor",
    width = width,
    height = height - 3, -- Account for header
    row = row + 3, -- Below header (2 lines + border)
    col = col,
    style = "minimal",
    border = { "", "", "", "│", "╯", "─", "╰", "│" }, -- Bottom and sides only
  })

  vim.wo[win].cursorline = true
  vim.wo[win].wrap = false

  return buf, win, header_buf, header_win
end

---Setup keymaps for the buffer
---@param buf number
local function setup_keymaps(buf)
  local config = Config.get()
  local keymaps = config and config.keymap or {}

  local function map(key, fn, desc)
    if key then
      vim.keymap.set("n", key, fn, { buffer = buf, noremap = true, silent = true, desc = desc })
    end
  end

  -- Get plugin name from current view. plugin_lines only describes the list view, so the detail view
  -- must use the selected plugin rather than whatever plugin was on the cursor's line in the list.
  local function get_current_plugin_name()
    if ui_state.view == "detail" then
      return ui_state.selected_plugin
    else
      return ui_state.plugin_lines[vim.fn.line(".")]
    end
  end

  -- Get the todo id under the cursor in the detail view
  local function get_current_todo_id()
    if ui_state.view == "detail" and ui_state.selected_plugin then
      return ui_state.todo_lines[vim.fn.line(".")]
    end
  end

  map(keymaps.close, function()
    M.close()
  end, "Close maintainer")

  map(keymaps.refresh, function()
    Plugins.refresh() -- This also fetches remote
  end, "Refresh plugins")

  map(keymaps.toggle_dev, function()
    local plugin_name = get_current_plugin_name()
    if plugin_name then
      require("maintainer").toggle_dev_mode(plugin_name)
      M.render()
    end
  end, "Toggle dev mode")

  map(keymaps.enter, function()
    if ui_state.view ~= "list" then
      return
    end
    local plugin_name = ui_state.plugin_lines[vim.fn.line(".")]
    if plugin_name then
      ui_state.selected_plugin = plugin_name
      ui_state.view = "detail"
      M.render()
    end
  end, "View plugin details")

  map(keymaps.back, function()
    if ui_state.view == "detail" then
      ui_state.view = "list"
      ui_state.selected_plugin = nil
      M.render()
    end
  end, "Back to list")

  -- Additional keymaps for todos in detail view
  map("a", function()
    if ui_state.view == "detail" and ui_state.selected_plugin then
      vim.ui.input({ prompt = "New todo: " }, function(input)
        if input and input ~= "" then
          State.add_todo(ui_state.selected_plugin, input)
          M.render()
        end
      end)
    end
  end, "Add todo")

  map("x", function()
    local todo_id = get_current_todo_id()
    if todo_id then
      State.toggle_todo(ui_state.selected_plugin, todo_id)
      M.render()
    end
  end, "Toggle todo done")

  map("d", function()
    local todo_id = get_current_todo_id()
    if not todo_id then
      return
    end
    local plugin_name = ui_state.selected_plugin
    local text = ""
    for _, todo in ipairs(State.get_todos(plugin_name)) do
      if todo.id == todo_id then
        text = todo.text
      end
    end
    if vim.fn.confirm("Delete todo: " .. text .. "?", "&Yes\n&No", 2) == 1 then
      State.remove_todo(plugin_name, todo_id)
      M.render()
    end
  end, "Delete todo")

  -- Clone to dev directory
  map("c", function()
    if ui_state.view == "detail" and ui_state.selected_plugin then
      local plugin = Plugins.get(ui_state.selected_plugin)
      if plugin and not plugin.dev_exists then
        Plugins.clone_to_dev(ui_state.selected_plugin, function(success, message)
          vim.notify("[maintainer.nvim]: " .. message, success and vim.log.levels.INFO or vim.log.levels.ERROR)
          if success then
            M.render()
          end
        end)
      elseif plugin and plugin.dev_exists then
        vim.notify("[maintainer.nvim]: Dev copy already exists at " .. plugin.dev_dir, vim.log.levels.WARN)
      end
    end
  end, "Clone to dev directory")

  -- Helper to open a directory in the previous window
  local function open_dir_and_close(dir)
    M.close()
    if ui_state.previous_win and vim.api.nvim_win_is_valid(ui_state.previous_win) then
      vim.api.nvim_set_current_win(ui_state.previous_win)
    end
    vim.cmd("edit " .. vim.fn.fnameescape(dir))
  end

  -- Open DEV directory (clone first if needed)
  map("o", function()
    local plugin_name = get_current_plugin_name()
    if not plugin_name then
      return
    end

    local plugin = Plugins.get(plugin_name)
    if not plugin then
      return
    end

    if plugin.dev_exists then
      -- Dev copy exists, open it
      open_dir_and_close(plugin.dev_dir)
    else
      -- Need to clone first
      local cfg = require("maintainer.config").get()
      if not cfg then
        vim.notify("[maintainer.nvim]: Configuration not loaded", vim.log.levels.ERROR)
        return
      end

      local target_dir = cfg.dev_dir .. "/" .. plugin_name
      Plugins.clone_to_dev(plugin_name, function(success, message)
        if success then
          vim.notify("[maintainer.nvim]: " .. message, vim.log.levels.INFO)
          -- Now open the newly cloned directory
          open_dir_and_close(target_dir)
        else
          vim.notify("[maintainer.nvim]: " .. message, vim.log.levels.ERROR)
        end
      end)
    end
  end, "Open dev directory (clone if needed)")

  -- Open LAZY directory (no cloning, just notify if not installed)
  map("O", function()
    local plugin_name = get_current_plugin_name()
    if not plugin_name then
      return
    end

    local plugin = Plugins.get(plugin_name)
    if not plugin then
      return
    end

    if plugin.lazy_installed and plugin.lazy_dir then
      open_dir_and_close(plugin.lazy_dir)
    else
      vim.notify("[maintainer.nvim]: " .. plugin_name .. " is not installed in lazy.nvim", vim.log.levels.WARN)
    end
  end, "Open lazy directory")

  -- Doc viewer helper
  local function view_doc(doc_type, has_doc)
    if ui_state.view ~= "detail" or not ui_state.selected_plugin then
      return
    end

    local plugin = Plugins.get(ui_state.selected_plugin)
    if not plugin then
      return
    end

    -- Check if we can view it (either locally or via gh)
    local can_view = has_doc or vim.fn.executable("gh") == 1

    if not can_view then
      vim.notify("[maintainer.nvim]: " .. plugin.name .. " does not have a " .. doc_type:upper(), vim.log.levels.ERROR)
      return
    end

    -- Fetch and display the doc
    Plugins.get_doc_content(plugin, doc_type, function(content, err)
      if err or not content then
        vim.notify("[maintainer.nvim]: " .. (err or "Could not load " .. doc_type), vim.log.levels.ERROR)
        return
      end

      -- Get doc filename for title
      local doc_filename
      if doc_type == "readme" then
        doc_filename = "README.md"
      elseif doc_type == "changelog" then
        doc_filename = "CHANGELOG.md"
      elseif doc_type == "license" then
        doc_filename = "LICENSE"
      else
        doc_filename = doc_type:upper()
      end

      -- Create a new buffer for the doc viewer
      local doc_buf = vim.api.nvim_create_buf(false, true)
      ui_state.doc_viewer_buf = doc_buf

      -- Set buffer options
      vim.bo[doc_buf].buftype = "nofile"
      vim.bo[doc_buf].bufhidden = "wipe"
      vim.bo[doc_buf].swapfile = false
      vim.bo[doc_buf].modifiable = true

      -- Set filetype for syntax highlighting
      if doc_type == "readme" or doc_type == "changelog" then
        vim.bo[doc_buf].filetype = "markdown"
      else
        vim.bo[doc_buf].filetype = "text"
      end

      -- Build doc content
      local doc_lines = vim.split(content, "\n")
      vim.api.nvim_buf_set_lines(doc_buf, 0, -1, false, doc_lines)

      -- Make read-only
      vim.bo[doc_buf].modifiable = false
      vim.bo[doc_buf].readonly = true

      -- Get position of main maintainer window
      local main_win_config = vim.api.nvim_win_get_config(ui_state.win)
      local main_row = type(main_win_config.row) == "table"
          and (main_win_config.row[false] or main_win_config.row[1] or 0)
        or (main_win_config.row or 0)
      local main_col = type(main_win_config.col) == "table"
          and (main_win_config.col[false] or main_win_config.col[1] or 0)
        or (main_win_config.col or 0)
      local main_width = main_win_config.width
      local main_height = main_win_config.height

      -- Create header buffer with buttons and blank line
      local doc_header_buf = vim.api.nvim_create_buf(false, true)
      vim.bo[doc_header_buf].bufhidden = "wipe"
      vim.api.nvim_buf_set_lines(doc_header_buf, 0, -1, false, { "", "" })

      -- Render buttons using the reusable function
      local doc_buttons = {
        { "Back", "q" },
        { "Copy URL", "y" },
        { "Open", "o" },
        { "Add TODO", "a" },
      }
      render_button_row(doc_header_buf, 0, doc_buttons)

      -- Header window (non-scrollable, 2 lines)
      local doc_header_win = vim.api.nvim_open_win(doc_header_buf, false, {
        relative = "editor",
        row = main_row + 4,
        col = main_col + 1,
        width = main_width - 2,
        height = 2,
        style = "minimal",
        border = { "╭", "─", "╮", "│", "", "", "", "│" }, -- Top and sides only
        title = " " .. doc_filename .. " ",
        title_pos = "center",
      })
      ui_state.doc_header_win = doc_header_win

      -- Dim the main header buttons while doc viewer is open
      M.render_header(true)

      -- Content window (scrollable, with line numbers)
      -- Note: Don't use style="minimal" as it interferes with statuscol/ufo
      local doc_win = vim.api.nvim_open_win(doc_buf, true, {
        relative = "editor",
        row = main_row + 7, -- Below header (6 + 2 lines + 1 for border)
        col = main_col + 1,
        width = main_width - 2,
        height = main_height - 11, -- Adjust for header and borders
        border = { "", "", "", "│", "╯", "─", "╰", "│" }, -- Bottom and sides only
      })
      ui_state.doc_viewer_win = doc_win

      -- Set window options (instead of style="minimal")
      vim.wo[doc_win].cursorline = false
      vim.wo[doc_win].cursorcolumn = false
      vim.wo[doc_win].spell = false
      vim.wo[doc_win].list = false
      vim.wo[doc_win].wrap = true
      vim.wo[doc_win].number = true
      vim.wo[doc_win].relativenumber = false

      -- Trigger FileType and BufWinEnter to allow plugins like statuscol and ufo to attach
      vim.api.nvim_exec_autocmds("FileType", { buffer = doc_buf })
      vim.api.nvim_exec_autocmds("BufWinEnter", { buffer = doc_buf })

      -- Set up keymaps for doc viewer
      local keymap_opts = { buffer = doc_buf, noremap = true, silent = true }

      -- Helper to close all maintainer windows
      local function close_all_maintainer_windows()
        -- Close the header window
        if ui_state.doc_header_win and vim.api.nvim_win_is_valid(ui_state.doc_header_win) then
          vim.api.nvim_win_close(ui_state.doc_header_win, true)
        end
        ui_state.doc_header_win = nil

        -- Close the doc viewer window
        if ui_state.doc_viewer_win and vim.api.nvim_win_is_valid(ui_state.doc_viewer_win) then
          vim.api.nvim_win_close(ui_state.doc_viewer_win, true)
        end
        ui_state.doc_viewer_win = nil

        -- Delete the doc buffer
        if doc_buf and vim.api.nvim_buf_is_valid(doc_buf) then
          vim.api.nvim_buf_delete(doc_buf, { force = true })
        end
        ui_state.doc_viewer_buf = nil

        -- Close main maintainer window
        M.close()
      end

      -- Close doc viewer and return to maintainer
      local function close_doc_viewer()
        -- Close the header window
        if ui_state.doc_header_win and vim.api.nvim_win_is_valid(ui_state.doc_header_win) then
          vim.api.nvim_win_close(ui_state.doc_header_win, true)
        end
        ui_state.doc_header_win = nil

        -- Close the doc viewer window
        if ui_state.doc_viewer_win and vim.api.nvim_win_is_valid(ui_state.doc_viewer_win) then
          vim.api.nvim_win_close(ui_state.doc_viewer_win, true)
        end
        ui_state.doc_viewer_win = nil

        -- Delete the doc buffer
        if doc_buf and vim.api.nvim_buf_is_valid(doc_buf) then
          vim.api.nvim_buf_delete(doc_buf, { force = true })
        end
        ui_state.doc_viewer_buf = nil

        -- Restore main header button highlights
        M.render_header(false)

        -- Focus back on the main maintainer window
        if ui_state.win and vim.api.nvim_win_is_valid(ui_state.win) then
          vim.api.nvim_set_current_win(ui_state.win)
        end
      end

      -- Back keymaps
      vim.keymap.set("n", "q", close_doc_viewer, vim.tbl_extend("force", keymap_opts, { desc = "Close doc viewer" }))
      vim.keymap.set("n", "<BS>", close_doc_viewer, vim.tbl_extend("force", keymap_opts, { desc = "Close doc viewer" }))
      vim.keymap.set(
        "n",
        "<Esc>",
        close_doc_viewer,
        vim.tbl_extend("force", keymap_opts, { desc = "Close doc viewer" })
      )

      -- Copy URL (y) - copy public GitHub URL to clipboard
      vim.keymap.set("n", "y", function()
        local github_url = plugin.url:gsub("%.git$", "") .. "/blob/main/" .. doc_filename
        vim.fn.setreg("+", github_url)
        vim.fn.setreg('"', github_url)
        vim.notify("[maintainer.nvim]: Copied URL to clipboard: " .. github_url, vim.log.levels.INFO)
      end, vim.tbl_extend("force", keymap_opts, { desc = "Copy GitHub URL" }))

      -- Open (o) - edit file in original window, clone if needed
      vim.keymap.set("n", "o", function()
        local function open_file(filepath)
          local prev_win = ui_state.previous_win
          close_all_maintainer_windows()
          if prev_win and vim.api.nvim_win_is_valid(prev_win) then
            vim.api.nvim_set_current_win(prev_win)
          end
          vim.cmd("edit " .. vim.fn.fnameescape(filepath))
        end

        -- Check if dev copy exists
        if plugin.dev_exists and plugin.dev_dir then
          local filepath = plugin.dev_dir .. "/" .. doc_filename
          open_file(filepath)
        elseif plugin.lazy_dir and vim.fn.isdirectory(plugin.lazy_dir) == 1 then
          -- Use lazy dir if no dev copy
          local filepath = plugin.lazy_dir .. "/" .. doc_filename
          open_file(filepath)
        else
          -- Need to clone first
          vim.notify("[maintainer.nvim]: Cloning " .. plugin.name .. " to dev directory...", vim.log.levels.INFO)
          Plugins.clone_to_dev(plugin.name, function(success, message)
            if success then
              -- Refresh plugin data to get the new dev_dir
              Plugins.refresh()
              local updated_plugin = Plugins.get(plugin.name)
              if updated_plugin and updated_plugin.dev_dir then
                local filepath = updated_plugin.dev_dir .. "/" .. doc_filename
                vim.schedule(function()
                  open_file(filepath)
                end)
              else
                vim.notify("[maintainer.nvim]: Clone succeeded but couldn't find dev directory", vim.log.levels.ERROR)
              end
            else
              vim.notify("[maintainer.nvim]: " .. (message or "Clone failed"), vim.log.levels.ERROR)
            end
          end)
        end
      end, vim.tbl_extend("force", keymap_opts, { desc = "Open file in editor" }))

      -- Add TODO (a) - add todo prefilled with filename
      vim.keymap.set("n", "a", function()
        vim.ui.input({ prompt = "New todo: ", default = doc_filename .. " - " }, function(input)
          if input and input ~= "" then
            State.add_todo(plugin.name, input)
            M.render() -- Refresh the main maintainer view
            vim.notify("[maintainer.nvim]: Added TODO for " .. plugin.name, vim.log.levels.INFO)
          end
        end)
      end, vim.tbl_extend("force", keymap_opts, { desc = "Add TODO" }))
    end)
  end

  -- View README
  map("R", function()
    if ui_state.view == "detail" and ui_state.selected_plugin then
      local plugin = Plugins.get(ui_state.selected_plugin)
      if plugin then
        view_doc("readme", plugin.has_readme)
      end
    end
  end, "View README")

  -- View CHANGELOG
  map("C", function()
    if ui_state.view == "detail" and ui_state.selected_plugin then
      local plugin = Plugins.get(ui_state.selected_plugin)
      if plugin then
        view_doc("changelog", plugin.has_changelog)
      end
    end
  end, "View CHANGELOG")

  -- View LICENSE
  map("L", function()
    if ui_state.view == "detail" and ui_state.selected_plugin then
      local plugin = Plugins.get(ui_state.selected_plugin)
      if plugin then
        view_doc("license", plugin.has_license)
      end
    end
  end, "View LICENSE")

  -- Sort cycling (s) - only in list view
  map("s", function()
    if ui_state.view == "list" then
      -- Cycle through sort modes: name -> updated -> todos -> name
      if ui_state.sort_by == "name" then
        ui_state.sort_by = "updated"
      elseif ui_state.sort_by == "updated" then
        ui_state.sort_by = "todos"
      else
        ui_state.sort_by = "name"
      end
      M.render()
    end
  end, "Cycle sort mode")

  -- Reverse sort (S) - only in list view
  map("S", function()
    if ui_state.view == "list" then
      ui_state.sort_ascending = not ui_state.sort_ascending
      M.render()
    end
  end, "Reverse sort direction")
end

---Calculate the display width of a string (accounting for Unicode)
---@param str string
---@return number
local function display_width(str)
  return vim.fn.strdisplaywidth(str)
end

---Pad a string to a target display width
---@param str string
---@param target_width number
---@return string
local function pad_to_width(str, target_width)
  local current_width = display_width(str)
  if current_width >= target_width then
    return str
  end
  return str .. string.rep(" ", target_width - current_width)
end

---Format a version with optional ahead/behind indicator
---@param version string|nil Version or commit SHA
---@param behind number|nil Commits behind remote
---@param ahead number|nil Commits ahead of remote
---@param max_len? number Max length for version part
---@param col_width? number Target column width for padding
---@return string formatted version with indicator, padded to col_width
local function fmt_version_with_indicator(version, behind, ahead, max_len, col_width)
  max_len = max_len or 8
  col_width = col_width or 16

  if not version then
    return pad_to_width("-", col_width)
  end

  -- Truncate version if needed
  local ver = version
  if #ver > max_len then
    ver = ver:sub(1, max_len)
  end

  -- Add indicator if we have ahead/behind info
  local result
  if behind and behind > 0 then
    result = ver .. "(↓" .. behind .. ")"
  elseif ahead and ahead > 0 then
    result = ver .. "(↑" .. ahead .. ")"
  else
    result = ver
  end

  -- Pad to target column width based on display width
  return pad_to_width(result, col_width)
end

---Get todo count for a plugin
---@param plugin_name string
---@return number total
---@return number done
local function get_todo_counts(plugin_name)
  local todos = State.get_todos(plugin_name)
  local total = #todos
  local done = 0
  for _, todo in ipairs(todos) do
    if todo.done then
      done = done + 1
    end
  end
  return total, done
end

---Calculate days ago from a date string (YYYY-MM-DD format)
---@param date_str string|nil
---@return number|nil days
local function days_ago(date_str)
  if not date_str then
    return nil
  end

  local year, month, day = date_str:match("(%d+)-(%d+)-(%d+)")
  if not year then
    return nil
  end

  local then_time = os.time({ year = tonumber(year), month = tonumber(month), day = tonumber(day) })
  local now_time = os.time()
  local diff_seconds = now_time - then_time
  local diff_days = math.floor(diff_seconds / (24 * 60 * 60))

  return diff_days
end

---Format days ago as human-readable string
---@param date_str string|nil
---@return string
local function format_last_updated(date_str)
  local days = days_ago(date_str)
  if days == nil then
    return "-"
  elseif days == 0 then
    return "Today"
  elseif days == 1 then
    return "Yesterday"
  elseif days >= 200 then
    local years = days / 365.0
    return string.format("%.1f years ago", years)
  else
    return days .. " days ago"
  end
end

---Check if a plugin is active/enabled in lazy.nvim
---@param plugin_name string
---@return boolean
local function is_plugin_active(plugin_name)
  local ok, lazy_config = pcall(require, "lazy.core.config")
  if not ok then
    -- Can't check lazy config, assume active
    return true
  end

  local lazy_plugin = lazy_config.plugins[plugin_name]
  if not lazy_plugin then
    -- Plugin not in lazy config (maybe dev-only or different source), assume active
    return true
  end

  -- Only return false if plugin is explicitly disabled
  if lazy_plugin.enabled == false then
    return false
  end

  -- Also check if enabled is a function that returned false
  if lazy_plugin._.cond == false then
    return false
  end

  return true
end

---Render the list view
---@return string[]
---@return table[] highlights
local function render_list_view()
  local lines = {}
  local highlights = {}
  local plugins = Plugins.get_maintained()
  local is_fetching = Plugins.is_fetching()

  -- Calculate totals for header
  local plugin_count = vim.tbl_count(plugins)
  local total_outstanding = 0
  for name, _ in pairs(plugins) do
    local todo_total, todo_done = get_todo_counts(name)
    total_outstanding = total_outstanding + (todo_total - todo_done)
  end

  -- Header
  local title = "  " .. plugin_count .. " Maintained Plugins"
  if total_outstanding > 0 then
    title = title .. " (" .. total_outstanding .. " outstanding TODOs)"
  end
  if is_fetching then
    title = title .. "  (fetching remote...)"
  end
  table.insert(lines, title)
  table.insert(lines, "  " .. string.rep("─", 100))
  table.insert(lines, "")

  -- Column headers with sort indicator
  -- Arrow: ↓ for descending (Z-A, newest first), ↑ for ascending (A-Z, oldest first)
  local sort_arrow = ui_state.sort_ascending and "↑" or "↓"

  local function col_header(name, col_width, sort_key)
    local text = name
    if ui_state.sort_by == sort_key then
      text = name .. " " .. sort_arrow
    end
    return pad_to_width(text, col_width)
  end

  local header = "  "
    .. col_header("Plugin", COLUMNS.plugin, "name")
    .. " "
    .. pad_to_width("Mode", COLUMNS.mode)
    .. " "
    .. pad_to_width("Remote", COLUMNS.remote)
    .. " "
    .. pad_to_width("Lazy", COLUMNS.lazy)
    .. " "
    .. pad_to_width("Dev", COLUMNS.dev)
    .. " "
    .. col_header("TODOs", COLUMNS.todos, "todos")
    .. " "
    .. (ui_state.sort_by == "updated" and ("Last Updated " .. sort_arrow) or "Last Updated")
  table.insert(lines, header)
  table.insert(lines, "  " .. string.rep("─", 100))

  ui_state.plugin_lines = {}

  -- Sort plugins based on current sort settings
  local sorted_names = vim.tbl_keys(plugins)

  if ui_state.sort_by == "name" then
    table.sort(sorted_names, function(a, b)
      -- For name sort, descending (default) = A-Z, ascending = Z-A
      if ui_state.sort_ascending then
        return a:lower() > b:lower()
      else
        return a:lower() < b:lower()
      end
    end)
  elseif ui_state.sort_by == "updated" then
    table.sort(sorted_names, function(a, b)
      local days_a = days_ago(plugins[a].remote_date) or 99999
      local days_b = days_ago(plugins[b].remote_date) or 99999
      if ui_state.sort_ascending then
        -- Ascending = oldest first (more days ago)
        return days_a > days_b
      else
        -- Descending = newest first (fewer days ago)
        return days_a < days_b
      end
    end)
  elseif ui_state.sort_by == "todos" then
    table.sort(sorted_names, function(a, b)
      local todos_a = get_todo_counts(a) - select(2, get_todo_counts(a))
      local todos_b = get_todo_counts(b) - select(2, get_todo_counts(b))
      if ui_state.sort_ascending then
        return todos_a < todos_b
      else
        return todos_a > todos_b
      end
    end)
  end

  for _, name in ipairs(sorted_names) do
    local plugin = plugins[name]
    local mode = plugin.dev_mode and "[DEV]" or "[LAZY]"

    -- Lazy version: can only be behind remote
    local lazy_ver = fmt_version_with_indicator(
      plugin.lazy_version,
      plugin.lazy_behind,
      nil, -- lazy can't be ahead
      COLUMNS.version_max_len,
      COLUMNS.lazy
    )

    -- Dev version: can be ahead or behind remote
    local dev_ver = fmt_version_with_indicator(
      plugin.dev_version,
      plugin.dev_behind,
      plugin.dev_ahead,
      COLUMNS.version_max_len,
      COLUMNS.dev
    )

    -- Remote: show tag if available, otherwise commit SHA (this is the source of truth)
    local remote_ver = plugin.latest_version or plugin.remote_commit
    if not plugin.remote_fetched then
      remote_ver = "(fetching...)"
    elseif not remote_ver then
      remote_ver = "-"
    end
    remote_ver = pad_to_width(remote_ver, COLUMNS.remote)

    -- Outstanding TODO count
    local todo_total, todo_done = get_todo_counts(name)
    local outstanding = todo_total - todo_done
    local todo_str = "-"
    if outstanding > 0 then
      todo_str = tostring(outstanding)
    end
    todo_str = pad_to_width(todo_str, COLUMNS.todos)

    local line_num = #lines + 1
    ui_state.plugin_lines[line_num] = name

    local display_name = name
    if #display_name > COLUMNS.plugin then
      display_name = display_name:sub(1, COLUMNS.plugin - 1) .. "…"
    end
    display_name = pad_to_width(display_name, COLUMNS.plugin)

    local mode_padded = pad_to_width(mode, COLUMNS.mode)

    -- Last updated from remote
    local updated_str = format_last_updated(plugin.remote_date)
    if not plugin.remote_fetched then
      updated_str = "-"
    end
    local line = "  "
      .. display_name
      .. " "
      .. mode_padded
      .. " "
      .. remote_ver
      .. " "
      .. lazy_ver
      .. " "
      .. dev_ver
      .. " "
      .. todo_str
      .. " "
      .. updated_str
    table.insert(lines, line)

    -- Track highlights for version indicators and todo counts
    local hl_info = {
      line = line_num,
      lazy_behind = plugin.lazy_behind,
      dev_behind = plugin.dev_behind,
      dev_ahead = plugin.dev_ahead,
      has_outstanding_todos = outstanding > 0,
      days_since_update = days_ago(plugin.remote_date),
      updated_str = updated_str,
    }
    table.insert(highlights, hl_info)
  end

  if vim.tbl_count(plugins) == 0 then
    table.insert(lines, "")
    table.insert(lines, "  No maintained plugins found.")
    table.insert(lines, "  Make sure github_username is configured correctly.")
  end

  table.insert(lines, "")

  return lines, highlights
end

---Render the detail view
---@return string[]
local function render_detail_view()
  local lines = {}
  local plugin = Plugins.get(ui_state.selected_plugin)
  ui_state.todo_lines = {}

  if not plugin then
    table.insert(lines, "  Plugin not found")
    return lines
  end

  -- Header
  table.insert(lines, "  " .. plugin.name)
  table.insert(lines, "  " .. string.rep("─", 60))
  table.insert(lines, "  " .. (plugin.url or ""))
  if plugin.description and plugin.description ~= "" then
    table.insert(lines, "  " .. plugin.description)
  end
  table.insert(lines, "")

  -- Status section
  table.insert(lines, "  Status:")

  -- Helper to pad label to consistent width for alignment
  local function status_line(label, value)
    local padded_label = label .. string.rep(" ", 18 - #label)
    return "    " .. padded_label .. " " .. value
  end

  -- Active status
  local is_active = is_plugin_active(plugin.name)
  local active_str = is_active and "yes" or "no"
  local using_str = plugin.dev_mode and "Dev" or "Lazy"
  table.insert(lines, status_line("Active:", active_str .. " (Using " .. using_str .. " Installation)"))

  -- Remote (source of truth) with days ago - second row
  local remote_sha = plugin.latest_version or plugin.remote_commit or "(fetching...)"
  local days = days_ago(plugin.last_updated)
  local days_str = ""
  if days then
    if days == 0 then
      days_str = " (last updated today)"
    elseif days == 1 then
      days_str = " (last updated 1 day ago)"
    else
      days_str = " (last updated " .. days .. " days ago)"
    end
  end
  table.insert(lines, status_line("Remote:", remote_sha .. days_str))

  -- Lazy installation info
  local lazy_exists_str = plugin.lazy_installed and "yes" or "no"
  local lazy_version_str = plugin.lazy_version or "n/a"
  local lazy_status = ""
  if plugin.lazy_installed then
    if plugin.lazy_behind and plugin.lazy_behind > 0 then
      lazy_status = " (↓" .. plugin.lazy_behind .. " behind remote)"
    elseif plugin.remote_fetched then
      lazy_status = " (synced)"
    end
  end
  table.insert(lines, status_line("Lazy Installation:", lazy_exists_str .. " - " .. lazy_version_str .. lazy_status))

  -- Dev installation info
  local dev_exists_str = plugin.dev_exists and "yes" or "no"
  local dev_version_str = plugin.dev_version or "n/a"
  local dev_status = ""
  if plugin.dev_exists then
    if plugin.dev_ahead and plugin.dev_ahead > 0 then
      dev_status = " (↑" .. plugin.dev_ahead .. " ahead of remote)"
    elseif plugin.dev_behind and plugin.dev_behind > 0 then
      dev_status = " (↓" .. plugin.dev_behind .. " behind remote)"
    elseif plugin.remote_fetched then
      dev_status = " (synced)"
    end
  end
  table.insert(lines, status_line("Dev Installation:", dev_exists_str .. " - " .. dev_version_str .. dev_status))

  -- Dev branch and dirty status
  if plugin.dev_branch then
    table.insert(lines, status_line("Dev Branch:", plugin.dev_branch))
  end
  if plugin.dev_dirty and plugin.dev_dirty > 0 then
    table.insert(lines, status_line("Uncommitted:", plugin.dev_dirty .. " files"))
  end
  table.insert(lines, "")

  -- Docs section
  table.insert(lines, "  Docs:")
  local readme_str = plugin.has_readme and "yes" or "no"
  local readme_hint = plugin.has_readme and " (R to view)" or ""
  table.insert(lines, status_line("Has README?:", readme_str .. readme_hint))

  local changelog_str = plugin.has_changelog and "yes" or "no"
  local changelog_hint = plugin.has_changelog and " (C to view)" or ""
  table.insert(lines, status_line("Has CHANGELOG?:", changelog_str .. changelog_hint))

  local license_str = plugin.has_license and "yes" or "no"
  local license_hint = plugin.has_license and " (L to view)" or ""
  table.insert(lines, status_line("Has LICENSE?:", license_str .. license_hint))
  table.insert(lines, "")

  -- Last activity
  local activity = State.get_activity(plugin.name)
  table.insert(lines, "  Last Activity:")
  if activity then
    table.insert(lines, "    " .. activity.description)
    table.insert(lines, "    Branch: " .. activity.branch)
    table.insert(lines, "    When:   " .. os.date("%Y-%m-%d %H:%M", activity.timestamp))
  else
    table.insert(lines, "    (no recorded activity)")
  end
  table.insert(lines, "")

  -- Todos
  local todos = State.get_todos(plugin.name)
  table.insert(lines, "  Todos:")
  if #todos > 0 then
    for _, todo in ipairs(todos) do
      local checkbox = todo.done and "[x]" or "[ ]"
      table.insert(lines, "    " .. checkbox .. " " .. todo.text)
      ui_state.todo_lines[#lines] = todo.id
    end
  else
    table.insert(lines, "    (no todos)")
  end
  table.insert(lines, "")

  return lines
end

---Render the current view
function M.render()
  if not M.is_open() then
    return
  end

  local lines, extra_highlights
  if ui_state.view == "list" then
    lines, extra_highlights = render_list_view()
  else
    lines = render_detail_view()
    extra_highlights = {}
  end

  vim.bo[ui_state.buf].modifiable = true
  vim.api.nvim_buf_set_lines(ui_state.buf, 0, -1, false, lines)
  vim.bo[ui_state.buf].modifiable = false

  -- Update header buttons based on current view
  M.render_header()

  -- Apply highlights
  vim.api.nvim_buf_clear_namespace(ui_state.buf, ns_id, 0, -1)

  for i, line in ipairs(lines) do
    -- Highlight headers
    if line:match("^  %d+ Maintained Plugins") or line:match("^  [%w_%-%.]+%.nvim$") then
      vim.api.nvim_buf_add_highlight(ui_state.buf, ns_id, "Title", i - 1, 0, -1)
      -- Also highlight "(X outstanding TODOs)" part with WarningMsg
      local todo_start, todo_end = line:find("%(%d+ outstanding TODOs%)")
      if todo_start then
        vim.api.nvim_buf_add_highlight(ui_state.buf, ns_id, "WarningMsg", i - 1, todo_start - 1, todo_end)
      end
    -- Highlight column headers (use flexible pattern to account for sort arrows)
    elseif line:match("^  Plugin.*Mode.*Remote.*Lazy.*Dev.*TODOs.*Last Updated") then
      vim.api.nvim_buf_add_highlight(ui_state.buf, ns_id, "Label", i - 1, 0, -1)
      -- Highlight the sorted column header with FloatTitle
      -- Try both arrow directions since Lua patterns don't support UTF-8 character classes
      local sort_start, sort_end
      if ui_state.sort_by == "name" then
        sort_start, sort_end = line:find("Plugin%s*↑")
        if not sort_start then
          sort_start, sort_end = line:find("Plugin%s*↓")
        end
      elseif ui_state.sort_by == "updated" then
        sort_start, sort_end = line:find("Last Updated%s*↑")
        if not sort_start then
          sort_start, sort_end = line:find("Last Updated%s*↓")
        end
      elseif ui_state.sort_by == "todos" then
        sort_start, sort_end = line:find("TODOs%s*↑")
        if not sort_start then
          sort_start, sort_end = line:find("TODOs%s*↓")
        end
      end
      if sort_start then
        vim.api.nvim_buf_add_highlight(ui_state.buf, ns_id, "FloatTitle", i - 1, sort_start - 1, sort_end)
      end
    -- Highlight section headers in detail view
    elseif
      line:match("^  %w+:$")
      or line:match("^  Directories:")
      or line:match("^  Versions:")
      or line:match("^  Status:")
      or line:match("^  Todos:")
      or line:match("^  Last Activity:")
    then
      vim.api.nvim_buf_add_highlight(ui_state.buf, ns_id, "Label", i - 1, 0, -1)
    -- Highlight [DEV] tags
    elseif line:match("%[DEV%]") then
      local start_col = line:find("%[DEV%]")
      if start_col then
        vim.api.nvim_buf_add_highlight(ui_state.buf, ns_id, "FloatTitle", i - 1, start_col - 1, start_col + 4)
      end
    end
  end

  -- Apply highlights for version indicators in list view
  -- We highlight the entire version+indicator chunk (e.g., "v1.1.0(↓2)")
  for _, hl in ipairs(extra_highlights or {}) do
    local line = lines[hl.line]
    if line then
      -- Find and highlight version+down arrow chunks (behind) in yellow/warning
      -- Pattern: version string (with dots/hyphens) followed by (↓number)
      local pos = 1
      while pos <= #line do
        -- Look for pattern like "v1.1.0(↓2)" or "abc1234(↓3)"
        local ver_start, ver_end = line:find("[%w%.%-]+%(↓%d+%)", pos)
        if ver_start then
          vim.api.nvim_buf_add_highlight(ui_state.buf, ns_id, "WarningMsg", hl.line - 1, ver_start - 1, ver_end)
          pos = ver_end + 1
        else
          break
        end
      end

      -- Find and highlight version+up arrow chunks (ahead) in hint color
      pos = 1
      while pos <= #line do
        local ver_start, ver_end = line:find("[%w%.%-]+%(↑%d+%)", pos)
        if ver_start then
          vim.api.nvim_buf_add_highlight(ui_state.buf, ns_id, "DiagnosticHint", hl.line - 1, ver_start - 1, ver_end)
          pos = ver_end + 1
        else
          break
        end
      end

      -- Highlight outstanding TODO count with FloatTitle
      if hl.has_outstanding_todos then
        -- Find the TODO count (digit(s) followed by spaces before Updated column)
        -- Pattern: look for a standalone number that's not part of a version
        local todo_start, todo_end = line:find("%s(%d+)%s+%w")
        if todo_start then
          -- Highlight just the number, not the surrounding spaces
          vim.api.nvim_buf_add_highlight(ui_state.buf, ns_id, "FloatTitle", hl.line - 1, todo_start, todo_end - 2)
        end
      end

      -- Highlight standalone "-" characters (empty values) with Comment
      pos = 1
      while pos <= #line do
        -- Match "-" that has space before it and space or end-of-line after
        local dash_start, _ = line:find("%s%-[%s]?", pos)
        if dash_start then
          -- Check if it's a standalone dash (next char is space or end of line)
          local next_char = line:sub(dash_start + 2, dash_start + 2)
          if next_char == "" or next_char == " " then
            -- Highlight just the dash, not the spaces
            vim.api.nvim_buf_add_highlight(ui_state.buf, ns_id, "Comment", hl.line - 1, dash_start, dash_start + 1)
          end
          pos = dash_start + 2
        else
          break
        end
      end

      -- Highlight Updated column based on age
      if hl.days_since_update then
        local days = hl.days_since_update
        local hl_group
        local pattern
        local uses_years = hl.updated_str and hl.updated_str:match("years")

        if uses_years then
          -- Using years format (>= 200 days)
          local years = days / 365.0
          if years < 1 then
            hl_group = "ErrorMsg" -- Red for < 1 year
          else
            hl_group = "Statement" -- Statement for >= 1 year
          end
          -- Match the full string including "ago"
          pattern = "[%d%.]+%s*years%s*ago"
        else
          -- Using days format
          if days <= 60 then
            hl_group = "String" -- Green for recent
          else
            hl_group = "WarningMsg" -- Yellow for > 60 days
          end
          -- Match "X days ago" or "Today" or "Yesterday"
          if hl.updated_str and hl.updated_str:match("Today") then
            pattern = "Today"
            hl_group = "String"
          elseif hl.updated_str and hl.updated_str:match("Yesterday") then
            pattern = "Yesterday"
            hl_group = "String"
          else
            pattern = "%d+%s*days%s*ago"
          end
        end

        if pattern then
          local upd_start, upd_end = line:find(pattern)
          if upd_start then
            vim.api.nvim_buf_add_highlight(ui_state.buf, ns_id, hl_group, hl.line - 1, upd_start - 1, upd_end)
          end
        end
      end
    end
  end

  -- Apply highlights for detail view
  if ui_state.view == "detail" then
    for i, line in ipairs(lines) do
      -- Highlight URL line with DiagnosticHint (line that starts with http or git@)
      if line:match("^  https?://") or line:match("^  git@") then
        vim.api.nvim_buf_add_highlight(ui_state.buf, ns_id, "DiagnosticHint", i - 1, 2, -1)
      end

      -- Highlight all "yes" in green (String) and all "no" in red
      local search_start = 1
      while true do
        local yes_start, yes_end = line:find("yes", search_start)
        if yes_start then
          vim.api.nvim_buf_add_highlight(ui_state.buf, ns_id, "String", i - 1, yes_start - 1, yes_end)
          search_start = yes_end + 1
        else
          break
        end
      end
      search_start = 1
      while true do
        local no_start, no_end = line:find("no", search_start)
        if no_start then
          -- Make sure it's a standalone "no" (not part of another word like "now" or "node")
          local before = no_start > 1 and line:sub(no_start - 1, no_start - 1) or " "
          local after = no_end < #line and line:sub(no_end + 1, no_end + 1) or " "
          if not before:match("%w") and not after:match("%w") then
            vim.api.nvim_buf_add_highlight(ui_state.buf, ns_id, "DiagnosticError", i - 1, no_start - 1, no_end)
          end
          search_start = no_end + 1
        else
          break
        end
      end

      -- Highlight keymap hints in Docs section with Comment
      local hint_start, hint_end = line:find("%([RLC] to view%)")
      if hint_start then
        vim.api.nvim_buf_add_highlight(ui_state.buf, ns_id, "Comment", i - 1, hint_start - 1, hint_end)
      end

      -- Find and highlight version + behind indicator (yellow/warning)
      local behind_start, behind_end = line:find("[%w%.%-]+%s*%(↓%d+ behind remote%)")
      if behind_start then
        vim.api.nvim_buf_add_highlight(ui_state.buf, ns_id, "WarningMsg", i - 1, behind_start - 1, behind_end)
      end

      -- Find and highlight version + ahead indicator (blue/hint)
      local ahead_start, ahead_end = line:find("[%w%.%-]+%s*%(↑%d+ ahead of remote%)")
      if ahead_start then
        vim.api.nvim_buf_add_highlight(ui_state.buf, ns_id, "DiagnosticHint", i - 1, ahead_start - 1, ahead_end)
      end

      -- Find and highlight version + synced indicator (green/String)
      local synced_start, synced_end = line:find("[%w%.%-]+%s*%(synced%)")
      if synced_start then
        vim.api.nvim_buf_add_highlight(ui_state.buf, ns_id, "String", i - 1, synced_start - 1, synced_end)
      end
    end
  end
end

---Open the maintainer UI
function M.open()
  if M.is_open() then
    vim.api.nvim_set_current_win(ui_state.win)
    return
  end

  -- Save the current window before opening TUI
  ui_state.previous_win = vim.api.nvim_get_current_win()

  -- Refresh plugins data
  Plugins.refresh()

  ui_state.buf, ui_state.win, ui_state.header_buf, ui_state.header_win = create_window()
  ui_state.view = "list"
  ui_state.selected_plugin = nil

  setup_keymaps(ui_state.buf)
  M.render()
  M.render_header()

  -- Position cursor on first plugin
  local first_plugin_line = nil
  for line_num, _ in pairs(ui_state.plugin_lines) do
    if not first_plugin_line or line_num < first_plugin_line then
      first_plugin_line = line_num
    end
  end
  if first_plugin_line then
    vim.api.nvim_win_set_cursor(ui_state.win, { first_plugin_line, 0 })
  end

  -- Set up autocmd to constrain cursor to plugin lines in list view
  vim.api.nvim_create_autocmd("CursorMoved", {
    buffer = ui_state.buf,
    callback = function()
      if ui_state.view ~= "list" then
        return
      end

      local current_line = vim.fn.line(".")
      -- If current line is a plugin line, nothing to do
      if ui_state.plugin_lines[current_line] then
        return
      end

      -- Find the nearest plugin line
      local plugin_lines_sorted = {}
      for line_num, _ in pairs(ui_state.plugin_lines) do
        table.insert(plugin_lines_sorted, line_num)
      end
      table.sort(plugin_lines_sorted)

      if #plugin_lines_sorted == 0 then
        return
      end

      -- Find closest plugin line
      local closest_line = plugin_lines_sorted[1]
      local min_distance = math.abs(current_line - closest_line)
      for _, line_num in ipairs(plugin_lines_sorted) do
        local distance = math.abs(current_line - line_num)
        if distance < min_distance then
          min_distance = distance
          closest_line = line_num
        end
      end

      vim.api.nvim_win_set_cursor(ui_state.win, { closest_line, 0 })
    end,
  })
end

---Render the header button row based on current view
---@param dimmed boolean|nil If true, render with dimmed/Comment highlights
function M.render_header(dimmed)
  if not ui_state.header_buf or not vim.api.nvim_buf_is_valid(ui_state.header_buf) then
    return
  end

  local buttons
  if ui_state.view == "list" then
    buttons = {
      { "Close", "q" },
      { "Refresh", "r" },
      { "Sort", "s" },
      { "Reverse", "S" },
      { "Toggle Dev", "D" },
      { "Open Dev", "o" },
      { "Open Lazy", "O" },
      { "Details", "Enter" },
    }
  else
    buttons = {
      { "Back", "BS" },
      { "Toggle Dev", "D" },
      { "Add TODO", "a" },
      { "Done/Delete TODO", "x/d" },
      { "Open Dev", "o" },
      { "Open Lazy", "O" },
      { "Docs", "R/C/L" },
      { "Refresh", "r" },
    }
  end

  -- Set blank line first, then button row
  vim.bo[ui_state.header_buf].modifiable = true
  vim.api.nvim_buf_set_lines(ui_state.header_buf, 0, -1, false, { "", "" })
  render_button_row(ui_state.header_buf, 0, buttons, nil, dimmed)
  vim.bo[ui_state.header_buf].modifiable = false
end

---Close the maintainer UI
function M.close()
  -- Clean up doc header window if open
  if ui_state.doc_header_win and vim.api.nvim_win_is_valid(ui_state.doc_header_win) then
    vim.api.nvim_win_close(ui_state.doc_header_win, true)
  end
  ui_state.doc_header_win = nil

  -- Clean up doc viewer window if open
  if ui_state.doc_viewer_win and vim.api.nvim_win_is_valid(ui_state.doc_viewer_win) then
    vim.api.nvim_win_close(ui_state.doc_viewer_win, true)
  end
  ui_state.doc_viewer_win = nil

  -- Clean up doc viewer buffer if open
  if ui_state.doc_viewer_buf and vim.api.nvim_buf_is_valid(ui_state.doc_viewer_buf) then
    vim.api.nvim_buf_delete(ui_state.doc_viewer_buf, { force = true })
  end
  ui_state.doc_viewer_buf = nil

  -- Clean up main header window if open
  if ui_state.header_win and vim.api.nvim_win_is_valid(ui_state.header_win) then
    vim.api.nvim_win_close(ui_state.header_win, true)
  end
  ui_state.header_win = nil
  ui_state.header_buf = nil

  -- Close main window
  if ui_state.win and vim.api.nvim_win_is_valid(ui_state.win) then
    vim.api.nvim_win_close(ui_state.win, true)
  end

  -- Delete main buffer
  if ui_state.buf and vim.api.nvim_buf_is_valid(ui_state.buf) then
    vim.api.nvim_buf_delete(ui_state.buf, { force = true })
  end

  ui_state.win = nil
  ui_state.buf = nil
end

return M
