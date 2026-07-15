local config = require('coop.config')
local util = require('coop.util')

local api = vim.api

local M = {
  started = false,
  attached = {},
  active_buf = nil,
  session_dir = nil,
}

local augroup = nil
local checktime_timer = nil
local autosaving = false

local function save_buf(buf)
  if not config.get().autosave.enabled then
    return
  end
  if not (api.nvim_buf_is_valid(buf) and M.attached[buf]) then
    return
  end
  if not vim.bo[buf].modified or api.nvim_buf_get_name(buf) == '' then
    return
  end
  autosaving = true
  local ok, err = pcall(api.nvim_buf_call, buf, function()
    vim.cmd('silent keepalt noautocmd write')
  end)
  autosaving = false
  if not ok then
    require('coop.events').emit('autosave_failed', {
      file = api.nvim_buf_get_name(buf),
      error = tostring(err),
    })
  end
end

function M.request_autosave(buf)
  local entry = M.attached[buf]
  if not entry then
    return
  end
  if not entry.save_timer then
    entry.save_timer = util.uv.new_timer()
  end
  entry.save_timer:stop()
  entry.save_timer:start(config.get().autosave.debounce_ms, 0, vim.schedule_wrap(function()
    save_buf(buf)
  end))
end

local function define_highlights()
  local hl = api.nvim_set_hl
  hl(0, 'CoopPopup', { link = 'NormalFloat', default = true })
  hl(0, 'CoopPopupBorder', { link = 'FloatBorder', default = true })
  hl(0, 'CoopSign', { link = 'DiagnosticSignInfo', default = true })
  hl(0, 'CoopTyped', { link = 'DiffAdd', default = true })
  hl(0, 'CoopReplacing', { link = 'DiffDelete', default = true })
end

function M.setup(opts)
  config.set(opts)
  define_highlights()
  if config.get().auto_start then
    M.ensure_started()
  end
end

local function events()
  return require('coop.events')
end

local function attachable(buf)
  if not api.nvim_buf_is_valid(buf) then
    return false
  end
  if vim.bo[buf].buftype ~= '' then
    return false
  end
  return api.nvim_buf_get_name(buf) ~= ''
end

local function flush_changes(buf)
  local entry = M.attached[buf]
  if not (entry and entry.pending) then
    return
  end
  local pending = entry.pending
  entry.pending = nil
  if not api.nvim_buf_is_valid(buf) then
    return
  end
  require('coop.comments').scan(buf)
  events().emit('buffer_changed', {
    file = api.nvim_buf_get_name(buf),
    tick = api.nvim_buf_get_changedtick(buf),
    first_line = pending.first,
    last_line = pending.last,
  })
end

local function note_user_change(buf, tick, first, last)
  local entry = M.attached[buf]
  if not entry then
    return
  end
  require('coop.typing').user_changed(buf, first, last)
  local p = entry.pending or { first = first, last = last }
  p.first = math.min(p.first, first)
  p.last = math.max(p.last, last)
  entry.pending = p
  M.request_autosave(buf)
  if not entry.debounce then
    entry.debounce = util.uv.new_timer()
  end
  entry.debounce:stop()
  entry.debounce:start(config.get().debounce_ms, 0, vim.schedule_wrap(function()
    flush_changes(buf)
  end))
end

function M.attach(buf)
  if M.attached[buf] or not attachable(buf) then
    return M.attached[buf] ~= nil
  end
  local entry = { pending = nil, debounce = nil }
  M.attached[buf] = entry

  local ok = api.nvim_buf_attach(buf, false, {
    on_lines = function(_, b, tick, first, last_old, last_new)
      if not M.attached[b] then
        return true
      end
      if events().is_own_now() then
        return
      end
      local last = math.max(last_old, last_new)
      vim.schedule(function()
        note_user_change(b, tick, first + 1, last)
      end)
    end,
    on_reload = function(_, b)
      vim.schedule(function()
        if M.attached[b] then
          require('coop.comments').scan(b)
          events().emit('buffer_changed', {
            file = api.nvim_buf_get_name(b),
            tick = api.nvim_buf_get_changedtick(b),
            reloaded = true,
          })
        end
      end)
    end,
    on_detach = function(_, b)
      vim.schedule(function()
        if M.attached[b] then
          M.attached[b] = nil
          require('coop.comments').drop_buf(b)
          events().emit('buffer_detached', { buf = b })
        end
      end)
    end,
  })

  if not ok then
    M.attached[buf] = nil
    return false
  end

  events().emit('attached', {
    file = api.nvim_buf_get_name(buf),
    lines = api.nvim_buf_line_count(buf),
  })
  require('coop.comments').scan(buf)
  return true
end

function M.attach_file(path)
  local full = vim.fn.fnamemodify(path, ':p')
  if vim.fn.filereadable(full) == 0 and vim.fn.bufexists(full) == 0 then
    error('file not found: ' .. full)
  end
  local buf = vim.fn.bufadd(full)
  vim.fn.bufload(buf)
  vim.bo[buf].buflisted = true
  if not M.attach(buf) then
    error('could not attach: ' .. full)
  end
  if not M.active_buf then
    M.active_buf = buf
  end
  return buf
end

local function set_active(buf)
  if M.active_buf == buf then
    return
  end
  M.active_buf = buf
  events().emit('active_buffer', { file = api.nvim_buf_get_name(buf) })
end

function M.ensure_started()
  if M.started then
    return
  end
  M.started = true
  M.session_dir = util.session_dir()
  events().init(M.session_dir)
  define_highlights()

  augroup = api.nvim_create_augroup('CoopSession', { clear = true })

  api.nvim_create_autocmd('BufEnter', {
    group = augroup,
    callback = function(ev)
      if not attachable(ev.buf) then
        return
      end
      if config.get().auto_attach then
        M.attach(ev.buf)
      end
      if M.attached[ev.buf] then
        set_active(ev.buf)
      end
    end,
  })

  api.nvim_create_autocmd('FileChangedShell', {
    group = augroup,
    callback = function(ev)
      if not M.attached[ev.buf] then
        return
      end
      local file = api.nvim_buf_get_name(ev.buf)
      if vim.v.fcs_reason == 'deleted' then
        vim.v.fcs_choice = ''
        events().emit('conflict', { file = file, reason = 'file deleted on disk' })
      elseif vim.bo[ev.buf].modified then
        vim.v.fcs_choice = ''
        events().emit('conflict', {
          file = file,
          reason = 'disk changed while buffer has unsaved edits — buffer kept',
        })
      else
        vim.v.fcs_choice = 'reload'
        events().emit('file_reloaded', { file = file })
      end
    end,
  })

  api.nvim_create_autocmd('BufWritePost', {
    group = augroup,
    callback = function(ev)
      if M.attached[ev.buf] and not autosaving then
        events().emit('saved', { file = api.nvim_buf_get_name(ev.buf) })
      end
    end,
  })

  api.nvim_create_autocmd({ 'FocusLost', 'BufLeave' }, {
    group = augroup,
    callback = function(ev)
      if M.attached[ev.buf] then
        save_buf(ev.buf)
      end
    end,
  })

  api.nvim_create_autocmd({ 'FocusGained', 'CursorHold' }, {
    group = augroup,
    callback = function()
      pcall(vim.cmd, 'silent! checktime')
    end,
  })

  api.nvim_create_autocmd('VimLeavePre', {
    group = augroup,
    callback = function()
      events().emit('session_ended', {})
    end,
  })

  checktime_timer = util.uv.new_timer()
  checktime_timer:start(
    config.get().checktime_interval_ms,
    config.get().checktime_interval_ms,
    vim.schedule_wrap(function()
      pcall(vim.cmd, 'silent! checktime')
    end)
  )

  events().emit('session_started', {
    socket = vim.v.servername,
    cwd = vim.fn.getcwd(),
    session_dir = M.session_dir,
  })

  vim.schedule(function()
    local buf = api.nvim_get_current_buf()
    if attachable(buf) and config.get().auto_attach then
      if M.attach(buf) then
        set_active(buf)
      end
    end
  end)
end

function M.stop()
  if not M.started then
    return
  end
  require('coop.typing').cancel_all()
  require('coop.indicator').hide()
  require('coop.chatbox').close()
  events().emit('session_ended', {})
  if augroup then
    pcall(api.nvim_del_augroup_by_id, augroup)
    augroup = nil
  end
  if checktime_timer then
    checktime_timer:stop()
    checktime_timer = nil
  end
  for buf, entry in pairs(M.attached) do
    if entry.debounce then
      entry.debounce:stop()
    end
    if entry.save_timer then
      entry.save_timer:stop()
    end
    require('coop.comments').drop_buf(buf)
  end
  M.attached = {}
  M.active_buf = nil
  M.started = false
end

function M.target_buf(file)
  if file and file ~= '' then
    return M.attach_file(file)
  end
  if M.active_buf and api.nvim_buf_is_valid(M.active_buf) then
    return M.active_buf
  end
  local buf = api.nvim_get_current_buf()
  if attachable(buf) then
    M.attach(buf)
    set_active(buf)
    return buf
  end
  error('no attached buffer — open a file in nvim first')
end

function M.state()
  local out = {
    ok = true,
    session = {
      dir = M.session_dir,
      events = require('coop.events').path,
      socket = vim.v.servername,
      pid = vim.fn.getpid(),
    },
    attached = {},
    ops = require('coop.typing').status(),
    comments = require('coop.comments').list(),
  }
  for buf in pairs(M.attached) do
    if api.nvim_buf_is_valid(buf) then
      out.attached[#out.attached + 1] = api.nvim_buf_get_name(buf)
    end
  end
  if M.active_buf and api.nvim_buf_is_valid(M.active_buf) then
    out.active = {
      file = api.nvim_buf_get_name(M.active_buf),
      lines = api.nvim_buf_line_count(M.active_buf),
      tick = api.nvim_buf_get_changedtick(M.active_buf),
      modified = vim.bo[M.active_buf].modified,
    }
  end
  return out
end

return M
