local T = dofile((debug.getinfo(1, "S").source:match("^@(.*/)") or "./") .. "../../test/framework.lua")
local D = require("plugins.natsume.dragwindows")

T.it("60 / 120 次每秒移动和失效通知都不读窗口；停顿与松手重新读取", function()
  for _, hz in ipairs({ 60, 120 }) do
    local d, reads = D.new({ 1 }, 0), 0
    local function read(fresh)
      T.eq(fresh, true)
      reads = reads + 1
      return { reads + 1 }
    end
    for i = 1, hz do
      d:moved(i / hz)
      if i == math.floor(hz / 2) then d:invalidate() end
      T.eq(d:refresh(i / hz, read), false)
    end
    T.eq(reads, 0)
    T.eq(d:refresh(1.09, read), false)
    T.eq(d:refresh(1.11, read), true)
    T.eq(d.windows[1], 2)
    T.eq(d:refresh(1.15, read), false)
    d:invalidate()
    T.eq(d:refresh(1.16, read), true)
    d:moved(1.17)
    T.eq(d:refresh(1.17, read, true), true)
    T.eq(d.windows[1], 4)
  end
end)

T.it("工作区按显示器复用，刷新窗口后重算全屏与可用区", function()
  local a = { getUUID = function() return "a" end }
  local b = { getUUID = function() return "b" end }
  local d, count = D.new({}, 0), 0
  local function viewport(_, wins) count = count + 1; return wins end
  T.eq(d:viewport(a, viewport), d:viewport(a, viewport))
  d:viewport(b, viewport); d:viewport(a, viewport)
  T.eq(count, 2)
  d:refresh(.31, function() return { 3 } end)
  T.eq(d:viewport(a, viewport)[1], 3)
  T.eq(count, 3)
end)
T.done()
