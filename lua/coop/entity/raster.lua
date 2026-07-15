--[[
  software rasterizer for the entity float
  look ported from shader_testing sketch.js (morph.vert + morph.frag)

     model verts (unit cube)
          |  glitch displacement (rand re-rolled every 10 frames)
          |  rotate xyz (slow, frame-driven)
          v
     view space -- clean normal -> lambert * 0.575 -> band (1..6)
          |  ortho project (displaced)
          v
     pixel grid W x H (H = 2 * float rows, half-block pixels)
          |  painter's sort far -> near, backface cull
          v
     grid[row][col] = band index (0 = empty / background)
]]

local M = {}

-- morph.frag posterize ramp: warm whites down to ink
M.colors = { '#ebebf5', '#e6e6e6', '#d6d6d6', '#ababab', '#36364f', '#1a1a1a' }

-- morph.frag: intensity = lambert * 0.575, banded at these thresholds
local SCALE_I = 0.575
local BANDS = { 0.45, 0.35, 0.30, 0.20, 0.15 }

-- morph.vert uNoiseScale, rescaled for a unit-cube model (+20%)
local NOISE_AMT = 0.072

-- model shrink so the body doesn't fill the whole canvas
local MODEL_SCALE = 0.67

-- sketch.js uLightPosition (200,-300,400), p5 y-down flipped to y-up
local LIGHT = { 0.371, 0.557, 0.742 }

local sqrt = math.sqrt
local floor = math.floor
local min = math.min
local max = math.max

local function band_of(t)
  for i = 1, #BANDS do
    if t > BANDS[i] then
      return i
    end
  end
  return 6
end

-- glsl: fract(sin(dot(co, vec2(12.9898, 78.233))) * 43758.5453)
local function grand(x, y)
  local v = math.sin(x * 12.9898 + y * 78.233) * 43758.5453
  return v - floor(v)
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
local dtx, dty, dtz = {}, {}, {}
local ctx_, cty_, ctz_ = {}, {}, {}
local order, keyz, bands = {}, {}, {}

-- jitter: floor(frame/10), 0 disables the glitch displacement
function M.render(model, grid, w, h, rx, ry, rz, bob, jitter)
  local verts, faces = model.verts, model.faces
  local cx, sx = math.cos(rx), math.sin(rx)
  local cy, sy = math.cos(ry), math.sin(ry)
  local cz, sz = math.cos(rz), math.sin(rz)
  bob = bob or 0
  jitter = jitter or 0

  for r = 1, h do
    local row = grid[r]
    for c = 1, w do
      row[c] = 0
    end
  end

  local function rot(x, y, z, out_x, out_y, out_z, i)
    local y1 = y * cx - z * sx
    local z1 = y * sx + z * cx
    local x2 = x * cy + z1 * sy
    local z2 = -x * sy + z1 * cy
    out_x[i] = x2 * cz - y1 * sz
    out_y[i] = x2 * sz + y1 * cz
    out_z[i] = z2
  end

  for i = 1, #verts do
    local v = verts[i]
    local x, y, z = v[1], v[2], v[3]
    rot(x, y, z, ctx_, cty_, ctz_, i)
    if jitter > 0 then
      x = x + grand(2.44 + y * jitter, 0.55 + x) * NOISE_AMT
      y = y + grand(200.55 + x, 15.3 + y * jitter) * NOISE_AMT
      z = z + grand(0.5 * y * jitter, 41023.4 * z) * NOISE_AMT
    end
    rot(x, y, z, dtx, dty, dtz, i)
    dty[i] = dty[i] + bob
  end

  local n = 0
  for i = 1, #faces do
    local f = faces[i]
    local a, b, c = f[1], f[2], f[3]
    local ux, uy, uz = dtx[b] - dtx[a], dty[b] - dty[a], dtz[b] - dtz[a]
    local vx, vy, vz = dtx[c] - dtx[a], dty[c] - dty[a], dtz[c] - dtz[a]
    local dnz = ux * vy - uy * vx
    if dnz > 0 then
      -- light from the undisplaced face so the glitch doesn't strobe
      local cux, cuy, cuz = ctx_[b] - ctx_[a], cty_[b] - cty_[a], ctz_[b] - ctz_[a]
      local cvx, cvy, cvz = ctx_[c] - ctx_[a], cty_[c] - cty_[a], ctz_[c] - ctz_[a]
      local nx = cuy * cvz - cuz * cvy
      local ny = cuz * cvx - cux * cvz
      local nz = cux * cvy - cuy * cvx
      local nl = sqrt(nx * nx + ny * ny + nz * nz)
      if nl > 0 then
        local t = max(0, (nx * lx + ny * ly + nz * lz) / nl) * SCALE_I
        n = n + 1
        order[n] = i
        keyz[i] = dtz[a] + dtz[b] + dtz[c]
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

  local sw, sh = w * 0.42 * MODEL_SCALE, h * 0.42 * MODEL_SCALE
  local ox, oy = w * 0.5, h * 0.5
  for k = 1, n do
    local f = faces[order[k]]
    local a, b, c = f[1], f[2], f[3]
    fill(
      grid, w, h,
      dtx[a] * sw + ox, oy - dty[a] * sh,
      dtx[b] * sw + ox, oy - dty[b] * sh,
      dtx[c] * sw + ox, oy - dty[c] * sh,
      bands[order[k]]
    )
  end
  return grid
end

return M
