-- 假屏幕按物理像素返回红色分量，假 tap 驱动真实的取色入口。
local T = dofile((debug.getinfo(1, "S").source:match("^@(.*/)") or "./") .. "../../test/framework.lua")
local F = T.fake
local types = { mouseMoved = 5, leftMouseDragged = 6, leftMouseDown = 1, leftMouseUp = 2, rightMouseDown = 3, keyDown = 10 }
local mouse, sample, tint, periodic = { x = 20, y = 20 }, 0, 0, {}
local screen = {
  id = function() return 1 end,
  fullFrame = function() return { x = 0, y = 0, w = 500, h = 500 } end,
  currentMode = function() return { scale = 2 } end,
  snapshot = function(_, frame)
    sample = sample + 1
    return { colorAt = function(_, p) return { red = (2 * frame.x + p.x + tint) / 255, green = 0, blue = 0 } end }
  end,
}
hs.mouse = { absolutePosition = function() return mouse end, getCurrentScreen = function() return screen end }
hs.canvas = { windowLevels = { cursor = 1 }, new = function()
  local cv = {}
  function cv:appendElements(els) for i, el in ipairs(els) do self[i] = el end end
  return setmetatable(cv, { __index = function() return function() end end })
end }
local onEvent
hs.eventtap.event.types = types
hs.eventtap.new = function(_, cb)
  onEvent = cb
  return { start = function() end, stop = function() end }
end
local every = hs.timer.doEvery
hs.timer.doEvery = function(sec, fn)
  local t = every(sec, fn)
  periodic[#periodic + 1] = t
  return t
end
local function event(kind, code)
  onEvent({ getType = function() return types[kind] end, getKeyCode = function() return code end })
end
local picker = require("plugins.launcher-color.picker")

T.it("静止不排帧，移动、拖动和方向键合成一帧，确认同一像素也读新颜色", function()
  local result
  picker.start(function(c) result = c end)
  T.eq(sample, 1)
  T.eq(F.tickEvery(periodic, 1 / 60, 60), 0, "静止一秒没有周期回调")
  T.eq(#F.timers, 0)
  mouse.x = 25
  event("mouseMoved"); event("leftMouseDragged"); event("keyDown", 124)
  T.eq(sample, 1)
  T.eq(#F.timers, 1)
  T.eq(F.timers[1].sec, 1 / 60)
  F.advance(1000 / 60); F.fire()
  T.eq(sample, 2)
  tint = 1
  event("leftMouseDown")
  F.fire()
  T.eq(result, "#340000", "25 点 × 2 + 方向键 1 像素 + 同点换色 1")
  T.eq(sample, 3)
  T.eq(picker.active(), false)
end)

T.it("刷新前回车取微调后的点；取消后旧帧不能画到新面板", function()
  local result
  mouse.x, tint = 30, 0
  picker.start(function(c) result = c end)
  event("keyDown", 123); event("keyDown", 36)
  F.fire()
  T.eq(result, "#3B0000")
  picker.start(function() end)
  event("mouseMoved")
  picker.cancel()
  picker.start(function() end)
  local before = sample
  F.fire()
  T.eq(sample, before)
  picker.cancel()
end)

T.done()
