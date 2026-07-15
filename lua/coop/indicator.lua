local config = require('coop.config')
local util = require('coop.util')

local api = vim.api
local ns = api.nvim_create_namespace('coop_indicator')

local frames = { '⠋', '⠙', '⠹', '⠸', '⠼', '⠴', '⠦', '⠧', '⠇', '⠏' }

local M = {}

local state = {
  buf = nil,
  row = 0,
  note = '',
  mode = nil,
  win = nil,
  sbuf = nil,
  timer = nil,
  frame = 1,
  close_at = nil,
  sign_id = nil,
}

local function scratch_buf()
  if state.sbuf and api.nvim_buf_is_valid(state.sbuf) then
    return state.sbuf
  end
  state.sbuf = api.nvim_create_buf(false, true)
  vim.bo[state.sbuf].bufhidden = 'hide'
  return state.sbuf
end

local function close_win()
  if state.win and api.nvim_win_is_valid(state.win) then
    pcall(api.nvim_win_close, state.win, true)
  end
  state.win = nil
end

local function clear_sign()
  if state.sign_id and state.buf and api.nvim_buf_is_valid(state.buf) then
    pcall(api.nvim_buf_del_extmark, state.buf, ns, state.sign_id)
  end
  state.sign_id = nil
end

function M.hide()
  if state.timer then
    state.timer:stop()
  end
  close_win()
  clear_sign()
  state.buf = nil
  state.mode = nil
  state.close_at = nil
  pcall(function()
    require('coop.chatbox').schedule_dock()
    local entity = require('coop.entity')
    entity.schedule_dock()
    entity.set_state('idle')
  end)
end

local function label()
  if state.mode == 'waiting' then
    return ' ⏸ claude · waiting for you… '
  elseif state.mode == 'done' then
    return ' ✔ claude · ' .. state.note .. ' '
  elseif state.mode == 'failed' then
    return ' ✘ claude · ' .. state.note .. ' '
  end
  state.frame = state.frame % #frames + 1
  return ' ✎ claude · ' .. state.note .. ' ' .. frames[state.frame] .. ' '
end

local function render()
  if not state.buf then
    return
  end
  if state.close_at and util.uv.now() >= state.close_at then
    M.hide()
    return
  end
  if not api.nvim_buf_is_valid(state.buf) then
    M.hide()
    return
  end

  local row = math.min(state.row, api.nvim_buf_line_count(state.buf) - 1)

  clear_sign()
  local ok, id = pcall(api.nvim_buf_set_extmark, state.buf, ns, row, 0, {
    sign_text = '✎',
    sign_hl_group = 'CoopSign',
    priority = 100,
  })
  if ok then
    state.sign_id = id
  end

  if not config.get().popup.enabled then
    return
  end

  local winid = vim.fn.bufwinid(state.buf)
  if winid == -1 then
    close_win()
    return
  end

  local text = label()
  local sbuf = scratch_buf()
  api.nvim_buf_set_lines(sbuf, 0, -1, false, { text })

  local conf = {
    relative = 'win',
    win = winid,
    bufpos = { row, 0 },
    anchor = 'SW',
    row = 0,
    col = 0,
    width = math.max(1, vim.fn.strdisplaywidth(text)),
    height = 1,
    style = 'minimal',
    border = 'rounded',
    zindex = 60,
    focusable = false,
  }

  if state.win and api.nvim_win_is_valid(state.win) then
    pcall(api.nvim_win_set_config, state.win, conf)
  else
    conf.noautocmd = true
    local ok_win, win = pcall(api.nvim_open_win, sbuf, false, conf)
    if ok_win then
      state.win = win
      vim.wo[win].winhighlight = 'Normal:CoopPopup,FloatBorder:CoopPopupBorder'
    end
  end
end

local function ensure_timer()
  if not state.timer then
    state.timer = util.uv.new_timer()
  end
  state.timer:stop()
  state.timer:start(0, 120, vim.schedule_wrap(function()
    local ok = pcall(render)
    if not ok then
      M.hide()
    end
  end))
end

-- the visible presences (chatbox float, entity) shadow the indicator
local function presences()
  return { require('coop.chatbox'), require('coop.entity') }
end

local function presence_pop(buf, row)
  pcall(function()
    for _, p in ipairs(presences()) do
      p.pop(buf, row)
    end
  end)
end

local function presence_dock()
  pcall(function()
    for _, p in ipairs(presences()) do
      p.schedule_dock()
    end
  end)
end

function M.show(buf, row, note)
  state.buf = buf
  state.row = row
  state.note = note or ''
  state.mode = 'typing'
  state.close_at = nil
  ensure_timer()
  presence_pop(buf, row)
  pcall(function()
    require('coop.entity').set_state('typing')
  end)
end

function M.move(row)
  state.row = row
  presence_pop(state.buf, row)
end

function M.set_mode(mode)
  state.mode = mode
  pcall(function()
    require('coop.entity').set_state(mode == 'waiting' and 'waiting' or 'typing')
  end)
end

function M.finish(mode, note)
  if not state.buf then
    return
  end
  state.mode = mode
  if note then
    state.note = note
  end
  state.close_at = util.uv.now() + config.get().popup.show_done_ms
  presence_dock()
  pcall(function()
    require('coop.entity').set_state('idle')
  end)
end

return M
