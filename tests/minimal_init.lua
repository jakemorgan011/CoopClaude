local root = vim.env.COOP_ROOT
vim.opt.rtp:prepend(root)
vim.opt.swapfile = false

require('coop').setup({
  typing = {
    cps = 400,
    jitter = 0,
    newline_pause_ms = 2,
    word_pause_chance = 0,
    think_chance = 0,
    highlight_ms = 20,
  },
  popup = { show_done_ms = 50 },
  entity = { slide_ms = 1500 },
  debounce_ms = 150,
})
require('coop').ensure_started()
vim.cmd('runtime! plugin/coop.lua')
