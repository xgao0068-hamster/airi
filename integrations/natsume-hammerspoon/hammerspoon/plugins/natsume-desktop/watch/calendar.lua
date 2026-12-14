-- 甲3 日程前提醒：每 5 分钟、睡醒 / 解锁时读一次日历（和启动器置顶那条同一份：calendar 服务），
-- 给每个带时间的日程在开始前 eventLead 分钟挂一个计时器。全天的、已拒绝的不提醒；有会议链接才说「⌘空格 回车就能进会议」。
-- 不算进开口上限。同一个日程（id + 开始时间）只说一次。
--
-- 直接回应（#180 PR-13）：说出来时在气泡下面给「入会 / 稍后 / 略过」（choice.lua 的选项小卡，一张卡一张票、只执行一次）。
--   - 入会：只有点了才开链接，只开认得出的会议链接（K.joinLink：http/https、主机是 K.HOSTS 里的域名或它的子域名）；认不出就不给这个按钮。
--     点的时候按最新的日程（latest[k]）再认一次，被改掉了就不开。
--   - 稍后：K.SNOOZE 秒后再提醒一次，只一次（第二次不给稍后）；会议已经开始、或者稍后那一刻已过了 K.LATE 就不给。
--     卡开到会议开始以后才点稍后：当略过（不排再提醒），日志记 later = 开始了。
--   - 略过：这一场不再提（本来就只说一次，取消已排的稍后）。
--   - 过期：会议开始 K.LATE 秒后不再给按钮；卡最多开 K.CARD 秒，也不超过开始后 K.LATE（到点收卡，过了点点也不执行）。
--   - 按钮在真开口那一刻现算（text() 里，say.lua 每条路开口前都调它：等聊天卡、等打字、攒着补报、现读日历之后）：
--     补报时会议已开始就没有稍后，链接被删了就没有入会。补报照样带按钮：卡本身有票、有 ttl，会议还没过期时入会最有用。
--   - 日志只记固定的 id（join / later / skip）和有没有开成，不记标题、链接、主机名。
local K = {}

K.SNOOZE = 5 * 60     -- 稍后：多久以后再提醒一次（秒）
K.LATE = 10 * 60      -- 会议开始后这么久还没入会：不再给按钮（秒）
K.CARD = 60           -- 卡最多开多久（秒）：入会前要找耳机、收拾一下，30 秒的默认太紧；再长气泡一直挂着挡事
-- 认得出的会议域名（和 reminders.swift 的 meetRe 同一份）：主机等于它或是它的子域名
K.HOSTS = { "zoom.us", "zoom.com.cn", "teams.microsoft.com", "teams.live.com", "meet.google.com", "meeting.tencent.com", "voovmeeting.com" }

-- 认得出的会议链接原样返回，认不出返回 nil。只认 http / https；主机去掉用户名（带 @ 的整条不要）和端口、转小写后比对
function K.joinLink(link)
  if type(link) ~= "string" or #link > 2048 or link:find("[%s%c]") then return nil end
  local scheme, rest = link:match("^(%a[%w+.-]*)://(.*)$")
  if not scheme then return nil end
  scheme = scheme:lower()
  if scheme ~= "http" and scheme ~= "https" then return nil end
  local auth = rest:match("^([^/?#]*)")
  if auth == "" or auth:find("@", 1, true) then return nil end
  local host = auth:gsub(":%d*$", ""):lower()
  if not host:match("^[a-z0-9.-]+$") then return nil end
  for _, d in ipairs(K.HOSTS) do
    if host == d or host:sub(-(#d + 1)) == "." .. d then return link end
  end
  return nil
end

function K.start(D)
  local L, C = D.L, D.ctx
  local timers = {}     -- 键 → 计时器
  local latest = {}     -- 最近一次成功刷新中的日程
  local said = {}       -- 键 → true（说过了）
  local injected = {}   -- 键 → 假事件（控制台 test.event 塞的）：现读日历后 plan 不抹掉它们，过了结束时间才放掉

  local function key(it) return tostring(it.id) .. "@" .. tostring(it.start) end

  local function expiration(it) return tonumber(it["end"]) or (tonumber(it.start) - 60) end
  local plan            -- 下面定义；fire 现读日历后要用

  local snoozes = {}    -- 键 → 稍后的计时器
  local snoozed = {}    -- 键 → true（稍后过一次了：只再提醒一次）

  -- 这一刻还能「稍后」吗：会议还没开始（开始以后不再往后推）。给按钮和点的时候用同一条（#256 验收：卡开到开始以后，稍后还点得动）
  local function canSnooze(it, t)
    local start = tonumber(it.start)
    return t < start and t + K.SNOOZE < start + K.LATE
  end

  -- 现在该给哪些按钮（nil = 不给卡）和卡开多久。second：稍后再提醒的那一次（不再给稍后）
  local function choicesFor(it, second)
    local t, start = D.now(), tonumber(it.start)
    local stop = start + K.LATE
    if t >= stop then return nil end
    local list = {}
    if K.joinLink(it.link) then list[#list + 1] = { id = "join", label = "入会" } end
    if not second and not snoozed[key(it)] and canSnooze(it, t) then list[#list + 1] = { id = "later", label = "稍后" } end
    if #list == 0 then return nil end                        -- 只剩略过：不用卡
    list[#list + 1] = { id = "skip", label = "略过" }
    return list, math.min(K.CARD, stop - t)
  end

  local speak
  local function onChoice(k, id)
    if id == "join" then
      local it = latest[k]
      local link = it and K.joinLink(it.link)                -- 点的时候按最新的日程再认一次
      local okOpen = link and hs.urlevent.openURL(link) or false
      D.log("eventChoice", { join = okOpen and true or false })
    elseif id == "later" then
      if snoozed[k] or not latest[k] then return end
      -- 卡开到会议开始以后才点：当略过（不排再提醒；本来就只说一次，卡点完就收），日志记一笔
      if not canSnooze(latest[k], D.now()) then D.log("eventChoice", { later = "开始了" }); return end
      snoozed[k] = true
      local owner
      owner = C.after(K.SNOOZE, function()
        if snoozes[k] ~= owner then return end
        snoozes[k] = nil
        if latest[k] then speak(k, true) end
      end)
      snoozes[k] = owner
    elseif id == "skip" then
      local s = snoozes[k]
      if s then s:stop(); C.drop(s); snoozes[k] = nil end
    end
  end

  -- 说这一场（第一次到点，或者稍后再提醒那次）
  function speak(k, second)
    local it = latest[k]
    if not it then return end
    local opts
    local function text()
      local it = latest[k]
      if not it then return nil end
      local s
      local left = math.ceil((tonumber(it.start) - D.now()) / 60)
      if left >= 1 then s = L.event(left, it)
      elseif D.now() < expiration(it) then s = L.eventOn(it) end
      -- 按钮跟着话一起现算（开口前 say.lua 一定调这里）：补报时已开始就没有稍后、链接删了就没有入会、过了 LATE 不给卡
      if opts then
        if s then opts.choices, opts.choiceTtl = choicesFor(it, second) else opts.choices, opts.choiceTtl = nil, nil end
      end
      return s
    end
    if not text() then return end                            -- 拼不出（这句台词关掉了、已经过期）：不算说过，和以前一样
    said[k] = true
    -- 真开口前现读一次日历（#161）：5 分钟一刷的缓存赶不上「聊天卡开着时删了、改了」；读回来按这场（id@开始时间）的最新状态拼，
    -- 删了、改期了、过期了就是 nil。读失败按缓存（say.lua 等 S.RECHECK 秒没回来也按缓存）
    local function recheck(cb)
      local cal = C.use("calendar")
      if not (cal and cal.events) then return cb(text()) end
      cal.events(function(items)
        if items then plan(items) end
        cb(text())
      end, true)                                             -- true：不用日历服务那 1 分钟的缓存，现读
    end
    -- 打游戏时攒到日程结束；结束了还没切出来，osu.lua 记成错过的，收工小结里提一句（title 给它用）
    opts = { expire = expiration(it), retext = text, recheck = recheck, title = it.title, calendarKey = k, key = k,   -- key：两场会议各排各的（#162）
      onChoice = function(id) onChoice(k, id) end }
    D.say("event", "watch", text(), opts)
  end

  local function fire(k)
    timers[k] = nil
    if said[k] then return end
    speak(k, false)
  end

  function plan(items)
    local lead = (tonumber(D.cfg.eventLead) or 0) * 60
    local keep = {}
    if lead > 0 then
      for _, it in ipairs(items or {}) do
        if L.remindable(it) then
          local k = key(it)
          local at = tonumber(it.start) - lead
          keep[k] = it
          if not timers[k] and not said[k] and tonumber(it.start) - D.now() >= 60 then
            -- 已经进了提前量（刚睡醒、刚开机）：马上说剩下的分钟
            local owner
            owner = C.after(math.max(1, at - D.now()), function() if timers[k] == owner then fire(k) end end)
            timers[k] = owner
          end
        end
      end
    end
    for k, it in pairs(injected) do
      if D.now() >= expiration(it) then injected[k] = nil elseif not keep[k] then keep[k] = it end
    end
    latest = keep
    for k, t in pairs(timers) do if not keep[k] then t:stop(); C.drop(t); timers[k] = nil end end   -- 删了、改了时间的
    for k, t in pairs(snoozes) do if not keep[k] then t:stop(); C.drop(t); snoozes[k] = nil end end -- 稍后的那场删了、改期了：不再提醒
    for i = #(D.backlog or {}), 1, -1 do
      local b = D.backlog[i]
      local k = b.opts and b.opts.calendarKey
      if k then
        local it = latest[k]
        if it then b.expire, b.opts.expire, b.opts.title = expiration(it), expiration(it), it.title
        else table.remove(D.backlog, i) end
      end
    end
  end

  local function refresh()
    if D.flags.game then return end                          -- 打游戏时不起读日历的小程序，切出后 game.lua 那边补说时会再排（第八批 osu! 回归）
    local cal = C.use("calendar")
    if cal and cal.events then cal.events(function(items) if items then plan(items) end end) end
  end
  K.refresh = refresh
  -- 现在就重读日历（不用日历服务的 1 分钟缓存）：控制台 require("plugins.natsume-desktop.watch.calendar").refreshNow()
  function K.refreshNow()
    if D.flags.game then return end                          -- 和 refresh 一样：打游戏时不起读日历的小程序
    local cal = C.use("calendar")
    if cal and cal.events then cal.events(function(items) if items then plan(items) end end, true) end
  end

  -- 周期、恢复和主动刷新由 reminders 服务统一发布；本页仍在启动时首读。
  C.on("calendar.updated", plan)
  C.after(3, refresh)
  C.on("settings.changed", function(k) if k == nil or k == "desktop.eventLead" then
    for kk, t in pairs(timers) do t:stop(); C.drop(t); timers[kk] = nil end
    refresh()
  end end)
  D.on("game", function(on) if not on then C.after(5, refresh) end end)   -- 补说的日程开口前自己会现读（#161），这里照旧 5 秒后再排

  K.test = { event = function(it) local k = key(it); injected[k] = it; latest[k] = it; fire(k) end, plan = plan,
    snoozes = function() local n = 0; for _ in pairs(snoozes) do n = n + 1 end; return n end,
    timers = function() local n = 0; for _ in pairs(timers) do n = n + 1 end; return n end }
  return K
end

return K
