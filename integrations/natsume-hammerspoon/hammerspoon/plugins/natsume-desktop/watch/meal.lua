-- 管你吃饭（桌面互动第七批 5，调研「夏目下一批互动」第 2 条）：两个口子，每顿一天各最多一次，算一小时上限。
--   中午走开回来：饭点（午饭时段开始后 30 分钟 到 结束后 1 小时，默认 12:00–14:30）里解锁或离开回来、离开 ≥ 30 分钟
--     → 「回来了。」换成「回来了。吃的什么？」（unlock.lua 回来时问 D.mealBack）
--   一直没走开：午饭时段（默认 11:30–13:30）里没离开过 20 分钟以上 → 时段过了以后（1 个半小时内）等你停手或切应用时
--     说「……午饭呢？」（等法照久坐）
--   说完 8 秒内点她开聊天卡，这句已在聊天记录最下面，回的话照常进记忆。晚饭同一套，时段默认空着 = 关。
-- 不是整点报时：只在你一直没离开或刚回来时才说。
local Me = {}

function Me.start(D)
  local L, C, F = D.L, D.ctx, D.flags
  local meals = { { key = "lunch", ask = L.mealAsk }, { key = "dinner", ask = L.dinnerAsk } }
  local left = {}          -- 今天这顿在时段里离开过 20 分钟以上：{ lunch = "2026-11-02" }
  local nextTry = 0

  local function nowMin() local t = os.date("*t", D.now()); return t.hour * 60 + t.min end
  local function today() return L.dayKey(D.now(), 4) end
  local function said(k) return C.state("meal." .. k) == today() end
  local function mark(k) C.state("meal." .. k, today()) end

  local function onClick(text)
    return function() local c = C.use("chat"); if c then c.open() end end
  end
  local askedAt = nil      -- 刚问过「……午饭呢？」的时间；之后离开过就清掉（摸她时「……吃了没？」，watch/touch.lua）
  function Me.nagged() return askedAt ~= nil and D.now() - askedAt < 30 * 60 end
  local function say(k, text)
    -- 端着咖啡托盘问（咖啡待机，用户已确认的 P05；状态自带那句就是「午饭呢？咖啡不算。」，11-12 美术资源盘点接上）
    D.say("meal", "tray", text, { claim = 8, onClick = onClick(text), done = function(ok)
      if not ok then return end
      mark(k)
      if text ~= L.mealBack then askedAt = D.now() end
      local c = C.use("chat"); if c and c.herLine then c.herLine(text) end
    end })
  end

  -- 你回来了（unlock.lua 调）：在饭点回来、离开 ≥ 30 分钟 → 返回要说的那句（并记下这顿问过了）；不是就 nil
  function D.mealBack(away)
    if D.cfg.meal == false then return nil end
    local m = nowMin()
    for _, ml in ipairs(meals) do
      local x, y = L.mealRange(D.cfg[ml.key])
      if x and away >= 30 * 60 and m >= x + 30 and m <= y + 60 and not said(ml.key) then
        mark(ml.key)
        return L.mealBack, function() local cc = C.use("chat"); if cc then cc.open() end end
      end
    end
    return nil
  end

  -- 离开了 away 秒（锁屏回来 / 走开回来）：离开的那段碰到时段、≥ 20 分钟 → 这顿算走开过
  function D.mealAway(away)
    if away >= 5 * 60 then askedAt = nil end                -- 走开过了：不再问「吃了没」
    if away < 20 * 60 then return end
    local t1, t0 = D.now(), D.now() - away
    for _, ml in ipairs(meals) do
      local x, y = L.mealRange(D.cfg[ml.key])
      if x then
        local d = os.date("*t", t1)
        local base = os.time({ year = d.year, month = d.month, day = d.day, hour = 0 })
        local ws, we = base + x * 60, base + y * 60
        if t0 < we and t1 > ws then left[ml.key] = today() end
      end
    end
  end

  local function tryAsk(why)
    if D.cfg.meal == false or D.now() < nextTry then return end
    local m = nowMin()
    for _, ml in ipairs(meals) do
      local x, y = L.mealRange(D.cfg[ml.key])
      if x and m >= y and m <= y + 90 and left[ml.key] ~= today() and not said(ml.key) then
        nextTry = D.now() + 5 * 60
        D.log("meal", { ask = ml.key, at = why })
        return say(ml.key, ml.ask)
      end
    end
  end

  D.on("tick", function(idle)
    if F.locked then return end
    if idle >= 5 * 60 then D.mealAway(idle) end             -- 没锁屏、走开了（20 分钟以上算这顿走开过）
    if idle >= 30 and idle < 5 * 60 then tryAsk("停手") end
  end)
  C.keep(hs.application.watcher.new(function(_, ev)
    if ev == hs.application.watcher.activated then tryAsk("切换应用") end
  end):start())

  Me.test = { ask = function(k) nextTry = 0; C.state("meal." .. (k or "lunch"), nil); local ml = k == "dinner" and meals[2] or meals[1]; say(ml.key, ml.ask) end,
    back = function(away) return D.mealBack(away or 3600) end, clear = function() C.state("meal.lunch", nil); C.state("meal.dinner", nil); left = {} end }
  return Me
end

return Me
