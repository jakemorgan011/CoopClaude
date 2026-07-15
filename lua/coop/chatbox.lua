local config = require('coop.config')
local util = require('coop.util')

local api = vim.api

local M = {}

local state = {
  term_buf = nil,
  win = nil,
  mode = nil, -- 'dock' | 'site'
  site = nil, -- { win = winid, row = row }
  redock_timer = nil,
  hooked = false,
  killing = false,
}

local function opts()
  return config.get().chatbox
end

local function win_valid()
  return state.win ~= nil and api.nvim_win_is_valid(state.win)
end

local function term_alive()
  return state.term_buf ~= nil and api.nvim_buf_is_valid(state.term_buf)
end

function M.win()
  return win_valid() and state.win or nil
end

function M.mode()
  return win_valid() and state.mode or nil
end

function M.is_open()
  return win_valid()
end

function M.has_terminal()
  return term_alive()
end

local function dock_conf()
  local o = opts()
  return {
    relative = 'editor',
    anchor = 'NE',
    row = 0,
    col = vim.o.columns,
    width = o.width,
    height = o.height,
    style = 'minimal',
    border = o.border,
    zindex = 55,
    focusable = true,
  }
end

-- indicator popup (1 line + border) sits at the same bufpos; row -3 clears it
local function site_conf(winid, row)
  local o = opts()
  return {
    relative = 'win',
    win = winid,
    bufpos = { row, 0 },
    anchor = 'SW',
    row = -3,
    col = 0,
    width = o.width,
    height = o.height,
    style = 'minimal',
    border = o.border,
    zindex = 55,
    focusable = true,
  }
end

local function stop_redock()
  if state.redock_timer then
    state.redock_timer:stop()
  end
end

function M.dock()
  stop_redock()
  state.site = nil
  if not win_valid() then
    return
  end
  pcall(api.nvim_win_set_config, state.win, dock_conf())
  state.mode = 'dock'
end

function M.schedule_dock()
  if not win_valid() or state.mode ~= 'site' then
    return
  end
  if not state.redock_timer then
    state.redock_timer = util.uv.new_timer()
  end
  state.redock_timer:stop()
  state.redock_timer:start(opts().redock_ms, 0, vim.schedule_wrap(function()
    M.dock()
  end))
end

function M.pop(buf, row)
  if not win_valid() or not opts().follow then
    return
  end
  if not (buf and api.nvim_buf_is_valid(buf)) then
    return
  end
  local winid = vim.fn.bufwinid(buf)
  if winid == -1 then
    return
  end
  row = math.max(0, math.min(row, api.nvim_buf_line_count(buf) - 1))
  if state.site and state.site.win == winid and state.site.row == row then
    return
  end
  stop_redock()
  local ok = pcall(api.nvim_win_set_config, state.win, site_conf(winid, row))
  if ok then
    state.mode = 'site'
    state.site = { win = winid, row = row }
  end
end

function M.close()
  stop_redock()
  if win_valid() then
    pcall(api.nvim_win_close, state.win, true)
  end
  state.win = nil
  state.mode = nil
  state.site = nil
end

local function on_comment(e)
  local buf = vim.fn.bufnr(e.file)
  if buf ~= -1 then
    M.pop(buf, e.line - 1)
    M.schedule_dock()
  end
end

local function hook()
  if state.hooked then
    return
  end
  state.hooked = true
  local events = require('coop.events')
  events.on('comment_added', on_comment)
  events.on('comment_updated', on_comment)
  api.nvim_create_autocmd('VimResized', {
    callback = function()
      if state.mode == 'dock' then
        M.dock()
      end
    end,
  })
end

local function show(enter)
  local win = api.nvim_open_win(state.term_buf, enter, dock_conf())
  state.win = win
  state.mode = 'dock'
  state.site = nil
  vim.wo[win].winhighlight = 'Normal:CoopPopup,FloatBorder:CoopPopupBorder'
end

function M.focus()
  if not win_valid() then
    return false
  end
  api.nvim_set_current_win(state.win)
  vim.cmd('startinsert')
  return true
end

function M.toggle()
  if win_valid() then
    M.close()
  elseif term_alive() then
    show(true)
    vim.cmd('startinsert')
  else
    vim.notify('coop: no chatbox — start one with :CoopClaude', vim.log.levels.WARN)
  end
end

-- kill the claude process outright (window, buffer, job)
function M.shutdown()
  M.close()
  if term_alive() then
    local job = vim.b[state.term_buf].terminal_job_id
    if job then
      state.killing = true
      pcall(vim.fn.jobstop, job)
    end
  end
end

local function spawn_term(argv, env)
  state.term_buf = api.nvim_create_buf(false, true)
  vim.bo[state.term_buf].bufhidden = 'hide'
  api.nvim_buf_call(state.term_buf, function()
    if vim.fn.has('nvim-0.11') == 1 then
      vim.fn.jobstart(argv, { term = true, env = env })
    else
      vim.fn.termopen(argv, { env = env })
    end
  end)
  api.nvim_create_autocmd('TermClose', {
    buffer = state.term_buf,
    once = true,
    callback = function()
      local buf = state.term_buf
      state.term_buf = nil
      M.close()
      if buf and api.nvim_buf_is_valid(buf) then
        pcall(api.nvim_buf_delete, buf, { force = true })
      end
      if not state.killing then
        vim.notify('coop: claude exited')
      end
      state.killing = false
    end,
  })
end

-- start claude without showing the box (the entity is the face)
function M.spawn(argv, env)
  hook()
  if not term_alive() then
    spawn_term(argv, env)
  end
end

function M.open(argv, env)
  hook()
  if M.focus() then
    return
  end
  if not term_alive() then
    spawn_term(argv, env)
  end
  show(true)
  vim.cmd('startinsert')
end

return M
