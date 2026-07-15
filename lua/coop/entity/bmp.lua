-- minimal reader for what sips emits: 24-bit uncompressed BMP,
-- top-down (negative height) or bottom-up. colors come back as
-- '#rrggbb' strings quantized to 4 bits/channel to keep the
-- highlight-group count bounded
local M = {}

local function u16(s, o)
  return s:byte(o) + s:byte(o + 1) * 256
end

local function u32(s, o)
  return s:byte(o) + s:byte(o + 1) * 256 + s:byte(o + 2) * 65536 + s:byte(o + 3) * 16777216
end

local function i32(s, o)
  local v = u32(s, o)
  if v >= 2147483648 then
    v = v - 4294967296
  end
  return v
end

local function quant(v)
  return math.floor(v / 16) * 17
end

function M.load(path)
  local f = io.open(path, 'rb')
  if not f then
    return nil, 'cannot open ' .. path
  end
  local s = f:read('*a')
  f:close()
  if #s < 54 or s:sub(1, 2) ~= 'BM' then
    return nil, 'not a bmp: ' .. path
  end
  local off = u32(s, 11)
  local w = i32(s, 19)
  local h = i32(s, 23)
  local bpp = u16(s, 29)
  local comp = u32(s, 31)
  if bpp ~= 24 or comp ~= 0 then
    return nil, 'need a 24-bit uncompressed bmp: ' .. path
  end
  local topdown = h < 0
  h = math.abs(h)
  local stride = math.floor((w * 3 + 3) / 4) * 4
  local rows = {}
  for y = 1, h do
    local sy = topdown and y or (h - y + 1)
    local base = off + (sy - 1) * stride
    local row = {}
    for x = 1, w do
      local p = base + (x - 1) * 3 + 1
      local b, g, r = s:byte(p, p + 2)
      row[x] = string.format('#%02x%02x%02x', quant(r), quant(g), quant(b))
    end
    rows[y] = row
  end
  return { w = w, h = h, rows = rows }
end

return M
