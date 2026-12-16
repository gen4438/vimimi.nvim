-- Neovim config used only for recording the README demo (see record.py)
vim.opt.rtp:prepend(vim.env.VIMIMI_ROOT)
vim.g.mapleader = ","
vim.o.termguicolors = true
vim.o.background = "dark"
vim.cmd.colorscheme("catppuccin")
vim.o.swapfile = false
vim.o.shadafile = "NONE"
vim.o.hlsearch = false
vim.o.linebreak = true
vim.o.ruler = false
vim.o.showcmd = false
vim.o.showmode = false
vim.opt.shortmess:append("IS")
vim.opt.fillchars = { eob = " " }

-- Plays the file written by record.py as if whisper-stream printed it
require("vimimi.backends").demo = {
  build = function()
    return { "tail", "-n", "+1", "-f", vim.env.VIMIMI_SPEECH }
  end,
  parser = require("vimimi.backends").whisper.parser,
}
require("vimimi").setup({ backend = "demo", demo = {} })

vim.keymap.set("n", "<leader>vv", "<Cmd>Vimimi toggle<CR>")
vim.keymap.set("n", "<leader>vo", "<Cmd>Vimimi line_below<CR>")

-- The bundled catppuccin has no diagnostic colors, and its comments are faint in a small GIF
vim.api.nvim_set_hl(0, "VimimiMarker", { fg = "#f38ba8", bold = true })
vim.api.nvim_set_hl(0, "VimimiWaiting", { fg = "#f9e2af" })
vim.api.nvim_set_hl(0, "VimimiInterim", { fg = "#9399b2", italic = true })
