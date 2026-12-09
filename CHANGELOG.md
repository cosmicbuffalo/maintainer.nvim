# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [0.2.0] - 2026-12-09

### Added
- **Todos**: in the detail view, `x` checks off (or un-checks) the todo under the cursor and `d` deletes it after asking

### Fixed
- `D` in the detail view toggled dev mode for whichever plugin was on the cursor's line in the list view, not the plugin being shown. It now always toggles the shown plugin
- `<CR>` in the detail view could jump to a different plugin's details; it now does nothing there

## [0.1.0] - 2026-12-09

First tagged release.

### Added
- **Maintainer TUI**: a floating window listing the plugins you maintain, with list and detail views
  - Plugins are detected from lazy.nvim specs whose GitHub owner matches `github_username`, plus `*.nvim` directories in `dev_dir` whose GitHub remote you own (even if they aren't in your lazy.nvim spec)
  - **Version columns**: Remote, Lazy and Dev versions (latest tag, or short commit SHA when there are no tags), with `(↓N)` behind / `(↑N)` ahead indicators and the last-updated date
  - **Sorting** by name, last updated, or todo count (`s` cycles, `S` reverses)
  - **Detail view** (`<CR>`): description from GitHub (via `gh`), dev branch and uncommitted changes, which of README/CHANGELOG/LICENSE exist, and the plugin's todos
  - **Doc viewer**: `R`/`C`/`L` open the README, CHANGELOG or LICENSE from the local copy, or from GitHub via `gh` when there isn't one. Inside it, `y` copies the GitHub URL, `o` opens the file, `a` adds a todo naming the file
  - **Clone to dev**: `c` (detail view) clones a plugin into `dev_dir`; `o` opens the dev copy (cloning first if needed) and `O` opens the lazy.nvim copy
  - **Todos**: `a` (detail view) adds a per-plugin todo
- **Dev mode**: per-plugin switch between the lazy.nvim-installed copy and your local copy at `dev_dir/<plugin-name>`, without editing your config. Toggle with `D` in the list view or `:Maintainer dev <plugin>`; it takes effect on the next start
- **Persistent state**: dev mode toggles and todos are saved as JSON to `state_file`
- **Commands**: `:Maintainer` / `:Maintainer open`, `:Maintainer refresh`, `:Maintainer dev <plugin>` (completes plugin names), `:Maintainer list`
- **Health check**: `:checkhealth maintainer` checks the Neovim version (0.10+), `git`, `gh` and its login, lazy.nvim, `github_username`, `dev_dir`, and how many maintained plugins were found
- **Options**: `github_username` (required), `dev_dir` (default `~`), `additional_plugins`, `state_file` (default `stdpath("data")/maintainer_state.json`), and `keymap` with `open`, `close`, `refresh`, `toggle_dev`, `enter`, `back`
- **Lua API** (`require("maintainer")`): `setup(opts)`, `open()`, `close()`, `refresh()`, `toggle_dev_mode(name)`, `list_plugins()`, `apply_dev_overrides()`

### Behavior worth knowing
- `setup()` maps **`<leader>M`** globally to open the TUI unless you change `keymap.open` (set it to `false` for no mapping)
- Without `github_username`, `setup()` shows an error and stops; `:Maintainer` isn't created
- Dev mode works by changing the plugin's directory inside lazy.nvim's internal plugin table at `setup()` time. For it to apply, maintainer.nvim must load before the plugin does (`lazy = false`, `priority = 1000`), and the dev copy must exist. Otherwise the lazy.nvim copy is used
- Opening the TUI or refreshing runs `git fetch --tags --force` in **both** the lazy.nvim and dev copies of every maintained plugin. "Remote" means `origin/main`, or `origin/master` if there's no `main`
- For tagged plugins, `(↓N)` counts **releases** (tags) behind the latest tag, not commits
- `additional_plugins` entries match a plugin's name exactly or as a Lua pattern, so `"foo"` also matches `foo-bar.nvim`
- Todos can be added from the TUI but not checked off or removed yet
- Requires lazy.nvim and `git`. `gh` is optional; without it there are no descriptions, and docs without a local copy can't be shown
