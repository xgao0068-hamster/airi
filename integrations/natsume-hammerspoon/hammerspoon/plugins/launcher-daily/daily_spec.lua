-- 启动器日常命令的计时器和闹钟（plugins/launcher-daily/daily.lua，11-07 晚和学出来的闹钟插件合并）：
-- 算几点响、语音技能 set_alarm / cancel_alarm、到点响（通知、提示音、夏目说）、和启动器里打的同一张表、重载后接着走 / 补响 / 丢掉、
-- 搬原来闹钟插件存的。假 hs.timer 不会自己到点，测试里手动跑；不碰真文件、不联网。
local T = dofile((debug.getinfo(1, "S").source:match("^@(.*/)") or "./") .. "../../test/framework.lua")
local it, eq, same, ok, has = T.it, T.eq, T.same, T.ok, T.has

local D = require("plugins.launcher-daily.daily")
local NOW = os.time({ year = 2026, month = 11, day = 7, hour = 19, min = 38, sec = 0 })
D.now = function() return NOW end

local said, notes, sounds, js
hs.notify = { defaultNotificationSound = "默认", new = function(o) return { send = function() notes[#notes + 1] = o end } end }
hs.sound = { getByName = function(n) return { play = function() sounds[#sounds + 1] = n end } end }
local ctx = {
  js = function(fn, arg) js[#js + 1] = fn end,
  emit = function(kind, line) said[#said + 1] = kind .. " " .. tostring(line) end,
  T = function() end, hide = function() end, after = function() end,
}
local function reset()
  said, notes, sounds, js = {}, {}, {}, {}
  T.fake.timers = {}
end
local function fireAll()   -- 让所有没停的计时器跑一次（跑的过程中新建的也跑：提示音那几声）
  local i = 1
  while T.fake.timers[i] do local t = T.fake.timers[i]; if t.running then t.running = false; t.fn() end; i = i + 1 end
end
local function skill(name)
  for _, s in ipairs(D.skills()) do if s.name == name then return s end end
end
local function run(name, args)
  local got
  skill(name).run(args, function(okk, line) got = { ok = okk, line = line } end)
  return got
end
local function start() reset(); hs.settings.set("zhimo.launcher.timers", nil); D.start(ctx) end

T.section("算几点响")

it("一小时后：19:38 → 20:38；字符串的数字也认", function()
  eq(os.date("%H:%M", D.when({ minutes = 60 }, NOW)), "20:38")
  eq(os.date("%H:%M", D.when({ minutes = "60" }, NOW)), "20:38")
end)

it("具体时刻：今天还没过就今天，过了就明天；全角冒号也认", function()
  eq(D.when({ at = "20:38" }, NOW) - NOW, 3600)
  eq(os.date("%d %H:%M", D.when({ at = "7:00" }, NOW)), "08 07:00")
  eq(os.date("%H:%M", D.when({ at = "8：30" }, NOW)), "08:30")
end)

it("缺参数、参数不对：返回 nil 和一句话", function()
  local t, why = D.when({}, NOW); eq(t, nil); eq(why, "要多久以后叫你？")
  t, why = D.when(nil, NOW); eq(t, nil); ok(why)
  t, why = D.when({ minutes = -5 }, NOW); eq(t, nil); eq(why, "这个时间不太对。")
  t = D.when({ minutes = 99999 }, NOW); eq(t, nil)
  t, why = D.when({ at = "25:00" }, NOW); eq(t, nil); eq(why, "几点？没听清。")
end)

T.section("语音技能（原来闹钟插件的，名字照旧）")

it("set_alarm / cancel_alarm；description 写清带具体事情的归提醒事项", function()
  ok(skill("set_alarm") and skill("cancel_alarm"))
  eq(skill("set_alarm").params.minutes.type, "number")
  has(skill("set_alarm").description, "add_reminder"); has(skill("set_alarm").description, "skill_add_event")
end)

it("说「一小时后叫我关火」：进启动器同一张计时表（呼出时排最上面）、她回 20:38；夏目不另说「开始计时」", function()
  start()
  local got = run("set_alarm", { minutes = 60, text = "关火" })
  eq(got.ok, true); eq(got.line, "好，20:38 叫你。")
  local list = D.timerList()
  eq(#list, 1); eq(list[1].label, "关火"); eq(list[1].at, NOW + 3600)
  eq(hs.settings.get("zhimo.launcher.timers")[1].label, "关火", "存下来，重载后接着走")
  same(said, {}, "技能自己回话，不再说「开始计时」")
  D.stop()
end)

it("到点：弹通知（标题带几点）、放三声提示音、夏目说「到点了：关火。」、表里去掉", function()
  D.stop(); start()
  run("set_alarm", { minutes = 60, text = "关火" })
  fireAll()
  eq(#notes, 1); eq(notes[1].informativeText, "关火"); has(notes[1].title, "20:38")
  same(sounds, { "Glass", "Glass", "Glass" })
  same(said, { "done 到点了：关火。" })
  eq(#D.timerList(), 0)
  D.stop()
end)

it("设置：换提示音、只放一声、不弹通知", function()
  start()
  D.config.sound, D.config.times, D.config.notify = "Ping", 1, false
  run("set_alarm", { at = "20:00" })
  fireAll()
  same(sounds, { "Ping" }); eq(#notes, 0)
  D.config.sound, D.config.times, D.config.notify = "Glass", 3, true
  D.stop()
end)

it("启动器里打的（timerStart）照旧说「开始计时」；cancel_alarm 一起取消，说几个", function()
  start()
  D.timerStart(25 * 60, "收衣服")
  same(said, { "done 开始计时 25 分钟。" })
  run("set_alarm", { minutes = 10 })
  eq(#D.timerList(), 2)
  local got = run("cancel_alarm", {})
  eq(got.line, "取消了 2 个。"); eq(#D.timerList(), 0)
  eq(run("cancel_alarm", {}).line, "现在没有闹钟。")
  D.stop()
end)

it("缺参数：done(false, 问一句)，不进表", function()
  start()
  local got = run("set_alarm", {})
  eq(got.ok, false); eq(got.line, "要多久以后叫你？")
  eq(#D.timerList(), 0)
  D.stop()
end)

T.section("重载、搬家")

it("重载后接着走；期间过了点的：补响时间以内 5 秒后响，更早的丢掉", function()
  reset()
  hs.settings.set("zhimo.launcher.timers", {
    { id = 1, label = "开会", sec = 600, at = NOW + 600 },
    { id = 2, label = "刚过", sec = 60, at = NOW - 60 },
    { id = 3, label = "太早", sec = 60, at = NOW - 7200 },
  })
  D.start(ctx)
  local labels = {}
  for _, t in ipairs(D.timerList()) do labels[#labels + 1] = t.label .. "@" .. (t.at - NOW) end
  same(labels, { "刚过@5", "开会@600" })
  D.stop()
end)

it("补响设成 0：错过的都不补", function()
  reset()
  D.config.catchup = 0
  hs.settings.set("zhimo.launcher.timers", { { id = 2, label = "刚过", sec = 60, at = NOW - 60 } })
  D.start(ctx)
  eq(#D.timerList(), 0)
  D.config.catchup = 60
  D.stop()
end)

it("原来闹钟插件存的没响的：搬进这张表、清掉旧的", function()
  reset()
  hs.settings.set("zhimo.launcher.timers", nil)
  hs.settings.set("zhimo.natsume-alarm-timer.alarms", { { at = NOW + 1800, text = "喝水" }, { at = NOW + 3600 } })
  D.start(ctx)
  local list = D.timerList()
  eq(#list, 2); eq(list[1].label, "喝水"); eq(list[2].at, NOW + 3600)
  eq(hs.settings.get("zhimo.natsume-alarm-timer.alarms"), nil)
  eq(#hs.settings.get("zhimo.launcher.timers"), 2)
  D.stop()
end)

T.section("最新下载")

it("请求只启动后台任务，重开和停用后忽略过期结果", function()
  local list, replies = nil, 0
  local function result(rows) list = rows; replies = replies + 1 end
  local oldDir, scans = hs.fs.dir, 0
  hs.fs.dir = function() scans = scans + 1; return ipairs({}) end
  D.recent("downloads", result)
  hs.fs.dir = oldDir
  eq(scans, 0)
  eq(replies, 0)
  local first = T.fake.tasks[#T.fake.tasks]
  eq(first.path, "/usr/bin/python3")
  eq(first.args[#first.args], os.getenv("HOME") .. "/Downloads")
  D.recent("downloads", result)
  local second = T.fake.tasks[#T.fake.tasks]
  ok(first.terminated)
  first.cb(0, "[]")
  eq(replies, 0)
  second.cb(0, '[{"path":"/sample","t":123,"dir":false}]')
  eq(replies, 1)
  eq(list[1].path, "/sample")
  D.recent("downloads", result)
  local last = T.fake.tasks[#T.fake.tasks]
  D.stop()
  ok(last.terminated)
  last.cb(0, "[]")
  eq(replies, 1)
end)

T.section("同步配置要在 git 检出里跑 install.sh（PRO-713）")

it("没有代码检出（P.repo 为 nil）：回一句话，不开命令行、不起 osascript", function()
  local paths = require("core.paths")
  local keep, keepApp = paths.repo, paths.app
  reset()
  local c2 = setmetatable({ after = function(_, fn) fn() end, round = function() return 1 end }, { __index = ctx })
  D.start(c2)
  paths.repo = nil
  local tasks = #T.fake.tasks
  local good, err = pcall(D.sys, "syncConfig")
  local after, line = #T.fake.tasks, said[#said]      -- 先取数再还原：D.start 会顺手起 shortcuts 任务
  paths.repo, paths.app = keep, keepApp
  D.start(ctx)
  ok(good, err)
  eq(after, tasks, "没起任何任务")
  has(line, "没有代码检出")
end)

it("有代码检出：照旧开命令行跑 install.sh", function()
  local paths = require("core.paths")
  local keep, keepApp = paths.repo, paths.app
  reset()
  local c2 = setmetatable({ after = function(_, fn) fn() end, round = function() return 1 end }, { __index = ctx })
  D.start(c2)
  paths.repo, paths.app = "/假/仓库", "/假/仓库/integrations/natsume-hammerspoon"
  local good, err = pcall(D.sys, "syncConfig")
  local found
  for _, t in ipairs(T.fake.tasks) do
    if t.args and table.concat(t.args, " "):find("zsh '/假/仓库/integrations/natsume-hammerspoon/install.sh'", 1, true) then found = t end
  end
  paths.repo, paths.app = keep, keepApp
  D.start(ctx)
  ok(good, err)
  ok(found, "osascript 里要有 zsh '/假/仓库/integrations/natsume-hammerspoon/install.sh'")
end)

T.done()
