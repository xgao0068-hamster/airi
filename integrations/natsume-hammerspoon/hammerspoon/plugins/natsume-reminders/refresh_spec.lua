-- PRO-417：实际启动两个插件的刷新入口。只替换时钟、系统事件和 open 助手的回包。
local T = dofile((debug.getinfo(1, "S").source:match("^@(.*/)") or "./") .. "../../test/framework.lua")
local eq, same, ok = T.eq, T.same, T.ok
local R = require("plugins.natsume-reminders.reminders")
local Calendar = require("plugins.natsume-desktop.watch.calendar")
local t, timers, systemEvent, locked, pending, counts, status, hold, meeting, due
local W = hs.caffeinate.watcher
W.screensDidWake, W.screensaverDidStart, W.screensaverDidStop = 6, 7, 8
W.new = function(fn)
  systemEvent = fn
  return { start = function(self) return self end, stop = function() systemEvent = nil end }
end
hs.caffeinate.sessionProperties = function() return { CGSSessionScreenIsLocked = locked } end
local attributes = hs.fs.attributes
hs.fs.attributes = function(path, field)
  if path:find("natsume-reminders/", 1, true) and not field then return { mode = "file", modification = 1 } end
  return attributes(path, field)
end
hs.host.idleTime = function() return 0 end
R.config.logDir = T.tmp
local realTime = os.time
os.time = function(date) if date then return realTime(date) end; return t end
local function timer(sec, fn, every)
  local tm = { at = t + sec, fn = fn, every = every and sec, stop = function(self) self.stopped = true end }
  timers[#timers + 1] = tm
  return tm
end
hs.timer.doAfter = timer
hs.timer.doEvery = function(sec, fn) return timer(sec, fn, true) end
local function advance(sec)
  local untilTime = t + sec
  while true do
    local nextTimer
    for _, tm in ipairs(timers) do
      if not tm.stopped and tm.at <= untilTime and (not nextTimer or tm.at < nextTimer.at) then nextTimer = tm end
    end
    if not nextTimer then break end
    t = nextTimer.at
    if nextTimer.every then nextTimer.at = t + nextTimer.every else nextTimer:stop() end
    nextTimer.fn()
  end
  t = untilTime
end

local function reply(task, result)
  T.write(task.out, hs.json.encode(result))
  task.cb(0, "", "")
end
hs.task.new = function(path, cb, args)
  eq(path, "/usr/bin/open")
  local command
  for i, arg in ipairs(args) do if arg == "--args" then command = args[i + 1] end end
  local task = { cb = cb, out = args[#args], args = args, terminate = function() end }
  function task:start()
    counts[command] = (counts[command] or 0) + 1
    if hold[command] or command == "auth" then pending[command] = self; return true end
    if status[command] ~= "full" then reply(self, { ok = false, error = "denied", detail = status[command] })
    elseif command == "events" then reply(self, { ok = true, items = meeting and { meeting } or {} })
    else reply(self, { ok = true, items = due and { due } or {}, lists = { "待办" }, default = "待办" }) end
    return true
  end
  return task
end

local function start(at)
  t, timers, pending, hold, locked = at or 1800000000, {}, {}, {}, false
  counts, status = { today = 0, events = 0, auth = 0 }, { today = "full", events = "full" }
  due = { id = "todo", title = "待办", due = t + 7200 }
  meeting = { id = "meeting", title = "会议", start = t + 7200, ["end"] = t + 8000 }
  local handlers = {}
  local ctx = { after = timer, keep = function(x) return x end, drop = function() end,
    on = function(key, cb) handlers[key] = cb end,
    emit = function(key, ...) if handlers[key] then handlers[key](...) end end,
    use = function(name)
      if name == "calendar" then return R end
      if name == "desktop" then return {} end
    end }
  R.config.alert = true
  R.start(ctx)
  return Calendar.start({ ctx = ctx, cfg = { eventLead = 5 }, flags = {},
    L = require("plugins.natsume-desktop.lines"), now = os.time, on = function() end })
end

T.it("3/20 秒首读、300 秒周期、锁睡和相邻恢复事件的助手次数", function()
  local cal = start()
  advance(3); same(counts, { events = 1, today = 0, auth = 0 })
  advance(17); same(counts, { events = 1, today = 1, auth = 0 })
  eq(R.peek()[1].id, "todo"); eq(cal.test.timers(), 1)
  advance(280); same(counts, { events = 2, today = 2, auth = 0 })
  advance(90)
  for _, event in ipairs({ W.screensDidLock, W.screensaverDidStart, W.screensDidSleep, W.systemWillSleep }) do
    systemEvent(event); advance(9)
  end
  same(counts, { events = 2, today = 2, auth = 0 })
  systemEvent(W.systemDidWake); advance(2); systemEvent(W.screensDidUnlock); advance(2)
  systemEvent(W.screensaverDidStop); advance(8)
  same(counts, { events = 3, today = 3, auth = 0 })
  systemEvent(W.screensDidWake); advance(1); systemEvent(W.screensDidLock); advance(8)
  same(counts, { events = 3, today = 3, auth = 0 })
  cal.refreshNow(); same(counts, { events = 4, today = 3, auth = 0 })
  R.stop()
end)

T.it("撤权清缓存和会议计时，强刷遵守每实体退避，3600 秒时可重试", function()
  local cal = start()
  advance(20)
  status.events = "write"
  cal.refreshNow()
  eq(R.peekEvents(), nil); eq(cal.test.timers(), 0); eq(R.peek()[1].id, "todo")
  cal.refreshNow()
  local denied
  R.events(function(_, err, detail) denied = { err, detail } end)
  same(denied, { "denied-events", "write" }); eq(counts.events, 2)
  status.today = "restricted"
  local alarm
  for _, tm in ipairs(timers) do if tm.at == due.due then alarm = tm end end
  R.schedule()
  ok(alarm.stopped); eq(R.peek(), nil); eq(R.default, nil); same(R.lists(), {})
  advance(3599); R.schedule(); cal.refreshNow()
  same(counts, { events = 2, today = 2, auth = 0 })
  status.events, status.today = "full", "full"
  advance(1); R.schedule(); cal.refreshNow()
  same(counts, { events = 3, today = 3, auth = 0 })
  eq(R.peek()[1].id, "todo"); eq(cal.test.timers(), 1)
  R.stop()
end)

T.it("显式授权只刷新选中的实体，旧在途结果不能在撤权后重新排提醒", function()
  local cal = start()
  status.events = "undetermined"
  R.config.alert = false
  advance(20)
  eq(R.peek()[1].id, "todo"); eq(R.peekEvents(), nil)
  hold.today = true
  local result
  R.today(function(items, err) result = { items, err } end, true)
  R.today(function() end, true)
  eq(counts.today, 2)
  local late = pending.today
  R.requestPermissions(function(j) eq(j.events, "full") end, "events")
  local auth = pending.auth
  T.has(table.concat(auth.args, " "), "auth --request --entity events")
  status.events = "full"
  reply(auth, { ok = true, events = "full", reminders = "denied" })
  same(counts, { events = 2, today = 2, auth = 1 })
  eq(cal.test.timers(), 1); eq(result[2], "denied")
  reply(late, { ok = true, items = { due } })
  eq(R.peek(), nil); eq(R.default, nil)
  R.stop()
end)

T.it("跨日恢复重新读取今天的窗口，成功空结果撤掉昨天的待办和会议", function()
  local cal = start(realTime({ year = 2026, month = 12, day = 6, hour = 23, min = 59, sec = 35 }))
  advance(20)
  eq(cal.test.timers(), 1); eq(R.peek()[1].id, "todo")
  due, meeting = nil, nil
  systemEvent(W.systemDidWake); advance(8)
  same(counts, { events = 2, today = 2, auth = 0 })
  eq(cal.test.timers(), 0); same(R.peek(), {})
  R.stop()
end)

-- MBPM1 黑盒（b040a65d 第 7 项）：助手写完结果就退出了，open -W 还没挂上等待，报错、退出 1。待办其实已经写进去了
local KEVENT = "Unable to block on applications (initial call to kevent() failed: No such process)\n"

T.it("open 没等上已经退出的助手（退出 1）：结果写好了就按结果算，新待办进缓存", function()
  start()
  advance(20)
  eq(counts.today, 1)
  hold.add = true
  local result
  R.add({ title = "新待办" }, function(j, err) result = { j = j, err = err } end)
  due = { id = "new", title = "新待办", due = t + 3600 }
  T.write(pending.add.out, hs.json.encode({ ok = true, list = "待办" }))
  pending.add.cb(1, "", KEVENT)
  eq(result.err, nil); eq(result.j.ok, true)
  eq(counts.add, 1); eq(counts.today, 2)
  eq(R.peek()[1].id, "new")
  R.stop()
end)

T.it("open 退出 1 又没有结果：照旧报启动失败", function()
  start()
  advance(20)
  hold.add = true
  local result
  R.add({ title = "新待办" }, function(j, err) result = { j = j, err = err } end)
  pending.add.cb(1, "", "LSOpenURLsWithRole() failed")
  eq(result.j, nil); eq(result.err, "launch")
  eq(counts.today, 1)
  R.stop()
end)

T.it("撤掉日历权限后，迟到的日程回包不能填回缓存、重新排会议预告", function()
  local cal = start()
  advance(20)
  eq(cal.test.timers(), 1)
  hold.events = true
  local result
  R.events(function(items, err) result = { items = items, err = err } end, true)
  local late = pending.events
  R.requestPermissions(function() end, "reminders")
  reply(pending.auth, { ok = true, events = "denied", reminders = "full" })
  eq(result.err, "denied-events"); eq(R.peekEvents(), nil); eq(cal.test.timers(), 0)
  reply(late, { ok = true, items = { meeting } })
  eq(R.peekEvents(), nil); eq(cal.test.timers(), 0)
  R.stop()
end)

T.done()
