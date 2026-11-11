vim.g.tmux_navigator_no_mappings = 1

local herdr_directions = {
  h = "left",
  j = "down",
  k = "up",
  l = "right",
}

local tmux_commands = {
  h = "TmuxNavigateLeft",
  j = "TmuxNavigateDown",
  k = "TmuxNavigateUp",
  l = "TmuxNavigateRight",
}

local function herdr_nav(dir)
  local before = vim.api.nvim_get_current_win()
  vim.cmd("wincmd " .. dir)

  if vim.api.nvim_get_current_win() ~= before then
    return
  end

  vim.fn.jobstart({ "herdr", "pane", "focus", "--direction", herdr_directions[dir], "--current" }, { detach = true })
end

local function nav(dir)
  if vim.env.HERDR_ENV == "1" then
    herdr_nav(dir)
    return
  end

  vim.cmd(tmux_commands[dir])
end

local function previous()
  if vim.env.HERDR_ENV == "1" then
    vim.cmd "wincmd p"
    return
  end

  vim.cmd "TmuxNavigatePrevious"
end

return {
  "christoomey/vim-tmux-navigator",
  init = function()
    vim.g.tmux_navigator_no_mappings = 1
  end,
  cmd = {
    "TmuxNavigateLeft",
    "TmuxNavigateDown",
    "TmuxNavigateUp",
    "TmuxNavigateRight",
    "TmuxNavigatePrevious",
    "TmuxNavigatorProcessList",
  },
  keys = {
    { "<c-h>", function() nav "h" end, desc = "Navigate left split or mux pane" },
    { "<c-j>", function() nav "j" end, desc = "Navigate down split or mux pane" },
    { "<c-k>", function() nav "k" end, desc = "Navigate up split or mux pane" },
    { "<c-l>", function() nav "l" end, desc = "Navigate right split or mux pane" },
    { "<c-\\>", previous, desc = "Navigate previous split or tmux pane" },
  },
}
