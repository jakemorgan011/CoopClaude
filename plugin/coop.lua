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

local AUTO_FLAGS = {
  auto = { '--permission-mode', 'auto', '--allowedTools', 'Bash(coop:*)' },
}

local function read_protocol()
  local f = io.open(plugin_root() .. '/PROTOCOL.md')
  if not f then
    return nil
  end
  local text = f:read('*a')
  f:close()
  return text
end

local function claude_argv(fargs, bang)
  local cfg = require('coop.config').get()
  local argv = { 'claude' }
  local protocol = read_protocol()
  if #fargs > 0 then
    vim.list_extend(argv, fargs)
  elseif not bang then
    argv[#argv + 1] = protocol
        and 'Follow the coop pairing protocol in your system prompt. '
          .. 'Check `coop status` and start the loop.'
      or 'Run `coop brief` and follow those instructions exactly. '
        .. 'Check `coop status` and start the pairing loop.'
  end
  -- flags AFTER the prompt: --allowedTools is variadic and eats
  -- any bare argument that follows it
  if protocol then
    vim.list_extend(argv, { '--append-system-prompt', protocol })
  end
  if cfg.claude_effort then
    vim.list_extend(argv, { '--effort', cfg.claude_effort })
  end
  if cfg.claude_autocompact then
    vim.list_extend(argv, { '--autocompact', cfg.claude_autocompact })
  end
  -- user flags last so they win over the defaults above
  vim.list_extend(argv, cfg.claude_flags or {})
  vim.list_extend(argv, AUTO_FLAGS[cfg.claude_auto] or {})
  return argv
end

local function claude_env()
  return {
    PATH = plugin_root() .. '/bin:' .. (vim.env.PATH or ''),
    COOP_NVIM = vim.v.servername,
  }
end

-- :CoopEntity = the whole package: body up, claude spawned behind it.
-- :CoopEntity! = body only, no agent (lava lamp mode)
vim.api.nvim_create_user_command('CoopEntity', function(cmd_opts)
  coop().ensure_started()
  local entity = require('coop.entity')
  if entity.is_open() then
    entity.close()
    return
  end
  if not entity.open(cmd_opts.fargs[1]) then
    return
  end
  local box = require('coop.chatbox')
  if not cmd_opts.bang and not box.has_terminal() then
    box.spawn(claude_argv({}, false), claude_env())
    vim.notify('coop: entity up, claude running behind it (:CoopChat for the box)')
  end
end, { nargs = '?', bang = true, complete = 'file' })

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
  local box = require('coop.chatbox')
  local argv = claude_argv(cmd_opts.fargs, cmd_opts.bang)
  if require('coop.entity').is_open() then
    box.spawn(argv, claude_env())
    vim.notify('coop: claude running behind the entity (:CoopChat for the box)')
  else
    box.open(argv, claude_env())
  end
end, { nargs = '*', bang = true })

vim.api.nvim_create_user_command('CoopChat', function()
  require('coop.chatbox').toggle()
end, {})

vim.api.nvim_create_user_command('CoopKill', function()
  require('coop.entity').close()
  require('coop.chatbox').shutdown()
  vim.notify('coop: entity dismissed, claude killed')
end, {})
