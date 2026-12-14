-- 摸她换着来（桌面互动第七批 3，调研第 4 条）：夏目核心摸头时问这里（服务 desktop.touchLine()），挑句子在 lines.lua 的 touchPick：
-- 10 秒内连摸 3 下「……你很闲？」、5 下「……再摸收费。」、8 下她挪开一步；早上「……刚起，别闹。」；过了催睡时间「……还不睡？」
-- （每晚一次）；刚提醒过久坐（10 分钟内）「……站起来了没？」；八次里一次说她自己的今天（人设里有的事改写的一句）；其余照原来的几句随机。
-- 你主动点她，不占开口数。动作照旧用「被摸头」。
local To = {}

function To.start(D)
  local L, C = D.L, D.ctx
  local taps = {}

  function To.line(base)
    local now = hs.timer.secondsSinceEpoch()
    local keep = {}
    for _, t in ipairs(taps) do if now - t < 10 then keep[#keep + 1] = t end end
    keep[#keep + 1] = now
    taps = keep
    local t = os.date("*t", D.now())
    local nightKey = L.dayKey(D.now(), 12)
    local bed = L.inBedWindow(t.hour * 60 + t.min, L.parseHM(D.cfg.bedtime)) and C.state("touchBed") ~= nightKey
    local sit = D.w.sitting and D.w.sitting.nagged and D.w.sitting.nagged()
    local meal = D.w.meal and D.w.meal.nagged and D.w.meal.nagged()
    local text, step = L.touchPick({ taps = #taps, hour = t.hour, bedtime = bed, nagged = sit, mealNag = meal, days = D.daysTogether and D.daysTogether(),
      roll = math.random(8), pick = math.random(100) }, base)
    if text == "……还不睡？" then C.state("touchBed", nightKey) end
    if step then
      taps = {}
      local R, N = C.use("roam"), C.use("natsume")
      if R and N and R.goTo then
        local w = N.where()
        local x = w.x + (w.x + w.w / 2 < w.frame.x + w.frame.w / 2 and 1 or -1) * w.w   -- 往屏幕中间那边挪一个身位
        R.goTo(w.screen, x, "被连摸")
      end
    end
    return text
  end

  To.test = { line = To.line, reset = function() taps = {} end }
  return To
end

return To
