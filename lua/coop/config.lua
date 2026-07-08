local M = {}

M.defaults = {
  typing = {
    cps = 45,
    jitter = 0.4,
    newline_pause_ms = 105,
    word_pause_ms = 50,
    word_pause_chance = 0.08,
    think_pause_ms = 260,
    think_chance = 0.02,
    highlight_ms = 450,
  },
  autosave = {
    enabled = true,
    debounce_ms = 1500,
  },
  popup = {
    enabled = true,
    show_done_ms = 1200,
  },
  comment_tag = '@claude',
  auto_attach = true,
  debounce_ms = 700,
  checktime_interval_ms = 2000,
}

M.opts = vim.deepcopy(M.defaults)

function M.set(user)
  M.opts = vim.tbl_deep_extend('force', M.opts, user or {})
end

function M.get()
  return M.opts
end

return M
