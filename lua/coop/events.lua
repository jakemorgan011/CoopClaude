local M = {
  dir = nil,
  path = nil,
  log = {},
  own = {},
}

function M.init(dir)
  M.dir = dir
  M.path = dir .. '/events.jsonl'
  local f = io.open(dir .. '/session.json', 'w')
  if f then
    f:write(vim.json.encode({
      pid = vim.fn.getpid(),
      socket = vim.v.servername,
      cwd = vim.fn.getcwd(),
      started = os.time(),
    }) .. '\n')
    f:close()
  end
end

local listeners = {}

function M.on(type, fn)
  listeners[type] = listeners[type] or {}
  table.insert(listeners[type], fn)
end

function M.emit(type, data)
  local e = vim.tbl_extend('force', { ts = os.time(), type = type }, data or {})
  M.log[#M.log + 1] = e
  if #M.log > 200 then
    table.remove(M.log, 1)
  end
  if M.path then
    local f = io.open(M.path, 'a')
    if f then
      f:write(vim.json.encode(e) .. '\n')
      f:close()
    end
  end
  local subs = listeners[type]
  if subs then
    for _, fn in ipairs(subs) do
      vim.schedule(function()
        pcall(fn, e)
      end)
    end
  end
end

-- on_lines fires synchronously inside our own nvim_buf_set_* calls, so a
-- depth flag is the only reliable way to tell our edits from the user's
local own_depth = 0

function M.begin_own()
  own_depth = own_depth + 1
end

function M.end_own()
  own_depth = math.max(0, own_depth - 1)
end

function M.is_own_now()
  return own_depth > 0
end

return M
