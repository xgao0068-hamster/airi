-- 屏幕变暗 / 变亮时她做个动作（11-12，美术检验通过的「屏幕变暗」「屏幕突然变亮」，以前没有可靠的触发）。三个来源：
--   1. 亮度：5 秒读一次内建屏的亮度（hs.brightness，台式机没有内建屏读不到就不读），比上一次低 20 以上 → 变暗，高 30 以上 → 突然变亮。
--      锁屏、睡着时不读，解锁 / 醒来后头 10 秒不算（系统自己在拉亮度）。自动亮度是慢慢变的，5 秒里很少差这么多
--   2. 外观：系统切到深色 → 变暗，切回浅色 → 突然变亮（AppleInterfaceThemeChangedNotification；自动外观傍晚切换时也会来）
--   3. 解锁：屏幕亮起来、她又看得见了 → 2 秒后突然变亮（挡一下光）。只在这次解锁她不说话时（不是早上第一次招呼、
--      离开不到「回来时说一句」的时长）——要说话的那次她挥手，不叠动作（watch/unlock.lua 发 unlockedQuiet）
-- 做不做由 D.act 定：开会、勿扰、全屏、游戏、微信、专注、安静的应用、藏着、锁屏、离开、在用时不动；变暗、变亮各自 1 分钟最多一次。
-- 开关：设置 desktop.screen（面板「她看见的事」），默认开。
local Sc = {}

Sc.DROP, Sc.RISE = 20, 30

-- 纯逻辑：上一次亮度 a、这一次 b（0–100）→ "screenDim" / "screenBright" / nil
function Sc.pick(a, b)
  if not (a and b) then return nil end
  if a - b >= Sc.DROP then return "screenDim" end
  if b - a >= Sc.RISE then return "screenBright" end
  return nil
end

function Sc.start(D)
  local C, F = D.ctx, D.flags
  local last, quietUntil = nil, 0
  local function on() return D.cfg.screen ~= false end
  local function act(f) if on() then return D.act(f == "screenDim" and "dim" or "bright", f) end end

  local function read() local ok, v = pcall(hs.brightness.get); return ok and tonumber(v) or nil end
  if read() then
    C.keep(hs.timer.doEvery(5, function()
      if F.locked then last = nil; return end
      local v = read()
      if D.now() < quietUntil then last = v; return end
      local f = Sc.pick(last, v)
      last = v
      if f then act(f) end
    end))
  end
  D.on("wake", function() quietUntil = D.now() + 10; last = nil end)

  C.keep(hs.distributednotifications.new(function()
    C.after(0.5, function() act(hs.host.interfaceStyle() == "Dark" and "screenDim" or "screenBright") end)
  end, "AppleInterfaceThemeChangedNotification"):start())

  D.on("unlockedQuiet", function() C.after(2, function() act("screenBright") end) end)

  Sc.test = { pick = Sc.pick, bright = function() return act("screenBright") end, dim = function() return act("screenDim") end }
  return Sc
end

return Sc
