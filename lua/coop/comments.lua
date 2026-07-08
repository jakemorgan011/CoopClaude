local config = require('coop.config')
local events = require('coop.events')

local api = vim.api
local ns = api.nvim_create_namespace('coop_comments')

local M = {}

local tracked = {}
local next_id = 0

local leaders = { '--', '//', '#', ';;', ';', '%', '"', '/*', '<!--' }

local function comment_leaders(buf)
  local out = {}
  local cs = vim.bo[buf].commentstring or ''
  local prefix = cs:match('^(.-)%%s')
  if prefix and vim.trim(prefix) ~= '' then
    out[#out + 1] = vim.trim(prefix)
  end
  for _, l in ipairs(leaders) do
    out[#out + 1] = l
  end
  return out
end

local function body_of(buf, line, tag_end)
  local body = line:sub(tag_end + 1):gsub('^%s*:?%s*', '')
  local cs = vim.bo[buf].commentstring or ''
  local suffix = cs:match('%%s(.*)$')
  if suffix and vim.trim(suffix) ~= '' then
    suffix = vim.trim(suffix)
    if body:sub(-#suffix) == suffix then
      body = body:sub(1, -#suffix - 1)
    end
  end
  return vim.trim(body)
end

local function mark_row(entry)
  local pos = api.nvim_buf_get_extmark_by_id(entry.buf, ns, entry.mark, {})
  if not pos or #pos == 0 then
    return nil
  end
  return pos[1]
end

function M.scan(buf)
  if not api.nvim_buf_is_valid(buf) then
    return
  end
  local tag = config.get().comment_tag
  local file = api.nvim_buf_get_name(buf)
  local lines = api.nvim_buf_get_lines(buf, 0, -1, false)

  local found = {}
  for i, line in ipairs(lines) do
    local s, e = line:find(tag, 1, true)
    if s then
      found[i - 1] = { col = s - 1, text = body_of(buf, line, e) }
    end
  end

  for id, entry in pairs(tracked) do
    if entry.buf == buf then
      local row = mark_row(entry)
      local hit = row and found[row]
      if not hit then
        tracked[id] = nil
        pcall(api.nvim_buf_del_extmark, buf, ns, entry.mark)
        events.emit('comment_removed', { id = id, file = file })
      else
        if hit.text ~= entry.text then
          entry.text = hit.text
          events.emit('comment_updated', { id = id, line = row + 1, text = hit.text, file = file })
        end
        found[row] = nil
      end
    end
  end

  for row, hit in pairs(found) do
    next_id = next_id + 1
    local id = 'c' .. next_id
    local mark = api.nvim_buf_set_extmark(buf, ns, row, hit.col, {})
    tracked[id] = { buf = buf, mark = mark, text = hit.text }
    events.emit('comment_added', { id = id, line = row + 1, text = hit.text, file = file })
  end
end

function M.resolve(id)
  local entry = tracked[id]
  if not entry then
    return false, 'no such comment: ' .. tostring(id)
  end
  local buf = entry.buf
  if not api.nvim_buf_is_valid(buf) then
    return false, 'buffer gone'
  end
  local row = mark_row(entry)
  if not row then
    return false, 'comment position lost'
  end

  local tag = config.get().comment_tag
  local line = api.nvim_buf_get_lines(buf, row, row + 1, false)[1] or ''
  local tag_start = line:find(tag, 1, true)
  if not tag_start then
    return false, 'comment no longer on its line'
  end

  local cut = nil
  for _, leader in ipairs(comment_leaders(buf)) do
    local init = 1
    while true do
      local s = line:find(leader, init, true)
      if not s or s > tag_start then
        break
      end
      if not cut or s > cut then
        cut = s
      end
      init = s + 1
    end
  end

  local new_line
  if cut then
    new_line = line:sub(1, cut - 1):gsub('%s+$', '')
  else
    new_line = ''
  end

  events.begin_own()
  pcall(api.nvim_buf_call, buf, function()
    if new_line == '' then
      api.nvim_buf_set_lines(buf, row, row + 1, false, {})
    else
      api.nvim_buf_set_lines(buf, row, row + 1, false, { new_line })
    end
  end)
  events.end_own()

  pcall(api.nvim_buf_del_extmark, buf, ns, entry.mark)
  tracked[id] = nil
  events.emit('comment_removed', { id = id, resolved = true, file = api.nvim_buf_get_name(buf) })
  pcall(require('coop').request_autosave, buf)
  return true
end

function M.list()
  local out = {}
  for id, entry in pairs(tracked) do
    if api.nvim_buf_is_valid(entry.buf) then
      local row = mark_row(entry)
      if row then
        out[#out + 1] = {
          id = id,
          line = row + 1,
          text = entry.text,
          file = api.nvim_buf_get_name(entry.buf),
        }
      end
    end
  end
  table.sort(out, function(a, b)
    if a.file ~= b.file then
      return a.file < b.file
    end
    return a.line < b.line
  end)
  return out
end

function M.drop_buf(buf)
  for id, entry in pairs(tracked) do
    if entry.buf == buf then
      tracked[id] = nil
    end
  end
end

return M
