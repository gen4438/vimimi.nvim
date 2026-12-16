if vim.g.loaded_vimimi then
  return
end
vim.g.loaded_vimimi = 1

local actions = { "toggle", "start", "stop", "install" }
local positions = {
  "insert", "append", "line_start", "line_end", "line_below", "line_above", "top", "bottom",
}
local all = vim.list_extend(vim.list_extend({}, actions), positions)

vim.api.nvim_create_user_command("Vimimi", function(opts)
  local action = opts.args == "" and "toggle" or opts.args
  if vim.tbl_contains(positions, action) then
    require("vimimi").dictate(action)
  elseif vim.tbl_contains(actions, action) then
    require("vimimi")[action]()
  else
    vim.notify("Vimimi: unknown action " .. action, vim.log.levels.ERROR)
  end
end, {
  nargs = "?",
  complete = function(arg_lead)
    return vim.tbl_filter(function(item)
      return vim.startswith(item, arg_lead)
    end, all)
  end,
  desc = "Dictate at a fixed point while the cursor stays free (see :Vimimi <Tab>)",
})
