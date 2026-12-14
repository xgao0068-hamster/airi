-- 甲1 甲8 早上打招呼、甲2 回来时说一句。
-- 解锁（screensDidUnlock）：当天（4 点换天）第一次 → 等 1.5 秒打招呼，带天气和今天第一个日程；
-- 不是第一次、离开（锁屏或睡着）超过 backAfter 分钟 → 「回来了。」，一小时以上「去了一个多小时。」。
-- 没锁屏、只是走开了（hs.host.idleTime 超过 backAfter 分钟）再动鼠标键盘也算回来，这个由 init.lua 的 10 秒一跳调 idle()。
-- 有的机器睡醒不报解锁（没设密码）：睡醒（screensDidWake）后 5 秒还没等到解锁，就当解锁了。
local U = {}

function U.start(D)
  local L, F, C = D.L, D.flags, D.ctx
  local wakeWait = nil

  local function greet()
    C.state("greetDay", L.dayKey(D.now(), 4))
    C.after(1.5, function()
      local done, weather, ev = 0, nil, nil
      local function fin()
        done = done + 1
        if done ~= 2 then return end
        -- 第七批 8：今天的节气、入秋第一次冷 / 入夏第一次热，拼在招呼那句末尾（冷热每年各一次）
        local day = os.date("%Y-%m-%d", D.now())
        local done0 = C.state("season") or {}
        local tail, which = nil, nil
        if D.cfg.season ~= false then tail, which = L.season(day, weather, done0) end
        -- 11-07：招呼念出来（desktop.speakGreet，默认开）：日语另拼（forecast.lua：早上好 + 天气 + 带伞 / 热 / 冷 + 第一个日程几点），经 ja.once 交给夏目核心
        local text = L.greet(weather, ev, tail)
        local voiced = D.cfg.speakGreet ~= false
        if voiced and text then
          local jp = require("plugins.natsume-desktop.forecast").greetJa(weather, ev, D.now())
          local n = C.use("natsume")                -- 经夏目服务现取 ja（不直接 require 别的插件）
          if jp and n and n.ja then n.ja.once(L.fix(text) or text, jp) else voiced = false end
        end
        D.say("greet", "wave", text, { voiced = voiced, done = function(ok)
          if ok and which then done0[which] = day:sub(1, 4); C.state("season", done0) end
          if ok then U.followUp() end                     -- 打招呼被拦了，追问也不说
        end })
      end
      -- 天气：聊天插件有才有（城市空着按定位）；5 秒拿不到就不说天气
      local chat = C.use("chat")
      if chat and chat.weather then
        local got = false
        C.after(5, function() if not got then got = true; fin() end end)
        chat.weather(function(d)
          if got then return end
          got = true
          weather = d and d.days and d.days[1] or nil
          fin()
        end)
      else fin() end
      -- 今天第一个日程（到今天 24 点）
      local cal = C.use("calendar")
      if cal and cal.events then
        local got = false
        C.after(5, function() if not got then got = true; fin() end end)
        cal.events(function(items)
          if got then return end
          got = true
          local t = os.date("*t", D.now())
          local midnight = os.time({ year = t.year, month = t.month, day = t.day + 1, hour = 0 })
          ev = L.firstEvent(items, D.now(), midnight)
          fin()
        end)
      else fin() end
    end)
  end

  -- 第三批乙「记得昨天的事」：打招呼那句说完约 3 秒后，从聊天的小记忆里挑一条还没下文的事追问（一天最多一次，跟着打招呼走）。
  -- 说出来了才记「问过了」，并把这句当她说的话写进聊天记录（聊天卡打开时在最下面，接着回就是回它）
  -- 第七批 2 早上带上拖着的事：没有可追问的时候，第二个气泡说过期最久的那条提醒（同一条一周最多两次）；
  -- 早上最多两个气泡（第一个是招呼），第二个只取一个：追问昨天 > 拖着的事（> 相处天数，那条这批没做）
  -- 第七批 7 相处天数：第一天记在本机状态 firstDay；没有就取聊天记录最早那天，再没有就记今天（不往前猜）
  function D.firstDay()
    local f = C.state("firstDay")
    if f then return f end
    local dir = os.getenv("HOME") .. "/Library/Application Support/zhimo-natsume/聊天"
    local earliest
    local ok, iter, obj = pcall(hs.fs.dir, dir)
    if ok and iter then
      for name in iter, obj do
        if name:match("^记录%-%d+%-%d+%.jsonl$") and (not earliest or name < earliest) then earliest = name end
      end
    end
    if earliest then
      local fh = io.open(dir .. "/" .. earliest, "r")
      local line = fh and fh:read("l")
      if fh then fh:close() end
      local t = line and tonumber(line:match('"t":(%d+)'))
      if t then f = os.date("%Y-%m-%d", t) end
    end
    f = f or os.date("%Y-%m-%d", D.now())
    C.state("firstDay", f)
    return f
  end
  function D.daysTogether() return L.daysTogether(D.firstDay(), os.date("%Y-%m-%d", D.now())) end

  local function days()
    if D.cfg.days == false then return end
    local n = D.daysTogether()
    local text = n and L.daysLine(n)
    if not text or C.state("daysSaid") == n then return end
    D.say("days", nil, text, { done = function(ok) if ok then C.state("daysSaid", n) end end })
  end

  local function overdue()
    if D.cfg.overdue == false then return days() end
    local R = C.use("reminders")
    if not (R and R.today) then return days() end
    R.today(function(items)
      local said = C.state("overdueSaid") or {}
      local text, it, n = L.overduePick(items, D.now(), said)
      if n > 0 then D.log("overdue", { line = L.overdueLog(n) }) end   -- 日志不记标题
      if not text then return days() end                     -- 没有拖着的事：轮到相处天数
      D.say("overdue", nil, text, { claim = 8, onClick = function() hs.application.launchOrFocusByBundleID("com.apple.reminders") end,
        done = function(ok)
          if not ok then return end
          local s = C.state("overdueSaid") or {}
          local list = s[it.id] or {}
          list[#list + 1] = D.now()
          while #list > 4 do table.remove(list, 1) end
          s[it.id] = list
          C.state("overdueSaid", s)
        end })
    end)
  end

  function U.followUp()
    C.after(3, function()
      local chat = C.use("chat")
      local it = D.cfg.followUp ~= false and chat and chat.followUp and chat.followUp()
      if not it then return overdue() end
      D.say("followUp", nil, it.ask, { done = function(ok)
        if not ok then return end
        local c = C.use("chat")
        if c then c.markAsked(it.id); c.herLine(it.ask) end
      end })
    end)
  end

  local function plainBack(away)
    local meal, click = D.mealBack and D.mealBack(away)
    if meal then                                              -- 「回来了。吃的什么？」说出来了才写进聊天记录
      return D.say("meal", "wave", meal, { claim = 8, onClick = click, done = function(ok)
        local c = ok and C.use("chat"); if c and c.herLine then c.herLine(meal) end
      end })
    end
    local mins = tonumber(D.cfg.backAfter) or 0
    if mins <= 0 or away < mins * 60 then return end
    D.say("back", "wave", L.back(away))
  end

  -- 第七批 6 出门回来问顺利吗：离开期间结束了一个带地点、不是线上会议的日程 →「回来了。<日程名>顺利吗？」，
  -- 点她开聊天卡、这句进聊天记录（第二天早上的追问也就有东西可问）；日程名只在气泡里，日志只记「外出日程回来」
  local function back(away)
    if D.mealAway then D.mealAway(away) end                  -- 饭点走开过（第七批 5，watch/meal.lua）
    local cal = C.use("calendar")
    if D.cfg.backFromOut == false or away < 10 * 60 or not (cal and cal.events) then return plainBack(away) end
    local got = false
    C.after(3, function() if not got then got = true; plainBack(away) end end)
    cal.events(function(items)
      if got then return end
      got = true
      local ev = L.outEvent(items, D.now() - away, D.now())
      if not ev then return plainBack(away) end
      D.log("outBack", { line = "外出日程回来" })
      local text = L.outBack(ev)
      D.say("outBack", "wave", text, { claim = 8, onClick = function() local c = C.use("chat"); if c then c.open() end end,
        done = function(ok) local c = ok and C.use("chat"); if c and c.herLine then c.herLine(text) end end })
    end)
  end

  -- 解锁了（真的或睡醒后推定的）：away = 离开多久（秒）
  local function unlocked(away)
    F.locked = false
    if D.cfg.greet ~= false and C.state("greetDay") ~= L.dayKey(D.now(), 4) then return greet() end
    if away then back(away) end
    -- 这次她不开口（离开不到 10 分钟、也不到「回来时说一句」的时长）：告诉 watch/screen.lua，屏幕亮了她挡一下光（11-12）
    local mins = tonumber(D.cfg.backAfter) or 0
    if not away or (away < 10 * 60 and (mins <= 0 or away < mins * 60)) then D.emit("unlockedQuiet", away) end
  end
  U.unlocked = unlocked

  local W = hs.caffeinate.watcher
  C.keep(W.new(function(e)
    if e == W.screensDidLock or e == W.screensDidSleep or e == W.systemWillSleep then
      if not F.locked then F.locked, F.lockAt = true, D.now() end
      if wakeWait then wakeWait:stop(); wakeWait = nil end
    elseif e == W.screensDidUnlock then
      if wakeWait then wakeWait:stop(); wakeWait = nil end
      local away = F.lockAt and (D.now() - F.lockAt) or nil
      F.lockAt = nil
      unlocked(away)
    elseif e == W.screensDidWake or e == W.systemDidWake then
      if wakeWait then wakeWait:stop() end
      wakeWait = C.after(5, function()
        wakeWait = nil
        local locked = (hs.caffeinate.sessionProperties() or {}).CGSSessionScreenIsLocked == true
        if locked or not F.locked then return end
        local away = F.lockAt and (D.now() - F.lockAt) or nil
        F.lockAt = nil
        unlocked(away)
      end)
    end
    D.emit("wake", e)
  end):start())
  F.locked = (hs.caffeinate.sessionProperties() or {}).CGSSessionScreenIsLocked == true

  -- 没锁屏、走开了：idle 是 hs.host.idleTime()，由 init.lua 每 10 秒调
  local idleSince = nil
  function U.idle(idle)
    if F.locked then idleSince = nil; return end
    if idle >= 60 then idleSince = idleSince or (D.now() - idle); return end
    if idleSince and idle < 10 then
      local away = D.now() - idleSince
      idleSince = nil
      if C.state("greetDay") ~= L.dayKey(D.now(), 4) and D.cfg.greet ~= false then return greet() end
      back(away)
    end
  end

  U.test = { unlock = function(away) unlocked(away) end, greet = greet }
  return U
end

return U
