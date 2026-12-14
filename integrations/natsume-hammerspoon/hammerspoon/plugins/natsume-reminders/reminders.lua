-- 夏目读写提醒事项（方案：~/.claude/plans/drifting-imagining-newell.md）
-- 读写交给 reminders.swift 编成的小 .app（EventKit，不打开提醒事项 App，读一次不到 1 秒）。
-- 10-26 试过 AppleScript：读一遍要 6–22 秒，还会把提醒事项 App 拉起来，用户选了这个小程序。
-- 第一次用时系统会问「夏目提醒 想访问提醒事项」，要用户点允许；源码改了重编以后可能会再问一次。
--
-- 对外：
--   R.today(cb, fresh)  今天到期 + 已过期的未完成项 → cb(items, err)；过期的在前（10-26 用户：没日期的不要，不然太长）
--   R.add(o, cb)        o = {title, due = "YYYY-MM-DD HH:MM" 或 "YYYY-MM-DD" 或 nil, list} → cb(res, err)
--   R.lists()           上次读到的列表名（给 DeepSeek 和聊天参考）
--   R.line(it)          一条的短写法：「15:00 交报告」「过期 · 交报告」
--   R.errText(err)      出错时给用户看的一句
--   R.events(cb, fresh) 日历里今天和明天还没结束的日程 → cb(items, err)；[{id, title, cal, start, end, allDay, loc, link, linkKind}]
--                       （启动器置顶下一节课、「日程」命令用；第一次会问日历权限）
--   R.complete(id, cb, due)  把这条待办标成完成（id、due 是 R.today 给的）→ cb(res, err)；err 多两种："notfound"（删了、找不到）、
--                       "changed"（给了 due 而截止时间对不上：卡开着时改了期、重复的已经跳到下一次，不标）
-- 到点提醒：每 5 分钟读一次，给今天还没到、带时间的项各排一个定时器，到点夏目说一句。
--   直接回应（#180 PR-13 待办这一半）：桌面互动在（desktop 服务有 say）时，到点那句经它的说话出口说（过闸门），
--   气泡下面给「完成 / 稍后 / 收起」（natsume-desktop/choice.lua 的选项小卡，一张卡一张票、只执行一次）：
--     完成 = R.complete(id)，成功后不再提醒；失败她说 R.FAIL_LINE。稍后 = R.SNOOZE 秒后再提醒一次、只一次（第二次不给稍后），
--     再提醒前现读一次，在别处标完成、删了就不说。收起 = 这一次不再提。没点、卡过期 = 不再提。截止过了 R.LATE 只说话、不给卡。
--   走闸门以后：不占每小时开口上限（gate.lua 的 EXEMPT.todo）；打游戏、聊天卡、打字等过 60 秒这类攒进桌面互动的补报队列（KEEP.todo），
--   回来补说（补说前现读一次，在 App 里标完成、删了、改到以后的不说；攒到 R.HOLD 还没说出来就改发系统通知，打游戏除外：出游戏后补说）；锁屏、离开放回这边的补说单，
--   回来补说前也现读一次、逐条过滤（#262：已删的不再弹「完成」卡）：剩一条按单条说、带卡，剩几条说「xx 等 N 件」、不给卡，全没了不说；
--   补说（两条路都算）只出话、不带动作（和 #239 桌面补报一样）：当场到点才带「看时间」（POSE）。
--   打游戏时到点也照样交给桌面互动（闸门说「游戏」，攒进补报队列），不再先放进这边的补说单（#180 新机实测：那一路补说带了动作、没出声）；
--   桌面互动不在（或旧的没有 say）时打游戏才放进这边的补说单，出游戏后照旧补说；
--   开会、勿扰、专注、她藏着、全屏、躲边照以前改发系统通知。照以前一样念出来（voiced，静音时不出声）。
--   （#261 统筹定：待办是用户自己设的，改走闸门不能比以前更容易错过）
--   桌面互动不在（或旧的没有 say）时照旧直接 N.react。日志只记按钮 id、成功与否，不记待办的标题和 id。
-- 插件化重构 R9 起是插件 natsume-reminders（init.lua 起它、提供 reminders 和 calendar 两个服务），从 natsume/ 原样搬来；
-- 到点说话时才 use("natsume")，夏目没起来就不说。

local R = {}

R.SNOOZE = 10 * 60     -- 稍后：多久以后再提醒一次（秒，只一次）
R.LATE = 30 * 60       -- 截止过了这么久（锁屏回来补说这类）：只说话、不给卡（秒）
R.CARD = 60            -- 卡最多开多久（秒）：和日程提醒的卡一样
R.FAIL_LINE = "没标上，等会儿自己点一下吧。"   -- 点了完成、小程序没标上时她说的（固定一句，不带待办名）
R.HOLD = 30 * 60       -- 被游戏、聊天卡、打字这些挡住时最多攒多久（秒，和 gate.lua 的 KEEP.todo 一样）；到期还没补说出来就改发系统通知
R.HOLD_GRACE = 10      -- 到期后再等这么久才发通知（秒）：正赶上补说（补说前要现读，最多 5 秒）的那条别又说又发
R.REPLAY_WAIT = 5      -- 锁屏、离开回来补说前现读最多等多久（秒，和 say.lua 的 S.RECHECK 一样）；没回来就按原来的补说单说（#262）
local POSE = "watch"     -- 当场到点时要的动作（say.lua 的 S.POSE：通用的 success 反应）；回来补说不带（#239）

R.config = {
  alert = true,        -- 到点提醒（设置里能关）
  chat = true,         -- 聊天时让她知道今天的待办
  voiceAdd = true,     -- 右 ⌥ 说话能加提醒
  refresh = 5 * 60,    -- 多久重读一次（秒）
  cache = 60,          -- 这么久以内的结果直接用（秒）
  timeout = 15,        -- 普通读写的等待秒数；仅显式授权另等 95 秒
  eventMinutes = 60,   -- 建日程没说多久就这么长（分钟，11-07 晚用户定）
  eventAlert = 10,     -- 建日程提前几分钟提醒（-1 不加）
  logDir = os.getenv("HOME") .. "/Library/Logs/zhimo-natsume",
}

local RECIPE = hs.fs.pathToAbsolute(debug.getinfo(1, "S").source:sub(2))
local HERE = RECIPE:match("^(.+)/[^/]+$")
local SRC = HERE .. "/reminders.swift"
local APP = HERE .. "/夏目提醒.app"
local BIN = APP .. "/Contents/MacOS/NatsumeReminders"
local C                        -- core 给的 ctx（R.start 的参数）
local U = require("core.util")
local keep, drop = U.keep, U.drop   -- 计时器、任务留引用（core/util.lua）
local function now() return os.time() end

-- reminders.log：一行一句话（core/log.lua 的 line，带轮转、密钥打码）；文件名和目录照旧
local function log(fmt, ...) require("core.log").open(R.config.logDir, "reminders.log").line(string.format(fmt, ...)) end

-- ---------------------------------------------------------------- 编小程序（没有或比源码旧就重编，约 3 秒）
local PLIST = [[<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>local.zhimo.natsume-reminders</string>
<key>CFBundleName</key><string>夏目提醒</string>
<key>CFBundleDisplayName</key><string>夏目提醒</string>
<key>CFBundleExecutable</key><string>NatsumeReminders</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.0</string>
<key>LSUIElement</key><true/>
<key>NSRemindersFullAccessUsageDescription</key><string>夏目要读你今天的待办、帮你加提醒。</string>
<key>NSRemindersUsageDescription</key><string>夏目要读你今天的待办、帮你加提醒。</string>
<key>NSCalendarsFullAccessUsageDescription</key><string>启动器要读今天和明天的课表、会议，好让你一键入会。</string>
<key>NSCalendarsUsageDescription</key><string>启动器要读今天和明天的课表、会议，好让你一键入会。</string>
</dict></plist>]]

local ready, building, waiting = false, false, {}
local function ensure(cb)
  if not building then
    local src, bin, recipe = hs.fs.attributes(SRC), hs.fs.attributes(BIN), hs.fs.attributes(RECIPE)
    if bin and src and recipe and bin.modification >= math.max(src.modification, recipe.modification) then
      ready = true
      return cb(true)
    end
  end
  waiting[#waiting + 1] = cb
  if building then return end
  building = true
  hs.fs.mkdir(APP); hs.fs.mkdir(APP .. "/Contents"); hs.fs.mkdir(APP .. "/Contents/MacOS")
  local f = io.open(APP .. "/Contents/Info.plist", "w"); f:write(PLIST); f:close()
  -- 不让 Swift 按安装的工具链推断最低系统版本。
  local sh = string.format([[/usr/bin/swiftc -target "$(/usr/bin/uname -m)-apple-macos11.0" -O %q -o %q && /usr/bin/codesign -s - --force --identifier local.zhimo.natsume-reminders %q]],
    SRC, BIN, APP)
  local function finish(ok)
    building = false; ready = ok
    local w = waiting; waiting = {}
    for _, f2 in ipairs(w) do f2(ready) end
  end
  local t; t = keep(hs.task.new("/bin/zsh", function(code, _, err)
    drop(t)
    if code ~= 0 then log("编小程序失败：%s", tostring(err):sub(1, 300)) end
    finish(code == 0)
  end, { "-c", sh }))
  -- 起不来（start 返回 false）：当场按失败收尾，不一直停在「编译中」（#261 验收）
  if not (t and t:start()) then
    if t then drop(t) end
    log("编小程序失败：编译任务起不来")
    finish(false)
  end
end

-- ---------------------------------------------------------------- 跑一次：open -W 等它自己退出，结果在临时文件里
local lifecycle = 0
local function run(argv, cb)
  local started = lifecycle
  ensure(function(ok)
    if started ~= lifecycle then return cb(nil, "stopped") end
    if not ok then return cb(nil, "build") end
    local out = os.tmpname()
    local a = { "-W", "-g", "-n", "-a", APP, "--args" }
    for _, v in ipairs(argv) do a[#a + 1] = v end
    a[#a + 1] = "--out"; a[#a + 1] = out
    local done = false
    local t0 = hs.timer.secondsSinceEpoch()
    local timer
    local t; t = keep(hs.task.new("/usr/bin/open", function(code, _, err)
      drop(t)
      if done then return end
      done = true
      if timer then timer:stop(); drop(timer) end
      local f = io.open(out, "r")
      local s = f and f:read("a"); if f then f:close() end
      os.remove(out)
      -- 先看结果，再看退出码：小程序写完就退出，open -W 有时还没挂上等待，报错、退出 1
      -- （某台 Mac 实测 kevent() failed: No such process，那条待办已经写进去了）。不重试：重试会把待办、日程建两遍。
      local j
      if s and s ~= "" then
        local ok2, v = pcall(hs.json.decode, s)
        if ok2 and type(v) == "table" then j = v end
      end
      if not j then
        if code ~= 0 then
          log("%s 启动失败（%s）：%s", argv[1], tostring(code), tostring(err or ""):sub(1, 300))
          return cb(nil, "launch")
        end
        log("%s 没有结果", argv[1])
        return cb(nil, "noresult")
      end
      if code ~= 0 then
        log("%s 的 open 退出 %s，结果已经写好，照结果算：%s", argv[1], tostring(code), tostring(err or ""):sub(1, 300))
      end
      log("%s %.2fs %s", argv[1], hs.timer.secondsSinceEpoch() - t0, j.ok and "ok" or tostring(j.error))
      if j.requests then log("auth 主动申请 %d 次", j.requests) end
      if not j.ok then return cb(nil, j.error or "unknown", j.detail) end
      cb(j)
    end, a))
    local timeout = argv[1] == "auth" and 95 or R.config.timeout
    timer = keep(hs.timer.doAfter(timeout, function()
      drop(timer)
      if done then return end
      done = true
      if t then t:terminate() end
      os.remove(out)
      log("%s 超时", argv[1])
      cb(nil, "timeout")
    end))
    -- 起不来（start 返回 false）：当场按启动失败回调，不等超时（#261 验收）
    if not (t and t:start()) then
      if done then return end
      done = true
      if t then drop(t) end
      if timer then timer:stop(); drop(timer) end
      os.remove(out)
      log("%s 启动失败（起不来）", argv[1])
      cb(nil, "launch")
    end
  end)
end

function R.errText(err)
  if err == "denied-events" then return "没有日历的权限：在夏目设置的「时间与提醒」页点日历的「授权并刷新」。" end
  if err == "denied" then return "没有提醒事项的权限：在夏目设置的「时间与提醒」页点提醒事项的「授权并刷新」。" end
  if err == "timeout" then return "提醒事项没有回话（超时）。" end
  if err == "build" then return "提醒事项的小程序没编出来，看 reminders.log。" end
  if err == "launch" then return "提醒事项的小程序没能启动，看 reminders.log。" end
  if err == "nolist" then return "没找到可以放的列表。" end
  if err == "bad" then return "这条提醒看不懂。" end
  if err == "notfound" then return "这条提醒找不到了（可能已经删了）。" end
  if err == "changed" then return "这条提醒改过时间了（或者重复的已经到了下一次），没标。" end
  return "提醒事项出错了（" .. tostring(err) .. "）。"
end

-- ---------------------------------------------------------------- 读
local reminders = { command = "today" }
local events = { command = "events" }
local lists = {}
local planReminders, cancelAlerts
function R.lists() return lists end
function R.peek() return reminders.items end
function R.peekEvents() return events.items end

local function sortItems(all)
  local items = {}
  for _, it in ipairs(all) do if it.due then items[#items + 1] = it end end
  local function rank(it) if it.overdue then return 0 elseif it.due then return 1 else return 2 end end
  table.sort(items, function(a, b)
    local ra, rb = rank(a), rank(b)
    if ra ~= rb then return ra < rb end
    if a.due and b.due and a.due ~= b.due then return a.due < b.due end
    return (a.title or "") < (b.title or "")
  end)
  return items
end

local function publishCalendar(items)
  if C and C.emit then C.emit("calendar.updated", items) end
end

-- 权限结论比已经发出的查询新。把在途订阅者取出，由新结论交付；
-- 旧助手稍后返回时只清自己的临时文件，不能把撤权后的缓存重新填上。
local function block(entity, status)
  entity.status, entity.retryAt = status or "denied", now() + 3600
  entity.items, entity.at = nil, nil
  local waiting = entity.waiting or {}
  entity.waiting = nil
  local err = entity == events and "denied-events" or "denied"
  if entity == events then
    publishCalendar({})
  else
    lists, R.default = {}, nil
    cancelAlerts()
  end
  for _, cb in ipairs(waiting) do cb(nil, err, entity.status) end
end

local function read(entity, cb, fresh)
  entity.used = true
  if entity.retryAt and now() < entity.retryAt then
    return cb(nil, entity == events and "denied-events" or "denied", entity.status)
  end
  if not fresh and entity.items then
    local t = now()
    if entity.at and t >= entity.at and t - entity.at < R.config.cache
      and os.date("%Y-%j", t) == os.date("%Y-%j", entity.at) then return cb(entity.items) end
    if entity == events then cb(entity.items) end  -- 启动器先拿旧值排版，重读后再推新值
  end
  if entity.waiting then table.insert(entity.waiting, cb); return end
  local waiting = { cb }
  entity.waiting = waiting
  run({ entity.command }, function(j, err, detail)
    if entity.waiting ~= waiting then return end
    if err == "denied" then block(entity, detail); return end
    entity.waiting = nil
    if j then
      entity.retryAt, entity.status, entity.at = nil, nil, now()
      if entity == events then
        entity.items = j.items or {}
        publishCalendar(entity.items)
      else
        entity.items, lists, R.default = sortItems(j.items or {}), j.lists or {}, j.default
        planReminders(entity.items)
      end
    end
    for _, notify in ipairs(waiting) do
      if notify ~= planReminders then notify(j and entity.items or nil, err, detail) end
    end
  end)
end

function R.today(cb, fresh) read(reminders, cb, fresh) end
function R.events(cb, fresh) read(events, cb, fresh) end

-- 授权或写入成功后重新取快照，写入前已启动的查询不能覆盖这次结果。
local function refreshAfterChange(entity)
  entity.at = nil
  local waiting = entity.waiting or {}
  entity.waiting = nil
  read(entity, function(items, err, detail)
    for _, cb in ipairs(waiting) do
      if cb ~= planReminders then cb(items, err, detail) end
    end
  end, true)
end

-- 安装权限步骤可处理两项；设置里的按钮只申请选中的一项。
function R.requestPermissions(cb, selected)
  local argv = { "auth", "--request" }
  if selected then
    if selected ~= "events" and selected ~= "reminders" then return cb(nil, "bad") end
    argv[3], argv[4] = "--entity", selected
  end
  run(argv, function(j, err, detail)
    if j then
      for name, entity in pairs({ events = events, reminders = reminders }) do
        if j[name] ~= "full" then
          block(entity, j[name])
        elseif not selected or selected == name then
          entity.retryAt, entity.status = nil, nil
          refreshAfterChange(entity)
        end
      end
    end
    cb(j, err, detail)
  end)
end

function R.add(o, cb)
  local argv = { "add", "--title", o.title or "" }
  if o.due and o.due ~= "" then argv[#argv + 1] = "--due"; argv[#argv + 1] = o.due end
  if o.list and o.list ~= "" then argv[#argv + 1] = "--list"; argv[#argv + 1] = o.list end
  run(argv, function(j, err, detail)
    if j then
      log("加了：%s · %s · %s%s", o.title or "", o.due or "没时间", j.list or "", j.fellBack and "（点名的列表没找到）" or "")
      refreshAfterChange(reminders)
    end
    if err == "denied" then block(reminders, detail) end
    cb(j, err, detail)
  end)
end

-- 在默认日历里建日程（11-07 晚用户：带 event 和时间约束的事项进日历）。o = { title, start（"YYYY-MM-DD HH:MM" 或 "YYYY-MM-DD" 全天）, minutes, alert, location }
-- 没说多久就一小时、提前 10 分钟提醒（用户定的默认，R.config.eventMinutes / eventAlert）
function R.addEvent(o, cb)
  local argv = { "addEvent", "--title", o.title or "", "--start", o.start or "",
    "--minutes", tostring(math.floor(tonumber(o.minutes) or R.config.eventMinutes)),
    "--alert", tostring(math.floor(tonumber(o.alert) or R.config.eventAlert)) }
  if o.location and o.location ~= "" then argv[#argv + 1] = "--location"; argv[#argv + 1] = o.location end
  run(argv, function(j, err, detail)
    if j then
      log("建了日程：%s · %s · %s", o.title or "", o.start or "", j.calendar or "")
      if j.access == "write" then block(events, "write") else refreshAfterChange(events) end
    end
    if err == "denied" then block(events, detail) end
    cb(j, err == "denied" and "denied-events" or err, detail)
  end)
end

-- 语音技能 add_event：DeepSeek 挑中、填好参数；先看再做那一步亮出「建日程：开会 · 2026-11-08 15:00」
function R.skills()
  return { {
    name = "add_event", label = "建日程",
    description = "在日历里建一个日程：有具体事情、又有时间约束的活动（「明天下午三点开会」「周五晚上七点和朋友吃饭」「下周一上午见导师」）。"
      .. "只要到点叫一下、没说事情的用 set_alarm；没有开始时间的待办（「提醒我交报告」「记一下买牛奶」）用 add_reminder。",
    params = {
      title = { type = "string", description = "事情，简短，不带时间（开会、和朋友吃饭）" },
      start = { type = "string", description = "开始时间，本地时间 YYYY-MM-DD HH:MM；只说了哪天没说几点就写 YYYY-MM-DD（建全天）" },
      minutes = { type = "number", description = "多长（分钟），用户没说就不填（默认 60）" },
      location = { type = "string", description = "地点，没说就不填" },
    },
    required = { "title", "start" }, confirm = false,
    run = function(a, done)
      local title = tostring(a.title or ""):gsub("^%s+", ""):gsub("%s+$", "")
      local start = tostring(a.start or "")
      if title == "" or not (start:match("^%d%d%d%d%-%d%d%-%d%d %d%d?:%d%d$") or start:match("^%d%d%d%d%-%d%d%-%d%d$")) then
        return done(false, "什么时候、什么事？没听清。")
      end
      R.addEvent({ title = title, start = start, minutes = a.minutes, location = a.location }, function(j, err)
        if not j then return done(false, R.errText(err)) end
        local when = j.allDay and os.date("%m-%d 全天", j.start) or (os.date("%m-%d %H:%M", j.start) .. "–" .. os.date("%H:%M", j["end"]))
        done(true, "记进日历了：" .. title .. " · " .. when)
      end)
    end,
  } }
end

-- 一条的短写法
function R.line(it)
  local t = it.title or ""
  if it.overdue then return "过期 · " .. t end
  if it.due and not it.allDay then return os.date("%H:%M", it.due) .. " " .. t end
  if it.due then return "今天 · " .. t end
  return t
end

-- 「明天 15:00」「周五」「10月30日」：给预览、确认条用
local WEEK = { "日", "一", "二", "三", "四", "五", "六" }
function R.dueText(due)
  if not due or due == "" then return "不定时间" end
  local y, m, d, H, M = due:match("^(%d+)-(%d+)-(%d+)%s*(%d*):?(%d*)")
  if not y then return due end
  local ts = os.time({ year = tonumber(y), month = tonumber(m), day = tonumber(d), hour = 12 })
  local today = os.time({ year = os.date("*t").year, month = os.date("*t").month, day = os.date("*t").day, hour = 12 })
  local diff = math.floor((ts - today) / 86400 + 0.5)
  local day
  if diff == 0 then day = "今天" elseif diff == 1 then day = "明天" elseif diff == 2 then day = "后天"
  elseif diff > 2 and diff < 7 then day = "周" .. WEEK[os.date("*t", ts).wday]
  else day = string.format("%d月%d日", tonumber(m), tonumber(d)) end
  if H ~= "" then return day .. " " .. H .. ":" .. M end
  return day
end

-- ---------------------------------------------------------------- 到点提醒
local alarms = {}              -- id → { it, timer }
local alertGeneration = 0
local missed = {}              -- 锁屏 / 离开时到点的，回来补说
local gameEndAt                -- 上一次出游戏是几点（desktop.game(false)）：攒着到期的兜底看它（刚出游戏、补报队列来不及说的那条照样补说）
local replayTimer
local refreshTimer, wakeWatcher, wakeTimer

local function away()
  return hs.host.idleTime() > 300 or R.locked
end

local function natsume() return C and C.use("natsume") end

-- 你在打游戏（桌面互动 desktop.gaming()：osu! 这类在前台）：不说、不发通知，攒着，切出去后照「回来补说」那条路说
-- （用户定的底线「不要影响我打游戏」）
-- 桌面互动在（有 say）时不用这个：交给它的闸门攒（见 fire）；这里只给旧的 / 不在的那一路用
local function gaming()
  local d = C and C.use("desktop")
  return d ~= nil and d.gaming ~= nil and d.gaming() == true
end

-- 她看得见吗（需求 06 第 20 条）：网页窗口亮着、前台不是全屏。开会时被桌面互动藏起来也是 hide()，一样算藏着
function R.seen(N)
  local wv = N and N.webview and N.webview()
  if not (wv and wv:isVisible()) then return false end
  local fw = hs.window.focusedWindow()
  return not (fw and fw:isFullScreen())
end

-- 她藏着或你在全屏应用里：改发一条系统通知（点了打开提醒事项），她不说
local function notify(body, title)
  hs.notify.new(function() hs.application.launchOrFocusByBundleID("com.apple.reminders") end,
    { title = title or "到点了", informativeText = body, withdrawAfter = 0, soundName = hs.notify.defaultNotificationSound }):send()
end

-- 守护：桌面互动不在（或旧的没有 say）时照旧直接叫她说。日志不记标题
local function legacy(body)
  local N = natsume()
  local atEdge = N and N.skipWhileEdge and N.skipWhileEdge("到点提醒")
  if R.seen(N) and not atEdge then
    log("到点：直接说")
    N.react("success", "到点了：" .. body)
  else
    log("到点（她藏着或全屏，发通知）")
    notify(body)
  end
end

-- 桌面互动的说话出口（natsume-desktop/init.lua 的 api.say）：没有就是 nil
local function desk()
  local d = C and C.use("desktop")
  return d and d.say and d or nil
end

-- 稍后（R.SNOOZE 后再提醒一次）：id → 计时器；稍后过一次的记在 snoozed（只再提醒一次）。
-- snoozed 按「id@截止时间」记：改了时间的（或重复的待办到了下一次）算新的一次，又能稍后（日程那边是 id@开始时间）
local snoozes, snoozed = {}, {}
local function snoozeKey(it) return tostring(it.id) .. "@" .. tostring(it.due) end
local function unsnooze(id)
  local tm = id and snoozes[id]
  if tm then tm:stop(); drop(tm); snoozes[id] = nil end
end

-- 现在该给哪些按钮（nil = 不给卡）和卡开多久
local function choicesFor(it, t)
  if not (it and it.id and it.due) then return nil end
  local stop = it.due + R.LATE
  if t >= stop then return nil end
  local list = { { id = "done", label = "完成" } }
  if not snoozed[snoozeKey(it)] then list[#list + 1] = { id = "later", label = "稍后" } end
  list[#list + 1] = { id = "dismiss", label = "收起" }
  return list, math.min(R.CARD, stop - t)
end

-- 点了按钮以后她回的一句（不是主动的话：照常出声、不过闸门）。wait = 0：刚点完你多半还在动鼠标、打字，不等（say.lua 等完才看 force）；
-- key 单独一格，不顶掉排着的到点那句
-- 这时已经进了开会、勿扰：不出声，改发系统通知（#261 验收：force 会绕过闸门）
local function reply(text)
  local d = desk()
  local st = d and d.status and d.status() or {}
  if st.meeting or st.focus then log("待办卡：回话改发通知（开会或勿扰）"); return notify(text, "提醒事项") end
  if d then d.say("todo", nil, text, { voiced = true, force = true, wait = 0, key = "reply" })
  else local N = natsume(); if N and N.say then N.say(text, { hold = 5000 }) end end
end

local speak
local comeBack                 -- 回来补说（定义在下面）：攒着到期的兜底也要叫它
local function onChoice(it, id)
  log("待办卡：点了 %s", id)                             -- 只记固定的按钮 id
  if id == "done" then
    unsnooze(it.id)
    R.complete(it.id, function(j, err)
      log("待办卡：完成 %s", j and "ok" or ("失败 " .. tostring(err)))
      if not j then reply(R.FAIL_LINE) end
    end, it.due)                                         -- 带上卡上的截止时间：对不上（改了期、重复的到了下一次）就不标

  elseif id == "later" then
    if snoozed[snoozeKey(it)] or snoozes[it.id] then return end
    snoozed[snoozeKey(it)] = true
    local generation = alertGeneration
    local tm
    tm = keep(hs.timer.doAfter(R.SNOOZE, function()
      drop(tm)
      if snoozes[it.id] ~= tm then return end
      snoozes[it.id] = nil
      -- 现读一次：这 10 分钟里在提醒事项 App 里标完成了、删了就不说；读失败按原来那条说
      R.today(function(items)
        if generation ~= alertGeneration or not R.config.alert then return end
        local cur = items == nil and it or nil
        for _, x in ipairs(items or {}) do if x.id == it.id then cur = x end end
        if not cur then log("待办卡：稍后的那条已经不在了"); return end
        if cur.due and cur.due > now() then log("待办卡：稍后的那条改到以后了"); return end   -- 改了时间：到时候自己的提醒会响
        if away() or (gaming() and not desk()) then missed[#missed + 1] = cur; return end   -- 同 fire
        speak(cur, POSE)                                 -- 再提醒一次算当场到点：带动作
      end, true)
    end))
    snoozes[it.id] = tm
  elseif id == "dismiss" then
    unsnooze(it.id)
  end
end

-- say.lua 攒进补报队列的那几种原因（和 say.lua 里 gate.queue 的那一行同一份）
-- 专注不算：专注一轮常常 30 分钟以上，攒着会过期；和开会、勿扰一样当场发通知（say.lua 照样攒了一份，补说时 retext 认出来不说）
local HELD = { ["游戏"] = true, ["微信"] = true, ["apps"] = true, ["typing"] = true, ["chat"] = true }
local holds = {}               -- 攒着到期的计时器（关掉到点提醒、停下插件时一起停）

-- 按现读到的名单（R.today 的 items）过滤一串待办（#262，和下面 recheck 同一条规矩）：名单里没有（标完成、删了）、改到以后了的去掉，
-- 留下的换成现读到的那份（截止时间是最新的，点完成交的 --due 才对得上）；保持原来的顺序，同一条只留一份。
-- 读失败（items == nil）按原来的；没有 id 的（R.fire 自测）查不了，留着
local function latest(items, list)
  local out, seen = {}, {}
  for _, it in ipairs(list) do
    local cur = it
    if items and it.id ~= nil then
      cur = nil
      for _, x in ipairs(items) do if x.id == it.id then cur = x end end
      if cur and cur.due and cur.due > now() then cur = nil end
    end
    if cur and not (it.id ~= nil and seen[it.id]) then
      if it.id ~= nil then seen[it.id] = true end
      out[#out + 1] = cur
    end
  end
  return out
end
-- 几条一起补说的那句：「xx 等 N 件」；只剩一条就是它的名字
local function groupBody(list)
  if #list == 1 then return list[1].title or "" end
  return (list[1].title or "") .. " 等 " .. #list .. " 件"
end

-- 说一句。it = 这条待办（给按钮）；nil = 补说「xx 等 N 件」那句（group = 那几条），不给卡。
-- pose = 要的动作：当场到点给 POSE（看时间，say.lua 换成 success 反应）；回来补说给 nil，只出话（N.say），不补动作（和 #239 一样）
local function say(body, it, group, pose)
  local d = desk()
  if not d then return legacy(body) end
  local text = "到点了：" .. body
  local opts
  local generation = alertGeneration
  local edged = false                                    -- 开口前碰上躲边（retext 里查的）
  local queued = false                                   -- 攒进过桌面互动的补报队列（补说前要现读）
  local gone = false                                     -- 补说前现读：已标完成、删了、改到以后了
  local spoken, notified = false, false                  -- 说出来了；已经发过通知（专注时、攒着到期）：之后补说也不说
  local holdTimer
  opts = {
    key = it and it.id or nil,                           -- 两条同时到点各排各的
    -- 照以前一样念出来（不看「主动的话也念出来」；静音时照旧不出声）。voiced 的话 say.lua 不查躲边、不排 S.GAP，
    -- 躲边在下面 retext 里自己查（和以前一样改发通知）
    voiced = true,
    expire = now() + R.HOLD,                             -- 攒着最多到这一刻（gate.queue 用它；补报队列过了就丢，这边的 holdTimer 接着发通知）
    -- 按钮在真开口那一刻现算（say.lua 开口前调 retext）：等你停手、攒着补说的这阵里过了 R.LATE 就不给卡
    retext = function()
      if generation ~= alertGeneration or notified or gone then gone = true; return nil end   -- 已经发过通知（专注时、攒着到期）或不在了：补说时不再说
      local N = natsume()
      if N and N.skipWhileEdge and N.skipWhileEdge("到点提醒") then edged = true; return nil end
      edged = false
      if it then opts.choices, opts.choiceTtl = choicesFor(it, now()) end
      return text
    end,
    -- 真开口前（say.lua 每条路开口前都调它，补报也是）：攒着补说的现读一次提醒事项（和稍后再提醒一样），
    -- 在 App 里标完成了、删了、改到以后了就不说、不弹卡；读失败按原来那条说（say.lua 等 S.RECHECK 秒没回来也按 retext）。
    -- 第一次到点（没攒过）不读，直接按 retext。回调里再走一遍 retext：躲边、按钮按这一刻算
    recheck = (it or group) and function(cb)
      if not queued then return cb(opts.retext()) end
      R.today(function(items)
        if items and not it then                         -- 「xx 等 N 件」那句（#262）：逐条过滤，剩下的重拼；剩一条也不给卡（卡在开口前定不下来）
          local left = latest(items, group)
          if #left == 0 then
            gone = true
            log("到点：攒着的那几条都不用说了，不补说")
            return cb(nil)
          end
          if #left < #group then log("到点：攒着的那几条剩 %d 条", #left) end
          group, body = left, groupBody(left)
          text = "到点了：" .. body
        elseif items then
          local cur
          for _, x in ipairs(items) do if x.id == it.id then cur = x end end
          if not cur or (cur.due and cur.due > now()) then
            gone = true
            log("到点：攒着的那条%s，不补说", cur and "改到以后了" or "已经不在了")
            return cb(nil)
          end
        end
        cb(opts.retext())
      end, true)
    end or nil,
    onChoice = it and function(id) if generation == alertGeneration then onChoice(it, id) end end or nil,
    -- 说出来了（said）就完了。没说出来：
    --   游戏、微信、安静的应用、打字 / 聊天卡等过 60 秒 → say.lua 已经攒进桌面互动的补报队列（gate.lua 的 KEEP.todo），回来补说；到期没说出来改发通知
    --   专注 → 当场发通知（专注常常超过 R.HOLD）
    --   锁屏、离开 → 放回这边的补说单（回来时 comeBack 说）
    --   被新的同一条顶掉、这句关掉了 → 不管
    --   其余（开会、勿扰、藏着、全屏、躲边、别的在用等太久、夏目没起来）→ 照以前改发系统通知（勿扰时系统自己收起）
    done = function(said, why)
      if generation ~= alertGeneration then return end
      if said then spoken = true; return end
      if gone then return end                            -- 补说前现读：已经不用说了（上面记过日志）
      if HELD[why] then
        queued = true
        log("到点：攒着补说（%s）", tostring(why))
        -- 兜底（#261 验收）：到期（opts.expire）还没补说出来，补报队列会悄悄丢掉；这边到期后现读一次，还在就改发系统通知
        if not holdTimer then
          local tm
          tm = keep(hs.timer.doAfter(math.max(0, opts.expire - now()) + R.HOLD_GRACE, function()
            drop(tm); holds[tm] = nil
            if generation ~= alertGeneration or spoken or gone or notified then return end
            notified = true                                -- 之后补报队列里这份就算轮到也不说（retext 认出来）
            -- 还在打游戏（打过 R.HOLD 了）：不发通知（用户定的底线「不要影响我打游戏」），放进补说单，出游戏后 comeBack 补说（只出话）。
            -- 游戏时到点改走闸门以后（见 fire），打得久的都会到这里，以前只有碰巧的才会。
            -- 刚出游戏（出游戏在到期前 R.HOLD_GRACE 秒以内，或在到期和这一刻之间）也一样（#316 新机独立审查）：出游戏那一刻补报队列
            -- 已经把过期的这份丢了（或等它那 2 秒里过了期），comeBack 那时补说单还是空的；不接着补说就只剩一条通知。
            -- 补报队列那份已经过期、不会再说（上面 notified 也挡着），这边补说一次，不会说两次
            -- 只认被游戏挡住的这条（闸门说「游戏」）：聊天卡、打字等挡住的，其间碰巧出了一次游戏，照旧发通知（#316 新机审查 7320139453）
            local justOut = why == "游戏" and gameEndAt ~= nil and gameEndAt >= opts.expire - R.HOLD_GRACE
            if (gaming() or justOut) and (it or group) then
              log("到点：攒着到期%s，出游戏后再说", gaming() and "还在打游戏" or "时刚出游戏")
              for _, x in ipairs(group or { it }) do missed[#missed + 1] = x end
              if not gaming() then comeBack() end
              return
            end
            if not it then
              if not group then log("到点：攒着到期，发通知"); return notify(body) end
              -- 「xx 等 N 件」那句（#262）：现读一次逐条过滤，全没了不发
              return R.today(function(items)
                if generation ~= alertGeneration then return end
                local left = latest(items, group)
                if #left == 0 then log("到点：攒着到期，那几条都已经不在了"); return end
                log("到点：攒着到期，发通知")
                notify(groupBody(left))
              end, true)
            end
            R.today(function(items)
              if generation ~= alertGeneration then return end
              local cur = items == nil and it or nil
              for _, x in ipairs(items or {}) do if x.id == it.id then cur = x end end
              if not cur or (cur.due and cur.due > now()) then log("到点：攒着到期，那条已经不在了"); return end
              log("到点：攒着到期，发通知")
              notify(body)
            end, true)
          end))
          holdTimer = tm
          holds[tm] = true
        end
      elseif why == "锁屏" or why == "离开" then
        log("到点：回来再说（%s）", tostring(why))
        for _, x in ipairs(group or { it }) do missed[#missed + 1] = x end
      elseif why == "focus" then
        notified = true                                  -- say.lua 也攒了一份：补说时 retext 认出来不说
        log("到点（专注，发通知）")
        notify(body)
      elseif why == "被新的顶掉" or why == "这句关掉了" then
        log("到点：不说（%s）", tostring(why))
      else
        log("到点（%s，发通知）", edged and "躲边" or tostring(why))
        notify(body)
      end
    end,
  }
  log("到点：经桌面互动")
  d.say("todo", pose, text, opts)
end

function speak(it, pose) say(it.title or "", it, nil, pose) end

-- 离开、锁屏：放进这边的补说单，回来补说（comeBack）。
-- 打游戏：桌面互动在时照样交给它（闸门说「游戏」→ 攒进补报队列，出游戏后 watch/game.lua 补说，只出话不带动作，#239），
-- 和聊天卡挡住同一路（#180 新机实测：以前先放进这边的补说单，回来补说带了「看时间」的反应和动作，声音也没出来）。
-- 游戏打过 R.HOLD 还没出来（或到期前后刚出来、补报队列来不及说）：攒着到期不发通知，放进补说单，出游戏后补说一次（见 say 里的兜底）。
-- 桌面互动不在（或旧的没有 say）：没有补报队列，照旧放进补说单，出游戏后补说
local function fire(it)
  alarms[it.id] = nil
  if not R.config.alert then return end
  if away() or (gaming() and not desk()) then missed[#missed + 1] = it; return end
  speak(it, POSE)
end
R.fire = fire   -- 自测用：hs -c 'core.get("natsume-reminders").fire({ title = "…" })'

function cancelAlerts()
  alertGeneration = alertGeneration + 1
  for id, alarm in pairs(alarms) do alarm.timer:stop(); alarms[id] = nil end
  if replayTimer then replayTimer:stop(); replayTimer = nil end
  missed = {}
  for id in pairs(snoozes) do unsnooze(id) end           -- 排着的稍后一起取消
  for tm in pairs(holds) do tm:stop(); drop(tm); holds[tm] = nil end   -- 攒着到期的兜底也停
  snoozed = {}
end

-- 标完成（#180 待办卡的「完成」）：成功后缓存作废、回来补说的单子里拿掉、重排（今天的单子里没了它，排着的提醒也停掉）。
-- 日志里不记 id（run 只记子命令和结果）
function R.complete(id, cb, due)
  cb = cb or function() end
  if type(id) ~= "string" or id == "" then return cb(nil, "bad") end
  local argv = { "complete", "--id", id }
  if tonumber(due) then argv[#argv + 1] = "--due"; argv[#argv + 1] = tostring(math.floor(tonumber(due))) end
  run(argv, function(j, err, detail)
    if j then
      for i = #missed, 1, -1 do if missed[i].id == id then table.remove(missed, i) end end
      unsnooze(id)
      refreshAfterChange(reminders)
    end
    if err == "denied" then block(reminders, detail) end
    cb(j, err, detail)
  end)
end

function R.alertChanged()
  if R.config.alert then R.schedule() else cancelAlerts() end
end

function planReminders(items)
  if not items or not R.config.alert then return end
  local current = {}
  for _, it in ipairs(items) do
    if it.id and it.due and not it.allDay then current[it.id] = it end
  end
  for id, alarm in pairs(alarms) do
    local it = current[id]
    if it and it.due == alarm.it.due then
      alarm.it = it
      current[id] = nil
    else
      alarm.timer:stop()
      alarms[id] = nil
    end
  end
  local t = now()
  for id, it in pairs(current) do
    if it.due > t then
      local alarm = { it = it }
      alarm.timer = hs.timer.doAfter(it.due - t, function()
        if alarms[id] == alarm then fire(alarm.it) end
      end)
      alarms[id] = alarm
    end
  end
end

function R.schedule()
  R.today(planReminders, true)
end

function comeBack(reuseRecentRead)
  if replayTimer or not R.config.alert or #missed == 0 or away() or gaming() then return end
  local pending
  pending = hs.timer.doAfter(2, function()
    if replayTimer ~= pending then return end
    if not R.config.alert or away() or gaming() then replayTimer = nil; return end
    -- 补说前现读一次（#262，和攒着补说的 recheck 同一条规矩）：锁屏、离开这阵里在 App 里标完成、删了、改到以后的不说、不弹卡。
    -- 读的这阵 replayTimer 还占着，不会再起一轮；读完再拿补说单（读的时候点完成拿掉的、新放进来的都算上）。
    -- 现读等 R.REPLAY_WAIT 秒还没回来（小程序卡住、在编译、第一次等授权）：按原来的补说单说，不一直占着；晚回来的不再说一次
    local settled, waitTimer = false, nil
    local function go(items)
      if settled then return end
      settled = true
      if waitTimer then waitTimer:stop(); drop(waitTimer); waitTimer = nil end
      if replayTimer ~= pending then return end           -- 关掉到点提醒、插件停下（cancelAlerts 清掉了）
      replayTimer = nil
      if not R.config.alert or away() or gaming() then return end   -- 又走开了：补说单原样留着，下次回来再说
      local list = latest(items, missed)
      if #list < #missed then log("回来补说：%d 条已经不用说了", #missed - #list) end
      missed = {}
      if #list == 0 then return end
      -- 补说只出话、不带动作（pose = nil，#239）：锁屏、离开那阵的动作回来再补演就过时了
      if #list == 1 then speak(list[1], nil)             -- 剩一条：按单条说，带卡
      else say(groupBody(list), nil, list, nil) end      -- 几条：一句说，不给卡（一张卡只对一条待办，「完成」点了不知道是哪件）
    end
    R.today(function(items) go(items) end, not reuseRecentRead)
    if not settled then
      waitTimer = keep(hs.timer.doAfter(R.REPLAY_WAIT, function()
        local tm = waitTimer; waitTimer = nil
        if tm then drop(tm) end
        if settled then return end
        log("回来补说：现读超时，按原来的说")
        go(nil)
      end))
    end
  end)
  replayTimer = pending
end

function R.start(ctx)
  C = ctx
  ensure(function() end)
  -- 到点提醒关了也照常读：聊天的「此刻」要用
  local function refresh()
    R.today(planReminders)
    if (events.used or C.use("desktop")) and not gaming() then R.events(function() end) end
  end
  refreshTimer = hs.timer.doEvery(R.config.refresh, refresh)
  R.firstRead = hs.timer.doAfter(20, refresh)
  wakeWatcher = hs.caffeinate.watcher.new(function(e)
    local w = hs.caffeinate.watcher
    if e == w.screensDidLock or e == w.screensaverDidStart or e == w.screensDidSleep or e == w.systemWillSleep then
      R.locked = true
      if wakeTimer then wakeTimer:stop(); wakeTimer = nil end
    elseif e == w.screensDidUnlock or e == w.screensaverDidStop or e == w.systemDidWake or e == w.screensDidWake then
      if wakeTimer then wakeTimer:stop() end
      wakeTimer = hs.timer.doAfter(8, function()
        wakeTimer = nil
        R.locked = (hs.caffeinate.sessionProperties() or {}).CGSSessionScreenIsLocked == true
        if R.locked then return end
        refresh()
        comeBack(true)
      end)
      if e == w.screensDidUnlock or e == w.screensaverDidStop then R.locked = false end
    end
  end):start()
  -- 离开超过 5 分钟后回来（没锁屏的情况）：每 30 秒看一眼
  R.idleTimer = hs.timer.doEvery(30, function() if #missed > 0 and hs.host.idleTime() < 30 and not R.locked then comeBack() end end)
  ctx.on("desktop.game", function(on) if not on then gameEndAt = now(); comeBack() end end)
  return R
end

-- 停下（core.reload("natsume-reminders") 单独重载时，由插件的 stop 调）：常驻的计时器、监听都收掉
function R.stop()
  lifecycle = lifecycle + 1
  cancelAlerts()
  if wakeTimer then wakeTimer:stop(); wakeTimer = nil end
  for _, t in pairs({ refreshTimer, R.firstRead, R.idleTimer }) do if t then t:stop() end end
  if wakeWatcher then wakeWatcher:stop() end
  refreshTimer, R.firstRead, R.idleTimer, wakeWatcher = nil, nil, nil, nil
  for _, entity in ipairs({ events, reminders }) do
    entity.items, entity.at, entity.retryAt, entity.status, entity.used = nil, nil, nil, nil, nil
    local waiting = entity.waiting or {}
    entity.waiting = nil
    for _, cb in ipairs(waiting) do cb(nil, "stopped") end
  end
  lists, R.default = {}, nil
  publishCalendar({})
  C = nil
end

R.test = { run = run, comeBack = comeBack }
return R
