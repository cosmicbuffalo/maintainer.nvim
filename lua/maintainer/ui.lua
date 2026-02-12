local M = {}

local Config = require("maintainer.config")
local State = require("maintainer.state")
local Plugins = require("maintainer.plugins")
local Backend = require("maintainer.backend")

---@class MaintainerUIState
---@field buf number|nil Buffer handle
---@field win number|nil Window handle
---@field view "list"|"detail" Current view
---@field selected_plugin string|nil Currently selected plugin
---@field cursor_line number Current cursor line
---@field plugin_lines table<number, string> Line number to plugin name mapping

---@type MaintainerUIState
local ui_state = {
  buf = nil,
  win = nil,
  view = "list",
  selected_plugin = nil,
  cursor_line = 1,
  plugin_lines = {},
  previous_win = nil, -- Window we were in before opening TUI
  doc_viewer_buf = nil, -- Buffer for doc viewer
  doc_viewer_win = nil, -- Window for doc viewer (separate floating window)
  doc_header_win = nil, -- Header window for doc viewer
  header_buf = nil, -- Buffer for main header
  header_win = nil, -- Window for main header
  sort_by = "name", -- see SORT_COLUMNS
  sort_ascending = false, -- false = descending (default: A-Z for name, newest first for updated)
  todo_lines = {}, -- Line number to todo ID mapping (detail view)
  fetch_spinner_timer = nil, -- Timer for animated fetch spinner
  fetch_spinner_frame = 1, -- Current frame index for fetch spinner
}

-- Sort column cycle order (s key cycles through these)
local SORT_COLUMNS = { "name", "todos", "updated", "activity" }
local FETCH_SPINNER_FRAMES = { "⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏" }
local FETCH_SPINNER_INTERVAL_MS = 100

---@return string
local function current_fetch_spinner()
  return FETCH_SPINNER_FRAMES[ui_state.fetch_spinner_frame] or FETCH_SPINNER_FRAMES[1]
end

-- Column width settings for the main table
local COLUMNS = {
  plugin = 22,
  mode = 7,
  remote = 13,
  lazy = 13,
  dev = 13,
  todos = 8,
  updated = 15,
  activity = 15,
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
    table.insert(parts, string.format(" %s (%s) ", label, key))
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
    local button_text = string.format(" %s (%s) ", label, key)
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

-- Define strikethrough highlight group for completed todos
-- Note: strikethrough requires terminal support (most modern terminals like kitty,
-- WezTerm, Alacritty, iTerm2 support it; some older terminals may not)
vim.api.nvim_set_hl(0, "MaintainerStrikethrough", { strikethrough = true })

---Check if UI is open
---@return boolean
function M.is_open()
  return ui_state.win ~= nil and vim.api.nvim_win_is_valid(ui_state.win)
end

---Stop the fetch spinner timer if running
local function stop_fetch_spinner()
  if ui_state.fetch_spinner_timer then
    ui_state.fetch_spinner_timer:stop()
    ui_state.fetch_spinner_timer:close()
    ui_state.fetch_spinner_timer = nil
  end
  ui_state.fetch_spinner_frame = 1
end

---Start the fetch spinner timer if not already running
local function start_fetch_spinner()
  if ui_state.fetch_spinner_timer then
    return
  end

  ui_state.fetch_spinner_frame = 1
  ui_state.fetch_spinner_timer = vim.uv.new_timer()
  ui_state.fetch_spinner_timer:start(FETCH_SPINNER_INTERVAL_MS, FETCH_SPINNER_INTERVAL_MS, vim.schedule_wrap(function()
    if not M.is_open() then
      stop_fetch_spinner()
      return
    end

    if not Plugins.is_fetching() then
      stop_fetch_spinner()
      return
    end

    ui_state.fetch_spinner_frame = (ui_state.fetch_spinner_frame % #FETCH_SPINNER_FRAMES) + 1
    M.render()
  end))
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
  local keymaps = config and config.keymap
  if keymaps == false then
    return
  end
  keymaps = keymaps or {}

  local function map(key, fn, desc)
    if key and key ~= false then
      vim.keymap.set("n", key, fn, { buffer = buf, noremap = true, silent = true, nowait = true, desc = desc })
    end
  end

  map(keymaps.close, function()
    M.close()
  end, "Close maintainer")

  map(keymaps.refresh, function()
    Plugins.refresh() -- This also fetches remote
  end, "Refresh plugins")

  map(keymaps.toggle_dev, function()
    local plugin_name = ui_state.plugin_lines[vim.fn.line(".")]
    if plugin_name then
      require("maintainer").toggle_dev_mode(plugin_name)
      M.render()
    end
  end, "Toggle dev mode")

  map(keymaps.enter, function()
    if ui_state.view == "list" then
      local plugin_name = ui_state.plugin_lines[vim.fn.line(".")]
      if plugin_name then
        ui_state.selected_plugin = plugin_name
        ui_state.view = "detail"
        M.render()
      end
    elseif ui_state.view == "detail" and ui_state.selected_plugin then
      -- Check if cursor is on a todo line
      local todo_id = ui_state.todo_lines and ui_state.todo_lines[vim.fn.line(".")]
      if todo_id then
        State.toggle_todo(ui_state.selected_plugin, todo_id)
        M.render()
      end
    end
  end, "View plugin details / Toggle todo")

  local function go_back()
    if ui_state.view == "detail" then
      ui_state.view = "list"
      ui_state.selected_plugin = nil
      M.render()
    end
  end

  map(keymaps.back, go_back, "Back to list")
  map("-", go_back, "Back to list")
  map("<Esc>", go_back, "Back to list")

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

  -- Get plugin name from current view
  local function get_current_plugin_name()
    if ui_state.view == "detail" then
      return ui_state.selected_plugin
    else
      return ui_state.plugin_lines[vim.fn.line(".")]
    end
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
      local keymap_opts = { buffer = doc_buf, noremap = true, silent = true, nowait = true }

      -- Shared cleanup: close doc viewer windows and buffer
      local function cleanup_doc_viewer()
        if ui_state.doc_header_win and vim.api.nvim_win_is_valid(ui_state.doc_header_win) then
          vim.api.nvim_win_close(ui_state.doc_header_win, true)
        end
        ui_state.doc_header_win = nil

        if ui_state.doc_viewer_win and vim.api.nvim_win_is_valid(ui_state.doc_viewer_win) then
          vim.api.nvim_win_close(ui_state.doc_viewer_win, true)
        end
        ui_state.doc_viewer_win = nil

        if doc_buf and vim.api.nvim_buf_is_valid(doc_buf) then
          vim.api.nvim_buf_delete(doc_buf, { force = true })
        end
        ui_state.doc_viewer_buf = nil
      end

      -- Close everything (doc viewer + main maintainer)
      local function close_all_maintainer_windows()
        cleanup_doc_viewer()
        M.close()
      end

      -- Close doc viewer only, return to maintainer
      local function close_doc_viewer()
        cleanup_doc_viewer()
        M.render_header(false)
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
      -- Cycle through sort columns defined in SORT_COLUMNS
      local current_idx = 1
      for i, col in ipairs(SORT_COLUMNS) do
        if col == ui_state.sort_by then
          current_idx = i
          break
        end
      end
      ui_state.sort_by = SORT_COLUMNS[current_idx % #SORT_COLUMNS + 1]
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

---Create a line builder that tracks byte offsets for highlights
---@return table builder with append(), build(), get_highlights(), pos() methods
local function new_line_builder()
  local parts = {}
  local byte_pos = 0
  local highlights = {}
  return {
    append = function(text, hl_group)
      table.insert(parts, text)
      if hl_group then
        table.insert(highlights, { col_start = byte_pos, col_end = byte_pos + #text, hl_group = hl_group })
      end
      byte_pos = byte_pos + #text
    end,
    build = function() return table.concat(parts) end,
    get_highlights = function() return highlights end,
    pos = function() return byte_pos end,
  }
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

---Get the latest activity timestamp for a plugin
---@param plugin_name string
---@return number|nil timestamp Unix timestamp of most recent activity, or nil
local function get_last_activity_timestamp(plugin_name)
  local activities = State.get_activities(plugin_name)
  if #activities == 0 then
    return nil
  end
  -- Activities are appended chronologically, so last entry is most recent
  return activities[#activities].timestamp
end

---Format a unix timestamp as a human-readable "X days ago" string
---@param timestamp number|nil
---@return string
local function format_last_activity(timestamp)
  if not timestamp then
    return "-"
  end
  local diff_seconds = os.time() - timestamp
  local diff_days = math.floor(diff_seconds / (24 * 60 * 60))
  if diff_days == 0 then
    return "Today"
  elseif diff_days == 1 then
    return "Yesterday"
  elseif diff_days >= 200 then
    local years = diff_days / 365.0
    return string.format("%.1f years ago", years)
  else
    return diff_days .. " days ago"
  end
end

---Calculate days ago from a unix timestamp
---@param timestamp number|nil
---@return number|nil days
local function days_ago_from_timestamp(timestamp)
  if not timestamp then
    return nil
  end
  local diff_seconds = os.time() - timestamp
  return math.floor(diff_seconds / (24 * 60 * 60))
end

---Convert YYYY-MM-DD to unix timestamp at local midnight
---@param date_str string|nil
---@return number|nil
local function date_to_timestamp(date_str)
  if not date_str then
    return nil
  end
  local year, month, day = date_str:match("(%d+)-(%d+)-(%d+)")
  if not year then
    return nil
  end
  return os.time({ year = tonumber(year), month = tonumber(month), day = tonumber(day), hour = 0, min = 0, sec = 0 })
end

---Format a unix timestamp as a relative time string (e.g. "5 minutes ago")
---@param timestamp number Unix timestamp
---@return string
local function format_relative_time(timestamp)
  local diff = os.time() - timestamp
  if diff < 0 then
    diff = 0
  end

  if diff < 60 then
    return "just now"
  elseif diff < 3600 then
    local mins = math.floor(diff / 60)
    return mins == 1 and "1 minute ago" or mins .. " minutes ago"
  elseif diff < 86400 then
    local hours = math.floor(diff / 3600)
    return hours == 1 and "1 hour ago" or hours .. " hours ago"
  elseif diff < 2592000 then -- 30 days
    local days = math.floor(diff / 86400)
    return days == 1 and "1 day ago" or days .. " days ago"
  elseif diff < 31536000 then -- 365 days
    local months = math.floor(diff / 2592000)
    return months == 1 and "1 month ago" or months .. " months ago"
  else
    local years = math.floor(diff / 31536000)
    return years == 1 and "1 year ago" or years .. " years ago"
  end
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
  local outstanding_todos = {}
  local last_activity_timestamps = {}
  local activity_sort_keys = {}

  -- Calculate totals for header
  local plugin_count = vim.tbl_count(plugins)
  local total_outstanding = 0
  for name, _ in pairs(plugins) do
    local todo_total, todo_done = get_todo_counts(name)
    local outstanding = todo_total - todo_done
    outstanding_todos[name] = outstanding
    total_outstanding = total_outstanding + outstanding

    local activity_ts = get_last_activity_timestamp(name)
    last_activity_timestamps[name] = activity_ts

    -- For activity sorting, fall back to "last updated" when no activity is recorded.
    activity_sort_keys[name] = activity_ts or date_to_timestamp(plugins[name].remote_date) or 0
  end

  -- Helper to add a highlight entry for a given line index
  local function add_hl(line_idx, col_start, col_end, hl_group)
    table.insert(highlights, { line = line_idx, col_start = col_start, col_end = col_end, hl_group = hl_group })
  end

  -- Header
  local title_builder = new_line_builder()
  title_builder.append("  " .. plugin_count .. " Maintained Plugins", "Title")
  if total_outstanding > 0 then
    title_builder.append(" (" .. total_outstanding .. " outstanding TODOs)", "WarningMsg")
  end
  if is_fetching then
    local spinner = current_fetch_spinner()
    title_builder.append("  (" .. spinner .. ")", "Title")
  end
  table.insert(lines, title_builder.build())
  local title_line_idx = #lines - 1
  for _, hl in ipairs(title_builder.get_highlights()) do
    add_hl(title_line_idx, hl.col_start, hl.col_end, hl.hl_group)
  end
  table.insert(lines, "  " .. string.rep("─", 100))
  table.insert(lines, "")

  -- Column headers with sort indicator
  -- Arrow: ↓ for descending (Z-A, newest first), ↑ for ascending (A-Z, oldest first)
  local sort_arrow = ui_state.sort_ascending and "↑" or "↓"

  local hdr = new_line_builder()
  hdr.append("  ")
  local hdr_cols = {
    { "Plugin", COLUMNS.plugin, "name" },
    { "Mode", COLUMNS.mode, nil },
    { "Remote", COLUMNS.remote, nil },
    { "Lazy", COLUMNS.lazy, nil },
    { "Dev", COLUMNS.dev, nil },
    { "TODOs", COLUMNS.todos, "todos" },
    { "Last Updated", COLUMNS.updated, "updated" },
    { "Last Activity", nil, "activity" },
  }
  for idx, col_def in ipairs(hdr_cols) do
    if idx > 1 then
      hdr.append(" ")
    end
    local name, width, sort_key = col_def[1], col_def[2], col_def[3]
    local text = name
    local is_sorted = (sort_key and ui_state.sort_by == sort_key)
    if is_sorted then
      text = name .. " " .. sort_arrow
    end
    if width then
      text = pad_to_width(text, width)
    end
    hdr.append(text, is_sorted and "FloatTitle" or nil)
  end
  table.insert(lines, hdr.build())
  local hdr_line_idx = #lines - 1
  -- Apply Label to whole line, then overlay sorted column
  add_hl(hdr_line_idx, 0, -1, "Label")
  for _, hl in ipairs(hdr.get_highlights()) do
    add_hl(hdr_line_idx, hl.col_start, hl.col_end, hl.hl_group)
  end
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
  elseif ui_state.sort_by == "activity" then
    table.sort(sorted_names, function(a, b)
      local ts_a = activity_sort_keys[a] or 0
      local ts_b = activity_sort_keys[b] or 0
      if ui_state.sort_ascending then
        -- Ascending = oldest first (smaller timestamp)
        return ts_a < ts_b
      else
        -- Descending = newest first (larger timestamp)
        return ts_a > ts_b
      end
    end)
  elseif ui_state.sort_by == "todos" then
    table.sort(sorted_names, function(a, b)
      local todos_a = outstanding_todos[a] or 0
      local todos_b = outstanding_todos[b] or 0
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
    local remote_ver
    if is_fetching and not plugin.remote_fetched then
      remote_ver = current_fetch_spinner()
    else
      remote_ver = plugin.latest_version or plugin.remote_commit or "-"
    end
    remote_ver = pad_to_width(remote_ver, COLUMNS.remote)

    -- Outstanding TODO count
    local outstanding = outstanding_todos[name] or 0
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
    updated_str = pad_to_width(updated_str, COLUMNS.updated)

    -- Last activity
    local last_activity_ts = last_activity_timestamps[name]
    local activity_str = format_last_activity(last_activity_ts)

    -- Determine highlight groups for each segment
    local mode_hl = plugin.dev_mode and "FloatTitle" or nil

    local lazy_hl = nil
    if plugin.lazy_behind and plugin.lazy_behind > 0 then
      lazy_hl = "WarningMsg"
    end

    local dev_hl = nil
    if plugin.dev_behind and plugin.dev_behind > 0 then
      dev_hl = "WarningMsg"
    elseif plugin.dev_ahead and plugin.dev_ahead > 0 then
      dev_hl = "DiagnosticHint"
    end

    local todo_hl = nil
    if outstanding > 0 then
      todo_hl = "FloatTitle"
    elseif todo_str:match("^%-") then
      todo_hl = "Comment"
    end

    -- Age-based highlight helper
    local function age_hl(num_days, display_str_val)
      if not num_days then return nil end
      if display_str_val == "-" then return "Comment" end
      local uses_years = display_str_val and display_str_val:match("years")
      if uses_years then
        return (num_days / 365.0 < 1) and "ErrorMsg" or "Statement"
      end
      if display_str_val and (display_str_val:match("Today") or display_str_val:match("Yesterday")) then
        return "String"
      end
      return num_days <= 60 and "String" or "WarningMsg"
    end

    local updated_hl = age_hl(days_ago(plugin.remote_date), updated_str)
    if not plugin.remote_fetched then updated_hl = "Comment" end
    if updated_str:match("^%-") then updated_hl = "Comment" end

    local activity_hl = age_hl(days_ago_from_timestamp(last_activity_ts), activity_str)
    if activity_str == "-" then activity_hl = "Comment" end

    local lb = new_line_builder()
    lb.append("  ")
    lb.append(display_name)
    lb.append(" ")
    lb.append(mode_padded, mode_hl)
    lb.append(" ")
    lb.append(remote_ver)
    lb.append(" ")
    lb.append(lazy_ver, lazy_hl)
    lb.append(" ")
    lb.append(dev_ver, dev_hl)
    lb.append(" ")
    lb.append(todo_str, todo_hl)
    lb.append(" ")
    lb.append(updated_str, updated_hl)
    lb.append(" ")
    lb.append(activity_str, activity_hl)

    table.insert(lines, lb.build())
    local row_line_idx = #lines - 1
    for _, hl in ipairs(lb.get_highlights()) do
      add_hl(row_line_idx, hl.col_start, hl.col_end, hl.hl_group)
    end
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
---@return string[] lines
---@return table[] highlights {line, col_start, col_end, hl_group}
local function render_detail_view()
  local lines = {}
  local highlights = {}
  local plugin = Plugins.get(ui_state.selected_plugin)
  local is_fetching = Plugins.is_fetching()

  local function add_hl(line_idx, col_start, col_end, hl_group)
    table.insert(highlights, { line = line_idx, col_start = col_start, col_end = col_end, hl_group = hl_group })
  end

  if not plugin then
    table.insert(lines, "  Plugin not found")
    return lines, highlights
  end

  -- Header
  table.insert(lines, "  " .. plugin.name)
  add_hl(#lines - 1, 0, -1, "Title")
  table.insert(lines, "  " .. string.rep("─", 60))
  if plugin.url then
    table.insert(lines, "  " .. plugin.url)
    add_hl(#lines - 1, 2, -1, "DiagnosticHint")
  end
  if plugin.description and plugin.description ~= "" then
    table.insert(lines, "  " .. plugin.description)
  end
  table.insert(lines, "")

  -- Status section
  table.insert(lines, "  Status:")
  add_hl(#lines - 1, 0, -1, "Label")

  -- Helper to build a status line with tracked highlights on the value part
  local function status_line_hl(label, value_parts)
    -- value_parts: array of {text, hl_group_or_nil}
    local padded_label = label .. string.rep(" ", 18 - #label)
    local lb = new_line_builder()
    lb.append("    " .. padded_label .. " ")
    for _, part in ipairs(value_parts) do
      lb.append(part[1], part[2])
    end
    table.insert(lines, lb.build())
    local line_idx = #lines - 1
    for _, hl in ipairs(lb.get_highlights()) do
      add_hl(line_idx, hl.col_start, hl.col_end, hl.hl_group)
    end
  end

  -- Active status
  local is_active = is_plugin_active(plugin.name)
  local active_str = is_active and "yes" or "no"
  local active_hl = is_active and "String" or "DiagnosticError"
  local using_str = plugin.dev_mode and "Dev" or "Lazy"
  status_line_hl("Active:", {
    { active_str, active_hl },
    { " (Using " .. using_str .. " Installation)" },
  })

  -- Remote
  local remote_sha
  local is_remote_placeholder = false
  if is_fetching and not plugin.remote_fetched then
    remote_sha = current_fetch_spinner()
    is_remote_placeholder = true
  else
    remote_sha = plugin.latest_version or plugin.remote_commit or "-"
  end
  local d = days_ago(plugin.last_updated)
  local days_str = ""
  if (not is_remote_placeholder) and d then
    if d == 0 then
      days_str = " (last updated today)"
    elseif d == 1 then
      days_str = " (last updated 1 day ago)"
    else
      days_str = " (last updated " .. d .. " days ago)"
    end
  end
  status_line_hl("Remote:", { { remote_sha .. days_str } })

  -- Lazy installation info
  local lazy_exists_str = plugin.lazy_installed and "yes" or "no"
  local lazy_exists_hl = plugin.lazy_installed and "String" or "DiagnosticError"
  local lazy_version_str = plugin.lazy_version or "n/a"
  local lazy_status = ""
  local lazy_status_hl = nil
  if plugin.lazy_installed then
    if plugin.lazy_behind and plugin.lazy_behind > 0 then
      lazy_status = " (↓" .. plugin.lazy_behind .. " behind remote)"
      lazy_status_hl = "WarningMsg"
    elseif plugin.remote_fetched then
      lazy_status = " (synced)"
      lazy_status_hl = "String"
    end
  end
  local lazy_parts = {
    { lazy_exists_str, lazy_exists_hl },
    { " - " .. lazy_version_str },
  }
  if lazy_status ~= "" then
    table.insert(lazy_parts, { lazy_status, lazy_status_hl })
  end
  status_line_hl("Lazy Installation:", lazy_parts)

  -- Dev installation info
  local dev_exists_str = plugin.dev_exists and "yes" or "no"
  local dev_exists_hl = plugin.dev_exists and "String" or "DiagnosticError"
  local dev_version_str = plugin.dev_version or "n/a"
  local dev_status = ""
  local dev_status_hl = nil
  if plugin.dev_exists then
    if plugin.dev_ahead and plugin.dev_ahead > 0 then
      dev_status = " (↑" .. plugin.dev_ahead .. " ahead of remote)"
      dev_status_hl = "DiagnosticHint"
    elseif plugin.dev_behind and plugin.dev_behind > 0 then
      dev_status = " (↓" .. plugin.dev_behind .. " behind remote)"
      dev_status_hl = "WarningMsg"
    elseif plugin.remote_fetched then
      dev_status = " (synced)"
      dev_status_hl = "String"
    end
  end
  local dev_parts = {
    { dev_exists_str, dev_exists_hl },
    { " - " .. dev_version_str },
  }
  if dev_status ~= "" then
    table.insert(dev_parts, { dev_status, dev_status_hl })
  end
  status_line_hl("Dev Installation:", dev_parts)

  -- Dev branch and dirty status
  if plugin.dev_branch then
    status_line_hl("Dev Branch:", { { plugin.dev_branch } })
  end
  if plugin.dev_dirty and plugin.dev_dirty > 0 then
    status_line_hl("Uncommitted:", { { plugin.dev_dirty .. " files" } })
  end
  table.insert(lines, "")

  -- Docs section
  table.insert(lines, "  Docs:")
  add_hl(#lines - 1, 0, -1, "Label")

  local function doc_line(label, has_doc, hint)
    local val = has_doc and "yes" or "no"
    local val_hl = has_doc and "String" or "DiagnosticError"
    local parts = { { val, val_hl } }
    if hint and hint ~= "" then
      table.insert(parts, { hint, "Comment" })
    end
    status_line_hl(label, parts)
  end
  doc_line("Has README?:", plugin.has_readme, plugin.has_readme and " (R to view)" or "")
  doc_line("Has CHANGELOG?:", plugin.has_changelog, plugin.has_changelog and " (C to view)" or "")
  doc_line("Has LICENSE?:", plugin.has_license, plugin.has_license and " (L to view)" or "")
  table.insert(lines, "")

  -- Activity Log
  table.insert(lines, "  Activity Log:")
  add_hl(#lines - 1, 0, -1, "Label")
  local activities = State.get_activities(plugin.name)
  if #activities > 0 then
    local activity_col_width = 60
    local start_idx = math.max(1, #activities - 9)
    for i = #activities, start_idx, -1 do
      local a = activities[i]
      local desc = "    " .. a.description
      local time_str = format_relative_time(a.timestamp)
      local padding = activity_col_width - display_width(desc)
      if padding < 2 then
        padding = 2
      end
      table.insert(lines, desc .. string.rep(" ", padding) .. time_str)
    end
  else
    table.insert(lines, "    no recorded activity")
  end
  table.insert(lines, "")

  -- Todos
  table.insert(lines, "  Todos:")
  add_hl(#lines - 1, 0, -1, "Label")
  local todos = State.get_todos(plugin.name)
  ui_state.todo_lines = {}
  if #todos > 0 then
    for _, todo in ipairs(todos) do
      local checkbox = todo.done and "[x]" or "[ ]"
      local lb = new_line_builder()
      lb.append("    ")
      lb.append(checkbox, todo.done and "String" or nil)
      lb.append(" ")
      lb.append(todo.text, todo.done and "MaintainerStrikethrough" or nil)
      table.insert(lines, lb.build())
      local line_num = #lines
      local line_idx = line_num - 1
      for _, hl in ipairs(lb.get_highlights()) do
        add_hl(line_idx, hl.col_start, hl.col_end, hl.hl_group)
      end
      ui_state.todo_lines[line_num] = todo.id

      -- Store todo info for virtual text rendering
      if not ui_state.todo_virt_text then
        ui_state.todo_virt_text = {}
      end
      ui_state.todo_virt_text[line_num] = {
        done = todo.done,
        created_at = todo.created_at,
        completed_at = todo.completed_at,
      }
    end
  else
    table.insert(lines, "    no todos")
  end
  table.insert(lines, "")

  return lines, highlights
end

---Render the current view
function M.render()
  if not M.is_open() then
    stop_fetch_spinner()
    return
  end

  ui_state.todo_virt_text = {}
  local is_fetching = Plugins.is_fetching()
  if is_fetching then
    start_fetch_spinner()
  else
    stop_fetch_spinner()
  end

  local lines, tracked_highlights
  if ui_state.view == "list" then
    lines, tracked_highlights = render_list_view()
  else
    lines, tracked_highlights = render_detail_view()
  end

  vim.bo[ui_state.buf].modifiable = true
  vim.api.nvim_buf_set_lines(ui_state.buf, 0, -1, false, lines)
  vim.bo[ui_state.buf].modifiable = false

  -- Update header buttons based on current view
  M.render_header()

  -- Apply highlights
  vim.api.nvim_buf_clear_namespace(ui_state.buf, ns_id, 0, -1)

  -- Apply tracked highlights directly (no pattern matching needed)
  for _, hl in ipairs(tracked_highlights or {}) do
    vim.api.nvim_buf_add_highlight(ui_state.buf, ns_id, hl.hl_group, hl.line, hl.col_start, hl.col_end)
  end

  -- Apply todo virtual text (already position-tracked)
  for line_num, info in pairs(ui_state.todo_virt_text or {}) do
    if info.done then
      local completed_days = math.floor((os.time() - (info.completed_at or 0)) / (24 * 60 * 60))
      local virt_text
      if completed_days == 0 then
        virt_text = "Completed today"
      elseif completed_days == 1 then
        virt_text = "Completed 1 day ago"
      else
        virt_text = "Completed " .. completed_days .. " days ago"
      end
      vim.api.nvim_buf_set_extmark(ui_state.buf, ns_id, line_num - 1, 0, {
        virt_text = { { "  " .. virt_text, "Comment" } },
        virt_text_pos = "eol",
      })
    else
      local added_days = math.floor((os.time() - (info.created_at or 0)) / (24 * 60 * 60))
      local virt_text
      if added_days == 0 then
        virt_text = "Added today"
      elseif added_days == 1 then
        virt_text = "Added 1 day ago"
      else
        virt_text = "Added " .. added_days .. " days ago"
      end
      vim.api.nvim_buf_set_extmark(ui_state.buf, ns_id, line_num - 1, 0, {
        virt_text = { { "  " .. virt_text, "Comment" } },
        virt_text_pos = "eol",
      })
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

  ui_state.buf, ui_state.win, ui_state.header_buf, ui_state.header_win = create_window()
  ui_state.view = "list"
  ui_state.selected_plugin = nil

  setup_keymaps(ui_state.buf)

  -- Start plugin refresh immediately so loading indicators appear right away.
  -- If sync is enabled, reconcile backend state after pull completes.
  if Backend.is_sync_enabled() then
    Plugins.refresh()
    Backend.pull(function()
      local function refresh_after_pull()
        if not M.is_open() then
          return
        end
        if Plugins.is_fetching() then
          vim.defer_fn(refresh_after_pull, 100)
          return
        end
        -- Pull affects backend state (todos/activities), not remote git metadata.
        -- Re-render with a local refresh and avoid a second remote fetch.
        Plugins.refresh({ fetch_remote = false })
      end
      refresh_after_pull()
    end)
  else
    Plugins.refresh()
  end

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

  -- If the main window is closed externally, clean up the rest of the UI state.
  vim.api.nvim_create_autocmd("WinClosed", {
    pattern = tostring(ui_state.win),
    once = true,
    callback = function()
      vim.schedule(function()
        if ui_state.win or ui_state.header_win or ui_state.doc_viewer_win then
          M.close()
        end
      end)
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
  stop_fetch_spinner()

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
