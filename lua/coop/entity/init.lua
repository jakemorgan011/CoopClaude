local config = require('coop.config')
local util = require('coop.util')
local raster = require('coop.entity.raster')

local api = vim.api
local ns = api.nvim_create_namespace('coop_entity')

local M = {}

local state = {
  buf = nil,
  win = nil,
  w = 0,
  h = 0,
  model = nil,
  bg_img = nil,
  bg_grid = nil,
  timer = nil,
  frame = 0,
  anim = 'idle', -- 'idle' | 'typing' | 'waiting'
  mode = nil, -- 'dock' | 'site'
  site = nil,
  redock_timer = nil,
  hooked = false,
  grid = nil,
  hl_cache = {},
  ghost = false,
  tween = nil,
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

function M.size()
  return state.w, state.h
end

function M.sliding()
  return state.tween ~= nil
end

local function plugin_root()
  local src = debug.getinfo(1, 'S').source:sub(2)
  return vim.fn.fnamemodify(src, ':h:h:h:h')
end

-- scale > 0: the entity is a ratio of the terminal and grows with it
local function calc_size()
  local o = opts()
  if (o.scale or 0) > 0 then
    local w = math.max(16, math.floor(vim.o.columns * o.scale + 0.5))
    local h = math.max(8, math.floor(vim.o.lines * o.scale + 0.5))
    return math.min(w, vim.o.columns - 2), math.min(h, vim.o.lines - 4)
  end
  return o.width, o.height
end

local function build_bg()
  if not state.bg_img then
    state.bg_grid = nil
    return
  end
  local img = state.bg_img
  local w, h2 = state.w, state.h * 2
  local g = {}
  for r = 1, h2 do
    local sy = math.max(1, math.min(img.h, math.ceil(r * img.h / h2)))
    local src = img.rows[sy]
    local row = {}
    for c = 1, w do
      local sx = math.max(1, math.min(img.w, math.ceil(c * img.w / w)))
      row[c] = src[sx]
    end
    g[r] = row
  end
  state.bg_grid = g
end

local function dock_conf()
  local o = opts()
  return {
    relative = 'editor',
    anchor = 'NE',
    row = 0,
    col = vim.o.columns,
    width = state.w,
    height = state.h,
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
    width = state.w,
    height = state.h,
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

-- ghost: winblend fade + no backdrop, so the text underneath stays readable
local function set_ghost(on)
  on = (on and opts().ghost) or false
  if state.ghost == on then
    return
  end
  state.ghost = on
  if win_valid() then
    local alpha = opts().ghost_alpha or 0.2
    vim.wo[state.win].winblend = on and math.floor((1 - alpha) * 100 + 0.5) or 0
  end
end

local function update_ghost()
  if not win_valid() then
    return
  end
  if state.mode == 'site' then
    set_ghost(true)
    return
  end
  local r, c = vim.fn.screenrow(), vim.fn.screencol()
  set_ghost(r <= state.h + 2 and c >= vim.o.columns - state.w - 4)
end

-- where a landing spot sits in absolute screen cells (NW corner)
local function target_screen_pos(kind, winid, row)
  if kind == 'dock' then
    return 0, vim.o.columns - state.w
  end
  local spos = vim.fn.screenpos(winid, row + 1, 1)
  if not spos or spos.row == 0 then
    return nil
  end
  local r = spos.row - 1 - state.h - 3
  local c = spos.col - 1
  r = math.max(0, math.min(r, vim.o.lines - state.h - 2))
  c = math.max(0, math.min(c, vim.o.columns - state.w))
  return r, c
end

local function final_conf(tw)
  if tw.kind == 'dock' then
    return dock_conf()
  end
  return site_conf(tw.winid, tw.row)
end

-- slide instead of teleport: fly editor-anchored, land on the real anchor
local function glide(kind, winid, row)
  local o = opts()
  local ms = o.slide_ms or 0
  local tr, tc = target_screen_pos(kind, winid, row)
  if ms <= 0 or not tr then
    state.tween = nil
    pcall(api.nvim_win_set_config, state.win, final_conf({ kind = kind, winid = winid, row = row }))
    return
  end
  local pos = api.nvim_win_get_position(state.win)
  state.tween = {
    kind = kind,
    winid = winid,
    row = row,
    fr = pos[1],
    fc = pos[2],
    tr = tr,
    tc = tc,
    t = 0,
    steps = math.max(1, math.floor(ms * o.fps / 1000)),
  }
end

local function tween_step()
  local tw = state.tween
  if not tw then
    return
  end
  tw.t = tw.t + 1
  local u = tw.t / tw.steps
  if u >= 1 then
    state.tween = nil
    pcall(api.nvim_win_set_config, state.win, final_conf(tw))
    return
  end
  local e = 1 - (1 - u) ^ 3
  pcall(api.nvim_win_set_config, state.win, {
    relative = 'editor',
    anchor = 'NW',
    row = tw.fr + (tw.tr - tw.fr) * e,
    col = tw.fc + (tw.tc - tw.fc) * e,
    width = state.w,
    height = state.h,
  })
end

local function paint()
  local w, rows = state.w, state.h
  local grid = state.grid
  local bg = not state.ghost and state.bg_grid or nil
  local lines = {}
  local runs = {}

  for r = 1, rows do
    local top_row = grid[r * 2 - 1]
    local bot_row = grid[r * 2]
    local bg_top = bg and bg[r * 2 - 1]
    local bg_bot = bg and bg[r * 2]
    local chars = {}
    local byte_col = 0
    local run = nil
    for c = 1, w do
      local top = top_row[c] > 0 and raster.colors[top_row[c]] or (bg_top and bg_top[c])
      local bot = bot_row[c] > 0 and raster.colors[bot_row[c]] or (bg_bot and bg_bot[c])
      local ch, fg, bgc
      if top then
        ch, fg, bgc = UPPER, top, bot
      elseif bot then
        ch, fg, bgc = LOWER, bot, nil
      else
        ch, fg, bgc = ' ', nil, nil
      end
      chars[c] = ch
      if fg then
        local hl = hl_for(fg, bgc)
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
  tween_step()
  if state.anim ~= 'waiting' then
    state.frame = state.frame + (state.anim == 'typing' and 3 or 1)
  end
  local o = opts()
  local f = state.frame * (o.spin or 1)
  local bob = state.anim == 'idle' and math.sin(state.frame * 0.04) * 0.06 or 0
  local jitter = math.floor(state.frame / 10)
  raster.render(state.model, state.grid, state.w, state.h * 2, f * 0.011, f * 0.017, f * 0.007, bob, jitter)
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
  glide('dock')
  state.mode = 'dock'
  update_ghost()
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
  glide('site', winid, row)
  state.mode = 'site'
  state.site = { win = winid, row = row }
  set_ghost(true)
end

function M.set_state(anim)
  if anim == 'idle' or anim == 'typing' or anim == 'waiting' then
    state.anim = anim
  end
end

local function resize()
  if not win_valid() then
    return
  end
  local w, h = calc_size()
  if w ~= state.w or h ~= state.h then
    state.w, state.h = w, h
    state.grid = raster.new_grid(w, h * 2)
    build_bg()
    pcall(api.nvim_win_set_config, state.win, { width = w, height = h })
  end
  if state.mode == 'dock' then
    M.dock()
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
      resize()
    end,
  })
  api.nvim_create_autocmd({ 'CursorMoved', 'CursorMovedI' }, {
    callback = function()
      if state.mode == 'dock' then
        update_ghost()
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
  state.tween = nil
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
  local root = plugin_root()
  path = path or o.obj or (root .. '/assets/cuby.obj')
  local model, err = require('coop.entity.obj').load(path)
  if not model then
    vim.notify('coop: ' .. err, vim.log.levels.ERROR)
    return false
  end
  state.model = model
  state.bg_img = nil
  if o.bg ~= 'none' then
    local img, bg_err = require('coop.entity.bmp').load(o.bg or (root .. '/assets/bluesky.bmp'))
    if img then
      state.bg_img = img
    elseif o.bg then
      vim.notify('coop: ' .. bg_err, vim.log.levels.WARN)
    end
  end
  state.w, state.h = calc_size()
  state.grid = raster.new_grid(state.w, state.h * 2)
  build_bg()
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
