local config = require('coop.config')
local util = require('coop.util')
local raster = require('coop.entity.raster')

local api = vim.api
local ns = api.nvim_create_namespace('coop_entity')

local M = {}

local state = {
  buf = nil,
  win = nil,
  model = nil,
  timer = nil,
  frame = 0,
  anim = 'idle', -- 'idle' | 'typing' | 'waiting'
  mode = nil, -- 'dock' | 'site'
  site = nil,
  redock_timer = nil,
  hooked = false,
  grid = nil,
  hl_cache = {},
}

local function opts()
  return config.get().entity
end

local function win_valid()
  return state.win ~= nil and api.nvim_win_is_valid(state.win)
end

function M.win()
  return win_valid() and state.win or nil
end

function M.bufnr()
  return state.buf
end

function M.mode()
  return win_valid() and state.mode or nil
end

function M.anim()
  return state.anim
end

function M.frame_count()
  return state.frame
end

function M.is_open()
  return win_valid()
end

local function plugin_root()
  local src = debug.getinfo(1, 'S').source:sub(2)
  return vim.fn.fnamemodify(src, ':h:h:h:h')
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
    zindex = 54,
    focusable = false,
  }
end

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
    zindex = 54,
    focusable = false,
  }
end

local function hl_for(fg, bg)
  local key = (fg or 'x') .. (bg or 'x')
  local cached = state.hl_cache[key]
  if cached then
    return cached
  end
  local name = 'CoopEnt' .. key:gsub('#', '')
  api.nvim_set_hl(0, name, { fg = fg, bg = bg })
  state.hl_cache[key] = name
  return name
end

local UPPER = '\226\150\128' -- ▀
local LOWER = '\226\150\132' -- ▄

local function cell_of(top, bot)
  if top > 0 and bot > 0 then
    return UPPER, raster.colors[top], raster.colors[bot]
  elseif top > 0 then
    return UPPER, raster.colors[top], nil
  elseif bot > 0 then
    return LOWER, raster.colors[bot], nil
  end
  return ' ', nil, nil
end

local function paint()
  local o = opts()
  local w, rows = o.width, o.height
  local grid = state.grid
  local lines = {}
  local runs = {}

  for r = 1, rows do
    local top_row = grid[r * 2 - 1]
    local bot_row = grid[r * 2]
    local chars = {}
    local byte_col = 0
    local run = nil
    for c = 1, w do
      local ch, fg, bg = cell_of(top_row[c], bot_row[c])
      chars[c] = ch
      if fg then
        local hl = hl_for(fg, bg)
        if run and run.hl == hl and run.stop == byte_col then
          run.stop = byte_col + #ch
        else
          run = { row = r - 1, start = byte_col, stop = byte_col + #ch, hl = hl }
          runs[#runs + 1] = run
        end
      else
        run = nil
      end
      byte_col = byte_col + #ch
    end
    lines[r] = table.concat(chars)
  end

  api.nvim_buf_set_lines(state.buf, 0, -1, false, lines)
  api.nvim_buf_clear_namespace(state.buf, ns, 0, -1)
  for _, r in ipairs(runs) do
    api.nvim_buf_set_extmark(state.buf, ns, r.row, r.start, {
      end_col = r.stop,
      hl_group = r.hl,
    })
  end
end

local function tick()
  if not (win_valid() and state.buf and api.nvim_buf_is_valid(state.buf)) then
    return
  end
  if state.anim ~= 'waiting' then
    state.frame = state.frame + (state.anim == 'typing' and 3 or 1)
  end
  local o = opts()
  local f = state.frame
  local bob = state.anim == 'idle' and math.sin(f * 0.08) * 0.08 or 0
  raster.render(state.model, state.grid, o.width, o.height * 2, f * 0.011, f * 0.017, f * 0.007, bob)
  paint()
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

function M.set_state(anim)
  if anim == 'idle' or anim == 'typing' or anim == 'waiting' then
    state.anim = anim
  end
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

function M.close()
  stop_redock()
  if state.timer then
    state.timer:stop()
  end
  if win_valid() then
    pcall(api.nvim_win_close, state.win, true)
  end
  state.win = nil
  state.mode = nil
  state.site = nil
end

function M.open(path)
  hook()
  if win_valid() then
    return true
  end
  -- the entity IS the presence; the chatbox window yields (claude keeps running)
  pcall(function()
    local box = require('coop.chatbox')
    if box.is_open() then
      box.close()
    end
  end)
  local o = opts()
  path = path or o.obj or (plugin_root() .. '/assets/spiky.obj')
  local model, err = require('coop.entity.obj').load(path)
  if not model then
    vim.notify('coop: ' .. err, vim.log.levels.ERROR)
    return false
  end
  state.model = model
  state.grid = raster.new_grid(o.width, o.height * 2)
  if not (state.buf and api.nvim_buf_is_valid(state.buf)) then
    state.buf = api.nvim_create_buf(false, true)
    vim.bo[state.buf].bufhidden = 'hide'
  end
  local conf = dock_conf()
  conf.noautocmd = true
  state.win = api.nvim_open_win(state.buf, false, conf)
  state.mode = 'dock'
  vim.wo[state.win].winhighlight = 'Normal:CoopPopup,FloatBorder:CoopPopupBorder'
  if not state.timer then
    state.timer = util.uv.new_timer()
  end
  state.timer:stop()
  state.timer:start(0, math.floor(1000 / o.fps), vim.schedule_wrap(function()
    local ok = pcall(tick)
    if not ok then
      M.close()
    end
  end))
  return true
end

function M.toggle(path)
  if win_valid() then
    M.close()
  else
    M.open(path)
  end
end

return M
