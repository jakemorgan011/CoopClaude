local M = {}

function M.load(path)
  local f = io.open(path, 'r')
  if not f then
    return nil, 'cannot open ' .. path
  end
  local verts, faces = {}, {}
  for line in f:lines() do
    local head = line:sub(1, 2)
    if head == 'v ' then
      local x, y, z = line:match('^v%s+(%-?[%d%.eE%-+]+)%s+(%-?[%d%.eE%-+]+)%s+(%-?[%d%.eE%-+]+)')
      if x then
        verts[#verts + 1] = { tonumber(x), tonumber(y), tonumber(z) }
      end
    elseif head == 'f ' then
      local idx = {}
      for tok in line:gmatch('%S+') do
        if tok ~= 'f' then
          local i = tonumber(tok:match('^(%-?%d+)'))
          if i then
            if i < 0 then
              i = #verts + 1 + i
            end
            idx[#idx + 1] = i
          end
        end
      end
      for k = 2, #idx - 1 do
        faces[#faces + 1] = { idx[1], idx[k], idx[k + 1] }
      end
    end
  end
  f:close()
  if #verts == 0 or #faces == 0 then
    return nil, 'no geometry in ' .. path
  end

  local lo = { math.huge, math.huge, math.huge }
  local hi = { -math.huge, -math.huge, -math.huge }
  for _, v in ipairs(verts) do
    for a = 1, 3 do
      lo[a] = math.min(lo[a], v[a])
      hi[a] = math.max(hi[a], v[a])
    end
  end
  local extent = math.max(hi[1] - lo[1], hi[2] - lo[2], hi[3] - lo[3])
  if extent == 0 then
    extent = 1
  end
  local s = 2 / extent
  for _, v in ipairs(verts) do
    for a = 1, 3 do
      v[a] = (v[a] - (lo[a] + hi[a]) / 2) * s
    end
  end

  return { verts = verts, faces = faces }
end

return M
