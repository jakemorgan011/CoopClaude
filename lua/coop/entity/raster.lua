--[[
  software cel rasterizer for the entity float

     model verts (unit cube)
          |  rotate xyz (frame-driven, all 3 axes)
          v
     view space ---- face normal -> lambert -> band (1..4)
          |  ortho project
          v
     pixel grid W x H (H = 2 * float rows, half-block pixels)
          |  painter's sort far -> near, backface cull
          v
     grid[row][col] = band index (0 = empty)
]]

local M = {}

-- house palette: 4-band toon from ps_site2/toon.frag
M.colors = { '#f5f5f5', '#dedede', '#9c9c9c', '#f2334d' }

-- half-lambert thresholds: t = dot * 0.5 + 0.5, so backfacing-from-light
-- still lands in band 3 unless it's really in the hole
local BAND_HI = 0.80
local BAND_MID = 0.62
local BAND_LO = 0.38

local LIGHT = { 0.42, 0.78, 0.46 }

local sqrt = math.sqrt
local floor = math.floor
local min = math.min
local max = math.max

local function band_of(t)
  if t > BAND_HI then
    return 1
  elseif t > BAND_MID then
    return 2
  elseif t > BAND_LO then
    return 3
  end
  return 4
end

local ll = sqrt(LIGHT[1] ^ 2 + LIGHT[2] ^ 2 + LIGHT[3] ^ 2)
local lx, ly, lz = LIGHT[1] / ll, LIGHT[2] / ll, LIGHT[3] / ll

function M.new_grid(w, h)
  local g = {}
  for r = 1, h do
    local row = {}
    for c = 1, w do
      row[c] = 0
    end
    g[r] = row
  end
  return g
end

local function fill(grid, w, h, x1, y1, x2, y2, x3, y3, band)
  local d = (y2 - y3) * (x1 - x3) + (x3 - x2) * (y1 - y3)
  if d == 0 then
    return
  end
  local minx = max(1, floor(min(x1, x2, x3)))
  local maxx = min(w, floor(max(x1, x2, x3)) + 1)
  local miny = max(1, floor(min(y1, y2, y3)))
  local maxy = min(h, floor(max(y1, y2, y3)) + 1)
  for py = miny, maxy do
    local sy = py + 0.5
    local row = grid[py]
    for px = minx, maxx do
      local sx = px + 0.5
      local w1 = ((y2 - y3) * (sx - x3) + (x3 - x2) * (sy - y3)) / d
      if w1 >= 0 then
        local w2 = ((y3 - y1) * (sx - x3) + (x1 - x3) * (sy - y3)) / d
        if w2 >= 0 and w1 + w2 <= 1 then
          row[px] = band
        end
      end
    end
  end
end

-- reused across frames to keep the gc quiet
local tx, ty, tz = {}, {}, {}
local order, keyz, bands = {}, {}, {}

function M.render(model, grid, w, h, rx, ry, rz, bob)
  local verts, faces = model.verts, model.faces
  local cx, sx = math.cos(rx), math.sin(rx)
  local cy, sy = math.cos(ry), math.sin(ry)
  local cz, sz = math.cos(rz), math.sin(rz)
  bob = bob or 0

  for r = 1, h do
    local row = grid[r]
    for c = 1, w do
      row[c] = 0
    end
  end

  for i = 1, #verts do
    local v = verts[i]
    local x, y, z = v[1], v[2], v[3]
    local y1 = y * cx - z * sx
    local z1 = y * sx + z * cx
    local x2 = x * cy + z1 * sy
    local z2 = -x * sy + z1 * cy
    tx[i] = x2 * cz - y1 * sz
    ty[i] = x2 * sz + y1 * cz + bob
    tz[i] = z2
  end

  local n = 0
  for i = 1, #faces do
    local f = faces[i]
    local a, b, c = f[1], f[2], f[3]
    local ux, uy, uz = tx[b] - tx[a], ty[b] - ty[a], tz[b] - tz[a]
    local vx, vy, vz = tx[c] - tx[a], ty[c] - ty[a], tz[c] - tz[a]
    local nx = uy * vz - uz * vy
    local ny = uz * vx - ux * vz
    local nz = ux * vy - uy * vx
    if nz > 0 then
      local nl = sqrt(nx * nx + ny * ny + nz * nz)
      if nl > 0 then
        local t = (nx * lx + ny * ly + nz * lz) / nl * 0.5 + 0.5
        n = n + 1
        order[n] = i
        keyz[i] = tz[a] + tz[b] + tz[c]
        bands[i] = band_of(t)
      end
    end
  end
  for i = n + 1, #order do
    order[i] = nil
  end
  table.sort(order, function(p, q)
    return keyz[p] < keyz[q]
  end)

  local sw, sh = w * 0.42, h * 0.42
  local ox, oy = w * 0.5, h * 0.5
  for k = 1, n do
    local f = faces[order[k]]
    local a, b, c = f[1], f[2], f[3]
    fill(
      grid, w, h,
      tx[a] * sw + ox, oy - ty[a] * sh,
      tx[b] * sw + ox, oy - ty[b] * sh,
      tx[c] * sw + ox, oy - ty[c] * sh,
      bands[order[k]]
    )
  end
  return grid
end

return M
