-- 提醒插件的建日程（plugins/natsume-reminders/reminders.lua，11-07 晚用户：带事情和时间的进日历）：
-- 技能 add_event 的参数检查、交给 R.addEvent 的东西、她回的那句；R.addEvent 拼给小程序的参数（默认一小时、提前 10 分钟）。
-- 小程序（夏目提醒.app）不真跑：R.addEvent 换成假的，或者看 hs.task 收到的参数。
local T = dofile((debug.getinfo(1, "S").source:match("^@(.*/)") or "./") .. "../../test/framework.lua")
local it, eq, same, ok, has = T.it, T.eq, T.same, T.ok, T.has

local R = require("plugins.natsume-reminders.reminders")
local function skill() return R.skills()[1] end
local function run(args)
  local got
  skill().run(args, function(okk, line) got = { ok = okk, line = line } end)
  return got
end

it("add_event：名字、description 写清和闹钟 / 提醒事项的分界；要 title 和 start", function()
  eq(skill().name, "add_event")
  has(skill().description, "set_alarm"); has(skill().description, "add_reminder")
  same(skill().required, { "title", "start" })
end)

it("参数不对（没事情、时间格式不对）：问一句，不建", function()
  local called = false
  local real = R.addEvent
  R.addEvent = function() called = true end
  eq(run({ title = "", start = "2026-11-08 15:00" }).ok, false)
  eq(run({ title = "开会", start = "明天三点" }).ok, false)
  eq(called, false)
  R.addEvent = real
end)

it("正常：交给 R.addEvent（带多长、地点）；她回「记进日历了：开会 · 11-08 15:00–16:00」；全天的写全天", function()
  local real, got = R.addEvent, nil
  local s = os.time({ year = 2026, month = 11, day = 8, hour = 15, min = 0 })
  R.addEvent = function(o, cb) got = o; cb({ ok = true, start = s, ["end"] = s + 3600, allDay = false, calendar = "日历" }) end
  local r = run({ title = " 开会 ", start = "2026-11-08 15:00", location = "三楼" })
  eq(r.ok, true); eq(r.line, "记进日历了：开会 · 11-08 15:00–16:00")
  eq(got.title, "开会"); eq(got.location, "三楼")
  R.addEvent = function(o, cb) cb({ ok = true, start = s, ["end"] = s + 86400, allDay = true }) end
  eq(run({ title = "出游", start = "2026-11-08" }).line, "记进日历了：出游 · 11-08 全天")
  R.addEvent = function(o, cb) cb(nil, "denied-events") end
  local bad = run({ title = "开会", start = "2026-11-08 15:00" })
  eq(bad.ok, false); has(bad.line, "日历的权限")
  R.addEvent = real
end)

it("失败的刷新跨过到点也保留提醒，恢复后按新结果调整", function()
  local realTime, realToday, realSeen, realNotify = os.time, R.today, R.seen, hs.notify
  local clock, items, spoken = 1000, {}, {}
  local utc = function() return clock end
  os.time = utc
  hs.host = { idleTime = function() return 0 end }
  hs.notify = { new = function(_, note)
    return { send = function() spoken[#spoken + 1] = note.informativeText end }
  end }
  R.today = function(cb) cb(items, items and nil or "timeout") end
  R.seen = function() return false end
  local okk, why = pcall(function()
    items = { { id = "a", due = 1120, title = "原提醒" } }
    R.schedule()
    local original = T.fake.timers[1]
    eq(original.sec, 120)
    items = nil
    R.schedule()
    eq(original.running, true)
    clock = 1121
    original.fn()
    same(spoken, { "原提醒" })

    items = { { id = "a", due = 1200, title = "已改期" }, { id = "b", due = 1300, title = "将删除" } }
    R.schedule()
    local modified, removed
    for _, timer in ipairs(T.fake.timers) do
      if timer.sec == 79 then modified = timer elseif timer.sec == 179 then removed = timer end
    end
    items = { { id = "a", due = 1250, title = "再改期" } }
    R.schedule()
    eq(modified.stopped, true)
    eq(removed.stopped, true)
    local latest = T.fake.timers[#T.fake.timers]
    eq(latest.sec, 129)
    R.schedule()
    eq(T.fake.timers[#T.fake.timers], latest)
    R.config.alert = false
    R.alertChanged()
    eq(latest.stopped, true)
    latest.fn()
    same(spoken, { "原提醒" })
  end)
  R.config.alert = true
  R.stop()
  os.time, R.today, R.seen, hs.notify = realTime, realToday, realSeen, realNotify
  if not okk then error(why, 0) end
end)

it("补报前切回游戏就继续等，下次真正切出只发一次", function()
  local gaming, received = true, {}
  local originalHost, originalNotify, originalSeen, originalToday = hs.host, hs.notify, R.seen, R.today
  hs.host = { idleTime = function() return 0 end }
  -- 切出游戏补说前要现读一次（#262）：这里不起小程序，现读当场回来、那条还在
  R.today = function(cb) cb({ { id = "game", title = "游戏中到点" } }) end
  hs.notify = { new = function(_, n) return { send = function() received[#received + 1] = n.informativeText end } end }
  R.seen = function() return false end
  local listeners = {}
  -- 这个用例只测试游戏中延后补报，启动时模拟已编好的 EventKit 助手。
  local attributes = hs.fs.attributes
  hs.fs.attributes = function() return { mode = "file", modification = 1 } end
  R.start({ use = function(name) if name == "desktop" then return { gaming = function() return gaming end } end end,
    on = function(name, fn) listeners[name] = fn end })
  hs.fs.attributes = attributes
  local game = listeners["desktop.game"]
  R.fire({ id = "game", title = "游戏中到点" })
  eq(#received, 0)
  gaming = false; game(false)
  local pending = T.fake.timers[#T.fake.timers]
  gaming = true; game(true); pending.fn()
  eq(#received, 0)
  gaming = false; game(false)
  pending = T.fake.timers[#T.fake.timers]
  pending.fn(); game(false); pending.fn()
  same(received, { "游戏中到点" })
  R.stop()
  hs.host, hs.notify, R.seen, R.today = originalHost, originalNotify, originalSeen, originalToday
end)

T.done()
