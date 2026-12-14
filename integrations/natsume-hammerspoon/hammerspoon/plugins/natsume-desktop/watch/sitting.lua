-- 甲5 久坐提醒、甲4 催睡：都看「你在不在用」（hs.host.idleTime），由 init.lua 每 10 秒发一次 tick(idle)。
-- 久坐：连续使用（中间离开不到 5 分钟都算连着）≥ sitMinutes。到点后不马上说，等你刚切换应用、或停手 30 秒时才说，
--   不打断正在打的字。说完 10 分钟内摸一下她的头，当天间隔翻倍。
-- 催睡：过了 bedtime（默认 00:30，到早上 5 点为止）你还在用（idle < 60 秒），每晚一次（按「睡前那一天」记）；
--   被全屏、开会这些挡住就等着，过一会儿再试，不算说过。带天亮后第一个日程。
local W = {}
W.TEA_TTL = 30             -- 「碰杯」卡几秒后过期（同 choice.lua 的默认值；自测改短，PRO-635）

function W.start(D)
  local L, C, F = D.L, D.ctx, D.flags
  local useStart, saidAt, switchedAt, nextTry = nil, nil, 0, 0
  local bedTry = 0

  local function interval()
    local m = tonumber(D.cfg.sitMinutes) or 0
    if m <= 0 then return nil end
    if C.state("sitDouble") == L.dayKey(D.now(), 4) then m = m * 2 end
    return m * 60
  end

  local function trySit(why)
    local iv = interval()
    if not (iv and useStart) or D.now() - useStart < iv or D.now() < nextTry then return end
    local mins = math.floor((D.now() - useStart) / 60)
    nextTry = D.now() + 5 * 60                       -- 这次没说成（被挡住）就 5 分钟后再看
    local t = os.date("*t", D.now())
    local tea = D.cfg.tea ~= false and L.teaTime(t.hour * 60 + t.min) and C.state("teaDay") ~= L.dayKey(D.now(), 4)   -- 第七批 4：下午一天第一次换成红茶
    D.say("sit", tea and "tray" or "stretch", tea and L.teaSit or L.sit(mins), { done = function(ok)   -- 红茶那句端着托盘说（咖啡待机，11-12）
      if ok then
        useStart, saidAt = D.now(), D.now(); D.log("sit", { mins = mins, at = why, tea = tea or nil })
        if tea then C.state("teaDay", L.dayKey(D.now(), 4)) end
      end
    end })
  end

  local function tryBed(idle, force)
    local bed = L.parseHM(D.cfg.bedtime)
    local t = os.date("*t", D.now())
    if not (force or L.inBedWindow(t.hour * 60 + t.min, bed)) then return end
    if idle >= 60 or F.locked or D.now() < bedTry then return end
    local day = L.dayKey(D.now(), 12)
    if C.state("bedDay") == day then return end
    bedTry = D.now() + 60
    local function go(items)
      local ev = L.firstEvent(items, D.now(), D.now() + 20 * 3600)
      local wc = D.w and D.w.wechat
      local chatting = wc and wc.front() and D.cfg.wechat ~= false and D.cfg.wechatNight ~= false   -- 微7 深夜还在聊
      local tally = D.tally and D.tally()                   -- 第七批 9：「今天专注了 75 分钟，Claude 做完 6 回。」
      D.say("bedtime", "watch", chatting and L.bedtimeChat(D.now()) or L.bedtime(D.now(), ev, tally), { wait = 30, done = function(ok) if ok then C.state("bedDay", day) end end,
        retext = function()                               -- 打完游戏补说时，「都几点了」按补说那一刻
          if C.state("bedDay") == day then return nil end
          return L.bedtime(D.now(), L.firstEvent(items, D.now(), D.now() + 20 * 3600), D.tally and D.tally())
        end })
    end
    local cal, got = C.use("calendar"), false
    if not (cal and cal.events) then return go(nil) end
    C.after(5, function() if not got then got = true; go(nil) end end)
    cal.events(function(items) if not got then got = true; go(items) end end)
  end

  D.on("tick", function(idle)
    if F.locked or idle >= 5 * 60 then useStart = nil
    elseif not useStart then useStart = D.now() end
    if useStart and idle >= 30 then trySit("停手") end
    tryBed(idle)
  end)

  C.keep(hs.application.watcher.new(function(_, ev)
    if ev ~= hs.application.watcher.activated then return end
    switchedAt = D.now()
    trySit("切换应用")
  end):start())

  -- 说完 10 分钟内摸头：当天间隔翻倍
  C.on("natsume.react", function(kind)
    if kind == "touch" and saidAt and D.now() - saidAt < 10 * 60 then
      saidAt = nil
      C.state("sitDouble", L.dayKey(D.now(), 4))
      D.log("sitDouble", {})
    end
  end)

  -- 右键菜单「喝茶」（第七批 4）：她泡好了，当作你歇了一下，久坐从现在重新计
  -- 一起喝茶（#180 PR-14，PRO-635，美术 0.3.23）：她递茶并停住（natsume.lua M.tea），那句话下面出「碰杯」选项小卡（choice.lua，默认 30 秒过期）：
  --   点了碰杯：她举杯回应（碰杯）回候命；没点、收起、过期、卡弹不出、话被顶掉：递茶退出回候命；
  --   被拖、被叫、走路、坐下（natsume.lua 那边收）：取消退出，这边把还开着的卡收掉。结束后回到原来的姿势（专注中：先收专注姿势，递完返场，专注计时不动）。
  -- 只出现一只杯：递着时再点「喝茶」只重新计久坐，不再递。递不了（坐在窗沿、被叫着、拎着……、包里没有、没启用）：
  -- 只出这句气泡（不再倒茶：倒茶会出第二只杯），久坐照样重新计（用户的意思是歇一下）。
  local tea = nil          -- 递茶中：{ card = 卡还开着没有 }
  local function teaEnd(how)                       -- how：toast 碰杯、dismiss 没点 / 收起 / 过期、cut 被拖 / 被叫 / 走路…（那边已收，只收卡）
    local t = tea
    if not t then return end
    tea = nil
    D.log("tea", { how = how })
    if how ~= "cut" then
      local N = C.use("natsume")
      if N and N.tea then N.tea(false, { toast = how == "toast" }) end
    end
    if t.card and D.choice and D.choice.shown() then D.choice.close("递茶结束了") end
  end
  C.on("natsume.command", function(cmd)
    if cmd ~= "tea" then return end
    useStart, nextTry, saidAt = D.now(), 0, nil
    if tea then return end
    local N = C.use("natsume")
    local started, why = false, "没有夏目"
    if N and N.tea then started, why = N.tea(true, { onEnd = function() teaEnd("cut") end }) end
    if not started then
      D.log("tea", { started = false, why = why })
      return D.say("tea", nil, L.teaMenu, { force = true, voiced = true })   -- 递不了：只出气泡
    end
    local mine = { card = true }
    tea = mine
    D.log("tea", { started = true })
    D.say("tea", nil, L.teaMenu, { force = true, voiced = true, wait = 0, choiceTtl = W.TEA_TTL,
      choices = { { id = "clink", label = "碰杯" } },
      onChoice = function() mine.card = false; if tea == mine then teaEnd("toast") end end,
      onChoiceGone = function() mine.card = false; if tea == mine then teaEnd("dismiss") end end,
      done = function(ok) if not ok and tea == mine then teaEnd("dismiss") end end })
  end)

  -- 刚提醒过久坐、你还没离开（摸她时她问「……站起来了没？」，watch/touch.lua）
  function W.nagged() return saidAt ~= nil and D.now() - saidAt < 10 * 60 and useStart ~= nil and useStart >= saidAt end

  -- osu! 切出来刚说了「手腕。」（watch/osu.lua）：久坐从现在重新计
  function W.reset() useStart = D.now(); nextTry = 0 end

  W.test = {
    sit = function(mins) useStart = D.now() - (mins or 50) * 60; nextTry = 0; trySit("自测") end,
    bed = function() bedTry = 0; C.state("bedDay", nil); tryBed(0, true) end,
    status = function() return { useFor = useStart and math.floor(D.now() - useStart), saidAt = saidAt, switchedAt = switchedAt } end,
  }
  return W
end

return W
