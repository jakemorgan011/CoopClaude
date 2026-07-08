local config = require('coop.config')
local events = require('coop.events')
local indicator = require('coop.indicator')
local util = require('coop.util')

local api = vim.api
local ns = api.nvim_create_namespace('coop_typing')

math.randomseed(math.floor(util.uv.hrtime() % 2147483647))

local M = {}

local queue = {}
local active = nil
local timer = nil
local next_id = 0
local step

local function schedule(ms)
  if not timer then
    timer = util.uv.new_timer()
  end
  timer:stop()
  timer:start(math.max(1, math.floor(ms)), 0, vim.schedule_wrap(function()
    local ok, err = pcall(step)
    if not ok then
      events.emit('engine_error', { error = tostring(err) })
      active = nil
      indicator.hide()
    end
  end))
end

local function tokens_of(text)
  local toks = {}
  local lines = vim.split(text, '\n', { plain = true })
  for i, line in ipairs(lines) do
    if i > 1 then
      toks[#toks + 1] = '\n'
    end
    if line ~= '' then
      for _, ch in ipairs(util.chars(line)) do
        toks[#toks + 1] = ch
      end
    end
  end
  return toks
end

local function delay_for(tok)
  local t = config.get().typing
  local base = 1000 / math.max(1, t.cps)
  local d = base * (1 + (math.random() * 2 - 1) * t.jitter)
  if tok == '\n' then
    d = d + t.newline_pause_ms * (0.7 + math.random() * 0.6)
  elseif tok == ' ' and math.random() < t.word_pause_chance then
    d = d + t.word_pause_ms
  end
  if math.random() < t.think_chance then
    d = d + t.think_pause_ms
  end
  return d
end

local function mark_pos(op)
  local pos = api.nvim_buf_get_extmark_by_id(op.buf, ns, op.mark, { details = true })
  if not pos or #pos == 0 then
    return nil
  end
  return pos[1], pos[2], pos[3]
end

local function del_mark(op, field)
  if op[field] then
    pcall(api.nvim_buf_del_extmark, op.buf, ns, op[field])
    op[field] = nil
  end
end

local function cleanup(op)
  del_mark(op, 'mark')
  del_mark(op, 'range_hl')
  local buf, hl = op.buf, op.hl
  op.hl = nil
  if hl then
    vim.defer_fn(function()
      if api.nvim_buf_is_valid(buf) then
        pcall(api.nvim_buf_del_extmark, buf, ns, hl)
      end
    end, 1500)
  end
end

local function op_file(op)
  return api.nvim_buf_is_valid(op.buf) and api.nvim_buf_get_name(op.buf) or ''
end

local function finish(op)
  events.emit('op_done', { id = op.id, note = op.note, file = op_file(op) })
  indicator.finish('done', op.note)
  cleanup(op)
  pcall(require('coop').request_autosave, op.buf)
  active = nil
  schedule(300)
end

local function fail(op, reason)
  events.emit('op_failed', { id = op.id, note = op.note, reason = reason, file = op_file(op) })
  indicator.finish('failed', reason)
  cleanup(op)
  if op.first_edit_done then
    pcall(require('coop').request_autosave, op.buf)
  end
  if active == op then
    active = nil
  end
end

local function apply(op, fn)
  events.begin_own()
  local ok, err = pcall(api.nvim_buf_call, op.buf, function()
    if op.first_edit_done then
      pcall(vim.cmd, 'silent! undojoin')
    end
    fn()
    op.first_edit_done = true
  end)
  events.end_own()
  if not ok then
    error(err, 0)
  end
end

local function user_too_close(op)
  local mode = api.nvim_get_mode().mode
  if not mode:match('^[iR]') then
    return false
  end
  if api.nvim_get_current_buf() ~= op.buf then
    return false
  end
  local row = mark_pos(op)
  if not row then
    return false
  end
  local crow = api.nvim_win_get_cursor(0)[1] - 1
  return math.abs(crow - row) <= 1
end

local function expect_matches(op, row)
  if not op.expect then
    return true
  end
  local line = api.nvim_buf_get_lines(op.buf, row, row + 1, false)[1] or ''
  return vim.trim(line) == vim.trim(op.expect)
end

local function start_op(op)
  if not api.nvim_buf_is_valid(op.buf) then
    fail(op, 'buffer no longer valid')
    return false
  end
  local row = mark_pos(op)
  if not row then
    fail(op, 'anchor lost')
    return false
  end
  if not expect_matches(op, row) then
    fail(op, 'expect mismatch at line ' .. (row + 1) .. ' — re-read the buffer')
    return false
  end
  events.emit('op_started', {
    id = op.id,
    kind = op.kind,
    note = op.note,
    line = row + 1,
    file = op_file(op),
  })
  indicator.show(op.buf, row, op.note)
  return true
end

local function begin_typing(op, row, col)
  local ok, hl = pcall(api.nvim_buf_set_extmark, op.buf, ns, row, col, {
    end_row = row,
    end_col = col,
    hl_group = 'CoopTyped',
    right_gravity = false,
    end_right_gravity = true,
  })
  if ok then
    op.hl = hl
  end
end

step = function()
  if not active then
    active = table.remove(queue, 1)
    if not active then
      return
    end
    if not start_op(active) then
      schedule(60)
      return
    end
    if active.phase == 'type' then
      local row, col = mark_pos(active)
      begin_typing(active, row, col)
    end
  end

  local op = active

  if not api.nvim_buf_is_valid(op.buf) then
    fail(op, 'buffer no longer valid')
    schedule(60)
    return
  end

  if user_too_close(op) then
    indicator.set_mode('waiting')
    schedule(250)
    return
  end
  indicator.set_mode('typing')

  if op.phase == 'highlight' then
    local row, _, details = mark_pos(op)
    if not row then
      fail(op, 'anchor lost')
      schedule(60)
      return
    end
    local erow = details.end_row or row
    local ecol = details.end_col or 0
    local ok, id = pcall(api.nvim_buf_set_extmark, op.buf, ns, row, 0, {
      end_row = erow,
      end_col = ecol,
      hl_group = 'CoopReplacing',
    })
    if ok then
      op.range_hl = id
    end
    op.phase = 'cut'
    schedule(config.get().typing.highlight_ms)
    return
  end

  if op.phase == 'cut' then
    local row, _, details = mark_pos(op)
    if not row then
      fail(op, 'anchor lost')
      schedule(60)
      return
    end
    local erow = math.max(row, details.end_row or row)
    del_mark(op, 'range_hl')
    del_mark(op, 'mark')
    if op.kind == 'delete' then
      apply(op, function()
        api.nvim_buf_set_lines(op.buf, row, erow + 1, false, {})
      end)
      finish(op)
      return
    end
    apply(op, function()
      api.nvim_buf_set_lines(op.buf, row, erow + 1, false, { '' })
    end)
    op.mark = api.nvim_buf_set_extmark(op.buf, ns, row, 0, { right_gravity = true })
    begin_typing(op, row, 0)
    op.phase = 'type'
    schedule(150)
    return
  end

  if op.phase == 'type' then
    local tok = op.tokens[op.idx]
    if not tok then
      finish(op)
      return
    end
    local row, col = mark_pos(op)
    if not row then
      fail(op, 'anchor lost')
      schedule(60)
      return
    end
    local ok, err = pcall(apply, op, function()
      if tok == '\n' then
        api.nvim_buf_set_text(op.buf, row, col, row, col, { '', '' })
      else
        api.nvim_buf_set_text(op.buf, row, col, row, col, { tok })
      end
    end)
    if not ok then
      fail(op, 'edit rejected: ' .. tostring(err))
      schedule(60)
      return
    end
    op.idx = op.idx + 1
    indicator.move(row)
    schedule(delay_for(tok))
    return
  end
end

function M.queue(args)
  local buf = args.buf
  if not (buf and api.nvim_buf_is_valid(buf)) then
    error('no valid target buffer')
  end
  local line_count = api.nvim_buf_line_count(buf)
  next_id = next_id + 1

  local op = {
    id = 'op' .. next_id,
    buf = buf,
    kind = args.kind,
    note = args.note or args.kind,
    expect = args.expect,
    first_edit_done = false,
    idx = 1,
  }

  if args.kind == 'insert' then
    local text = args.text or ''
    local line = args.line or 0
    if line < 1 or line > line_count then
      local last = api.nvim_buf_get_lines(buf, line_count - 1, line_count, false)[1] or ''
      text = util.trim_one_newline(text)
      if not (line_count == 1 and last == '') then
        text = '\n' .. text
      end
      op.mark = api.nvim_buf_set_extmark(buf, ns, line_count - 1, #last, { right_gravity = true })
      op.expect = nil
    else
      local row = line - 1
      local ltext = api.nvim_buf_get_lines(buf, row, row + 1, false)[1] or ''
      local col = math.min(args.col or 0, #ltext)
      op.mark = api.nvim_buf_set_extmark(buf, ns, row, col, { right_gravity = true })
    end
    op.tokens = tokens_of(text)
    op.phase = 'type'
  elseif args.kind == 'replace' or args.kind == 'delete' then
    local srow = math.max(0, (args.line or 1) - 1)
    local erow = math.min(line_count - 1, (args.end_line or args.line or 1) - 1)
    if srow > erow then
      error('start line is after end line')
    end
    local eline = api.nvim_buf_get_lines(buf, erow, erow + 1, false)[1] or ''
    op.mark = api.nvim_buf_set_extmark(buf, ns, srow, 0, {
      end_row = erow,
      end_col = #eline,
      right_gravity = false,
      end_right_gravity = true,
    })
    if args.kind == 'replace' then
      op.tokens = tokens_of(util.trim_one_newline(args.text or ''))
    end
    op.phase = 'highlight'
  else
    error('unknown op kind: ' .. tostring(args.kind))
  end

  queue[#queue + 1] = op
  events.emit('op_queued', { id = op.id, kind = op.kind, note = op.note, file = op_file(op) })
  if not active then
    schedule(50)
  end
  return op.id
end

function M.cancel(id)
  if active and (not id or active.id == id) then
    fail(active, 'cancelled')
    schedule(60)
    return true
  end
  for i, op in ipairs(queue) do
    if op.id == id then
      table.remove(queue, i)
      fail(op, 'cancelled')
      return true
    end
  end
  return false
end

function M.cancel_all()
  for _, op in ipairs(queue) do
    cleanup(op)
  end
  queue = {}
  if active then
    fail(active, 'cancelled')
  end
  if timer then
    timer:stop()
  end
end

function M.user_changed(buf, first, last)
  local op = active
  if not (op and op.buf == buf) then
    return
  end
  local row = mark_pos(op)
  if row and row >= first - 1 and row <= last then
    fail(op, 'you edited the region I was typing in — re-syncing')
    schedule(400)
  end
end

function M.status()
  local out = { queued = {} }
  if active then
    local row = mark_pos(active)
    out.active = {
      id = active.id,
      kind = active.kind,
      note = active.note,
      line = row and (row + 1) or vim.NIL,
      progress = active.tokens and (active.idx - 1) .. '/' .. #active.tokens or vim.NIL,
    }
  end
  for _, op in ipairs(queue) do
    out.queued[#out.queued + 1] = { id = op.id, kind = op.kind, note = op.note }
  end
  return out
end

return M
