local M = {}

M.defaults = {
  typing = {
    cps = 45,
    jitter = 0.4,
    newline_pause_ms = 105,
    word_pause_ms = 50,
    word_pause_chance = 0.08,
    think_pause_ms = 260,
    think_chance = 0.02,
    highlight_ms = 450,
  },
  autosave = {
    enabled = true,
    debounce_ms = 1500,
  },
  popup = {
    enabled = true,
    show_done_ms = 1200,
  },
  chatbox = {
    width = 60,
    height = 14,
    border = 'rounded',
    follow = true,
    redock_ms = 4000,
  },
  entity = {
    scale = 0.35, -- ratio of the terminal; the entity grows with the window
    width = 32, -- fixed size fallback, used when scale = 0
    height = 13,
    spin = 0.35, -- rotation speed multiplier
    fps = 22,
    obj = nil, -- defaults to bundled cuby.obj
    bg = nil, -- background bmp; 'none' for transparent, defaults to bluesky
    border = 'none',
    follow = true,
    redock_ms = 4000,
    ghost = true, -- fade when over the work site or near the cursor
    ghost_alpha = 0.01, -- 0.0 invisible .. 1.0 opaque while ghosted
    slide_ms = 250, -- travel time between spots; 0 teleports
  },
  -- 'auto': claude's auto permission mode + coop CLI always allowed
  -- 'off':  normal prompting (only sane with the box visible)
  claude_auto = 'auto',
  -- pairing turns are small edits; low effort keeps thinking short.
  -- false = inherit the user's saved default
  claude_effort = 'low',
  -- compact early: all coop state lives outside the chat, so a small
  -- context window costs nothing and keeps turns fast. false = CLI default
  claude_autocompact = '100k',
  -- extra argv for the claude CLI, yours to fill in setup()
  claude_flags = {},
  comment_tag = '@claude',
  auto_attach = true,
  debounce_ms = 700,
  checktime_interval_ms = 1250,
}

M.opts = vim.deepcopy(M.defaults)

function M.set(user)
  M.opts = vim.tbl_deep_extend('force', M.opts, user or {})
end

function M.get()
  return M.opts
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

function M.apply_kv(kv)
  local patch = {}
  for k, v in pairs(kv) do
    local val = tonumber(v)
    if val == nil then
      if v == 'true' then
        val = true
      elseif v == 'false' then
        val = false
      else
        val = v
      end
    end
    if typing_keys[k] then
      patch.typing = patch.typing or {}
      patch.typing[k] = val
    elseif k == 'autosave' then
      patch.autosave = { enabled = val }
    elseif k == 'autosave_debounce_ms' then
      patch.autosave = { debounce_ms = val }
    elseif k == 'popup' then
      patch.popup = { enabled = val }
    elseif k:match('^chatbox_') then
      patch.chatbox = patch.chatbox or {}
      patch.chatbox[k:sub(9)] = val
    elseif k:match('^entity_') then
      patch.entity = patch.entity or {}
      patch.entity[k:sub(8)] = val
    else
      patch[k] = val
    end
  end
  M.set(patch)
  return M.opts
end

return M
