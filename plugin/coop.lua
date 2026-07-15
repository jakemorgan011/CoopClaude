if vim.g.loaded_coop then
  return
end
vim.g.loaded_coop = 1

if vim.fn.has('nvim-0.10') == 0 then
  vim.notify('coop.nvim requires nvim 0.10+', vim.log.levels.ERROR)
  return
end

local function coop()
  return require('coop')
end

local function plugin_root()
  local src = debug.getinfo(1, 'S').source:sub(2)
  return vim.fn.fnamemodify(src, ':h:h')
end

vim.api.nvim_create_user_command('CoopStart', function()
  coop().ensure_started()
  vim.notify('coop: session started (' .. coop().session_dir .. ')')
end, {})

vim.api.nvim_create_user_command('CoopStop', function()
  coop().stop()
  vim.notify('coop: session stopped')
end, {})

vim.api.nvim_create_user_command('CoopAttach', function()
  coop().ensure_started()
  if coop().attach(vim.api.nvim_get_current_buf()) then
    vim.notify('coop: attached ' .. vim.fn.expand('%'))
  else
    vim.notify('coop: cannot attach this buffer', vim.log.levels.WARN)
  end
end, {})

vim.api.nvim_create_user_command('CoopStatus', function()
  coop().ensure_started()
  local s = coop().state()
  local lines = {
    'coop session: ' .. s.session.dir,
    'active: ' .. (s.active and s.active.file or 'none'),
    'attached: ' .. #s.attached,
    'pending ops: ' .. #s.ops.queued .. (s.ops.active and ' (+1 typing)' or ''),
    'open comments: ' .. #s.comments,
  }
  vim.notify(table.concat(lines, '\n'))
end, {})

vim.api.nvim_create_user_command('CoopSummon', function(cmd_opts)
  coop().ensure_started()
  local data = {
    file = vim.api.nvim_buf_get_name(0),
    line = vim.api.nvim_win_get_cursor(0)[1],
  }
  if #cmd_opts.fargs > 0 then
    data.message = table.concat(cmd_opts.fargs, ' ')
  end
  require('coop.events').emit('summon', data)
  vim.notify('coop: claude summoned')
end, { nargs = '*' })

vim.api.nvim_create_user_command('CoopEntity', function(cmd_opts)
  coop().ensure_started()
  require('coop.entity').toggle(cmd_opts.fargs[1])
end, { nargs = '?', complete = 'file' })

vim.api.nvim_create_user_command('CoopConfig', function(cmd_opts)
  local kv = {}
  for _, arg in ipairs(cmd_opts.fargs) do
    local k, v = arg:match('^([^=]+)=(.*)$')
    if not k then
      vim.notify('coop: expected key=value, got ' .. arg, vim.log.levels.WARN)
      return
    end
    kv[k] = v
  end
  local opts = require('coop.config').apply_kv(kv)
  vim.notify(('coop: cps=%s autosave=%s'):format(opts.typing.cps, tostring(opts.autosave.enabled)))
end, { nargs = '+' })

vim.api.nvim_create_user_command('CoopClaude', function(cmd_opts)
  coop().ensure_started()
  local bin = plugin_root() .. '/bin'
  local argv = { 'claude' }
  if #cmd_opts.fargs > 0 then
    vim.list_extend(argv, cmd_opts.fargs)
  elseif not cmd_opts.bang then
    argv[#argv + 1] = 'Run `coop brief` and follow those instructions exactly, '
      .. 'especially chat discipline: no greeting, no narration, work silently. '
      .. 'Check `coop status` and start the pairing loop.'
  end
  local box = require('coop.chatbox')
  local env = {
    PATH = bin .. ':' .. (vim.env.PATH or ''),
    COOP_NVIM = vim.v.servername,
  }
  if require('coop.entity').is_open() then
    box.spawn(argv, env)
    vim.notify('coop: claude running behind the entity (:CoopChat for the box)')
  else
    box.open(argv, env)
  end
end, { nargs = '*', bang = true })

vim.api.nvim_create_user_command('CoopChat', function()
  require('coop.chatbox').toggle()
end, {})
