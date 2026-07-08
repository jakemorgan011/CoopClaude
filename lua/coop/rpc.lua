local M = { version = '0.1.0' }

local function parse(req)
  local head, body = req:match('^(.-)\n\n(.*)$')
  if not head then
    head, body = req, ''
  end
  local method = nil
  local args = {}
  for line in vim.gsplit(head, '\n', { plain = true }) do
    if not method then
      method = line
    elseif line ~= '' then
      local k, v = line:match('^([^\t]+)\t(.*)$')
      if k then
        args[k] = v
      end
    end
  end
  return method, args, body
end

local function num(v)
  return v and tonumber(v) or nil
end

local handlers = {}

function handlers.ping()
  return { ok = true, version = M.version, pid = vim.fn.getpid() }
end

function handlers.state()
  return require('coop').state()
end

local function snapshot(file)
  local coop = require('coop')
  local buf = coop.target_buf(file)
  local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  local path = coop.session_dir .. '/snapshot-' .. buf .. '.txt'
  local f = assert(io.open(path, 'w'))
  f:write(table.concat(lines, '\n'))
  f:write('\n')
  f:close()
  return {
    ok = true,
    path = path,
    file = vim.api.nvim_buf_get_name(buf),
    lines = #lines,
    tick = vim.api.nvim_buf_get_changedtick(buf),
  }
end

function handlers.buffer(args)
  return snapshot(args.file)
end

function handlers.queue(args, body)
  local coop = require('coop')
  local buf = coop.target_buf(args.file)
  local id = require('coop.typing').queue({
    buf = buf,
    kind = args.kind,
    line = num(args.line),
    col = num(args.col),
    end_line = num(args.end_line),
    note = args.note,
    expect = args.expect,
    text = body,
  })
  return { ok = true, op = id }
end

function handlers.cancel(args)
  local hit = require('coop.typing').cancel(args.id)
  return { ok = true, cancelled = hit }
end

function handlers.comments()
  return { ok = true, comments = require('coop.comments').list() }
end

function handlers.resolve(args)
  local ok, err = require('coop.comments').resolve(args.id)
  if not ok then
    return { ok = false, error = err }
  end
  return { ok = true }
end

function handlers.save(args)
  local coop = require('coop')
  local buf = coop.target_buf(args.file)
  local ok, err = pcall(vim.api.nvim_buf_call, buf, function()
    vim.cmd('silent keepalt write')
  end)
  if not ok then
    return { ok = false, error = tostring(err) }
  end
  return { ok = true, file = vim.api.nvim_buf_get_name(buf) }
end

function handlers.attach(args)
  local coop = require('coop')
  local buf = args.file and args.file ~= '' and coop.attach_file(args.file)
    or coop.target_buf(nil)
  return { ok = true, file = vim.api.nvim_buf_get_name(buf) }
end

local typing_keys = {
  cps = true,
  jitter = true,
  newline_pause_ms = true,
  word_pause_ms = true,
  word_pause_chance = true,
  think_pause_ms = true,
  think_chance = true,
  highlight_ms = true,
}

function handlers.config(args)
  local config = require('coop.config')
  local patch = {}
  for k, v in pairs(args) do
    local val = tonumber(v)
    if val == nil then
      val = v
    end
    if typing_keys[k] then
      patch.typing = patch.typing or {}
      patch.typing[k] = val
    else
      patch[k] = val
    end
  end
  config.set(patch)
  return { ok = true, typing = config.get().typing }
end

function M.call(b64)
  local ok, res = pcall(function()
    local req = vim.base64.decode(b64)
    local method, args, body = parse(req)
    local h = handlers[method]
    if not h then
      error('unknown method: ' .. tostring(method))
    end
    require('coop').ensure_started()
    return h(args, body)
  end)
  if not ok then
    res = { ok = false, error = tostring(res) }
  end
  return vim.json.encode(res)
end

function M.events_path()
  require('coop').ensure_started()
  return require('coop.events').path
end

function M.buffer_path(file_b64)
  local ok, res = pcall(function()
    require('coop').ensure_started()
    local file = file_b64 ~= '' and vim.base64.decode(file_b64) or nil
    return snapshot(file).path
  end)
  if not ok then
    return 'ERR: ' .. tostring(res)
  end
  return res
end

return M
