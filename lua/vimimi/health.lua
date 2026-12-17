-- :checkhealth vimimi
local M = {}

function M.check()
  local vimimi = require("vimimi")
  local health = vim.health

  health.start("vimimi.nvim " .. vimimi.version)
  if vim.fn.has("nvim-0.10") == 1 then
    health.ok("Neovim 0.10 or later")
  else
    health.error("Neovim 0.10 or later is required")
  end

  local name, cmd, err = vimimi.command()
  health.info("Backend: " .. name)
  health.info("Language: " .. vimimi.config.language)
  if cmd then
    health.ok("Command: " .. table.concat(cmd, " "))
  else
    health.error(err)
  end
  if name == "yap" then
    if vim.fn.has("mac") == 0 then
      health.error("yap only runs on macOS 26 or later")
    else
      local version = vim.trim(vim.fn.system({ "sw_vers", "-productVersion" }))
      if (tonumber(version:match("^%d+")) or 0) < 26 then
        health.error("yap needs macOS 26 or later, this is " .. version)
      end
    end
  end
  health.info("The microphone permission is not checked. See the README if nothing is recognized.")
end

return M
