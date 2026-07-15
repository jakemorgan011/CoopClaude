-- usage: nvim --headless -l tests/entity_bench.lua <model.obj> [cols] [rows] [frames]
local script = debug.getinfo(1, 'S').source:sub(2)
local root = vim.fn.fnamemodify(script, ':h:h')
package.path = root .. '/lua/?.lua;' .. root .. '/lua/?/init.lua;' .. package.path

local obj = require('coop.entity.obj')
local raster = require('coop.entity.raster')

local path = arg[1] or (root .. '/assets/spiky.obj')
local cols = tonumber(arg[2]) or 32
local rows = tonumber(arg[3]) or 13
local frames = tonumber(arg[4]) or 200

local model, err = obj.load(path)
if not model then
  print('bench: ' .. err)
  os.exit(1)
end

local w, h = cols, rows * 2
local grid = raster.new_grid(w, h)

local hrtime = vim.uv.hrtime
local t0 = hrtime()
for f = 1, frames do
  raster.render(model, grid, w, h, f * 0.011, f * 0.017, f * 0.007, math.sin(f * 0.08) * 0.08, math.floor(f / 10))
end
local ms = (hrtime() - t0) / 1e6 / frames

raster.render(model, grid, w, h, 0.6, 0.9, 0.15, 0, 12)
local glyph = { [0] = ' ', '.', ',', '-', '=', 'o', '#' }
print(('model: %s  (%d verts, %d tris)'):format(vim.fn.fnamemodify(path, ':t'), #model.verts, #model.faces))
print(('grid: %dx%d px (%dx%d cells)  avg %.3f ms/frame  max %.0f fps'):format(w, h, cols, rows, ms, 1000 / ms))
print('bands: ' .. table.concat(raster.colors, ' '))
print(('+' .. string.rep('-', w) .. '+'))
for r = 1, h do
  local line = {}
  for c = 1, w do
    line[c] = glyph[grid[r][c]]
  end
  print('|' .. table.concat(line) .. '|')
end
print(('+' .. string.rep('-', w) .. '+'))
