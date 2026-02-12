local plenary_dir = os.getenv("PLENARY_DIR") or "/tmp/plenary.nvim"

vim.opt.rtp:prepend(".")
vim.opt.rtp:append(plenary_dir)

vim.cmd("runtime! plugin/plenary.vim")

-- Mock lazy.nvim config for tests
package.loaded["lazy.core.config"] = {
  plugins = {
    ["eyeliner.nvim"] = {
      name = "eyeliner.nvim",
      url = "https://github.com/cosmicbuffalo/eyeliner.nvim",
      dir = "/tmp/test-plugins/eyeliner.nvim",
      _ = {
        loaded = true,
        installed = true,
      },
    },
    ["updater.nvim"] = {
      name = "updater.nvim",
      url = "https://github.com/cosmicbuffalo/updater.nvim",
      dir = "/tmp/test-plugins/updater.nvim",
      _ = {
        loaded = true,
        installed = true,
      },
    },
    ["other-plugin"] = {
      name = "other-plugin",
      url = "https://github.com/someone-else/other-plugin",
      dir = "/tmp/test-plugins/other-plugin",
      _ = {
        loaded = true,
        installed = true,
      },
    },
  },
}

vim.o.swapfile = false
