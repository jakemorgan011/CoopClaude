local M = {}

M.uv = vim.uv or vim.loop

function M.session_dir()
  local dir = vim.fn.stdpath('run') .. '/coop-' .. vim.fn.getpid()
  vim.fn.mkdir(dir, 'p')
  return dir
end

function M.chars(s)
  return vim.fn.split(s, '\\zs')
end

function M.trim_one_newline(s)
  if s:sub(-1) == '\n' then
    return s:sub(1, -2)
  end
  return s
end

return M
