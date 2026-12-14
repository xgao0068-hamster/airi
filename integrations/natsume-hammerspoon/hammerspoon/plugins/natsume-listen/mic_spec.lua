-- 麦克风管家 plugins/natsume-listen/mic.lua（11-12 单一麦克风重构第 2 步）：进程什么时候开着、一段一段怎么让、录完留多久。
-- 不真起 kws.py：hs.task 是假的，只看送了什么命令，再替它往回打 JSON 行。
local T = dofile((debug.getinfo(1, "S").source:match("^@(.*/)") or "./") .. "../../test/framework.lua")
local it, eq, has, ok = T.it, T.eq, T.has, T.ok

local M = require("plugins.natsume-listen.mic")
local logs = {}
local L = {
  config = { python = "/bin/sh", ffmpeg = "/bin/true", rec = T.tmp .. "/rec" },
  wakeLog = function(ev, f) logs[#logs + 1] = { ev = ev, f = f } end,
  here = T.tmp .. "/",
}
M.clipDir = T.tmp .. "/wake"

local function fresh() M.stop(); M.beforeOpen = nil; M.start(L); logs = {} end
local function proc() local ts = T.fake.tasks; return ts[#ts] end
local function say(t, line) t.stream(t, line .. "\n") end
local function timers(sec)
  local out = {}
  for _, tm in ipairs(T.fake.timers) do if tm.running and math.abs(tm.sec - sec) < 1e-6 then out[#out + 1] = tm end end
  return out
end
local function fire(sec) for _, tm in ipairs(timers(sec)) do tm.running = false; tm.fn() end end

it("没人要、唤醒也没开：不起进程", function()
  fresh()
  M.sync()
  ok(not M.running(), "不该起")
end)

it("open：起进程（--wake off），送 rec 带预录和最长秒数；kws 报开始写了叫 onStart，收好了叫 onEnd", function()
  fresh()
  local started, ended
  local h = M.open("按键", { pre = 0.3, max = 60, name = "key", onStart = function(x) started = x.pre end, onEnd = function(_, j) ended = j.why end })
  local t = proc()
  ok(M.running(), "该起了")
  has(table.concat(t.args, " "), "--wake off")
  has(t.input, "rec " .. h.id .. " 0.3 60 " .. h.path .. "\n")
  has(h.path, "/rec/key-")
  eq(M.status().who, "按键")
  say(t, '{"rec": "' .. h.id .. '", "path": "' .. h.path .. '", "pre": 0.3}')
  eq(started, 0.3)
  M.close(h)
  has(t.input, "recend " .. h.id .. "\n")
  say(t, '{"recEnd": "' .. h.id .. '", "secs": 1.2, "why": "说完", "cancelled": false}')
  eq(ended, "说完")
  ok(not M.busy(), "收完不忙了")
end)

it("唤醒关着：录完留 60 秒再关进程，期间再录不用重起", function()
  fresh()
  local h = M.open("按键", {})
  local t = proc()
  say(t, '{"recEnd": "' .. h.id .. '", "why": "说完"}')
  ok(t.running, "先留着")
  eq(#timers(M.config.linger), 1, "60 秒的计时")
  local h2 = M.open("听写", {})
  eq(proc(), t, "接着用同一个进程")
  eq(#timers(M.config.linger), 0, "又有人录了，计时收掉")
  say(t, '{"recEnd": "' .. h2.id .. '", "why": "说完"}')
  fire(M.config.linger)
  ok(t.terminated, "60 秒没人用就关")
end)

it("唤醒开着：录完进程照旧（接着认唤醒词），不计时", function()
  fresh()
  M.setWake(true)
  local t = proc()
  has(t.input, "wake on\n")
  local h = M.open("按键", {})
  say(t, '{"recEnd": "' .. h.id .. '", "why": "说完"}')
  eq(#timers(M.config.linger), 0)
  ok(t.running)
end)

it("开会这类（hard）：唤醒停；按键照样能录，录完马上关、不留", function()
  fresh()
  M.setWake(true)
  local t = proc()
  M.setHard(true)
  ok(t.terminated, "没人录：马上停")
  local h = M.open("按键", {})
  local t2 = proc()
  ok(t2 ~= t and t2.running, "按键照样起")
  ok(not (t2.input or ""):find("wake on", 1, true), "开会时不认唤醒词")
  say(t2, '{"recEnd": "' .. h.id .. '", "why": "说完"}')
  ok(t2.terminated, "录完马上关")
  eq(#timers(M.config.linger), 0, "不留")
end)

it("优先级：确认在录时按键来了，确认那段让出去；按键在录时确认来要，不给", function()
  fresh()
  local why
  local c = M.open("确认", { onEnd = function(_, j) why = j.why end })
  local k = M.open("按键", {})
  ok(k, "按键要给")
  local t = proc()
  say(t, '{"recEnd": "' .. c.id .. '", "why": "让给 ' .. k.id .. '"}')
  eq(why, "让给 " .. k.id)
  eq(M.status().who, "按键", "现在是按键在录")
  local c2, err = M.open("聊天", {})
  ok(c2 == nil, "低的不给")
  has(err, "按键")
end)

it("叫夏目那段在录时按键来了：先叫 beforeOpen 让 listen 停那一轮", function()
  fresh()
  local who
  M.beforeOpen = function(w) who = w end
  M.open("问", {})
  eq(who, "问")
  who = nil
  M.open("确认", {})
  ok(who == nil, "低优先级的不打断叫夏目")
end)

it("正在录时要重开（换麦克风、改唤醒词）：录完再重开", function()
  fresh()
  M.setWake(true)
  local t = proc()
  local h = M.open("按键", {})
  M.restart("换了麦克风")
  ok(t.running, "录着不重开")
  say(t, '{"recEnd": "' .. h.id .. '", "why": "说完"}')
  ok(t.terminated, "录完该重开了")
  ok(proc() ~= t and proc().running, "新进程起来了")
end)

it("进程自己退了：还开着的那段叫 onEnd（录音进程意外退出），10 秒后再起", function()
  fresh()
  M.setWake(true)
  local why
  M.open("按键", { onEnd = function(_, j) why = j.why end })
  local t = proc()
  t.running = false
  t.cb(1, "", "boom")
  eq(why, "录音进程意外退出")
  ok(not M.running())
  eq(#timers(10), 1, "10 秒后再试")
end)

it("cancel 送 reccancel；收好以后再 close / cancel 什么都不送", function()
  fresh()
  local h = M.open("按键", {})
  local t = proc()
  M.cancel(h)
  has(t.input, "reccancel " .. h.id .. "\n")
  say(t, '{"recEnd": "' .. h.id .. '", "why": "不要了", "cancelled": true}')
  local before = t.input
  M.close(h); M.cancel(h)
  eq(t.input, before)
end)

-- #194：录音进程一直不回 recEnd 时，正在写的那段（cur）要有兜底，不然后面的录音一直被当成「正给 … 用」
local function guardSec(max) return max + (M.config.recGrace or 30) end
-- 兜底按钟点算：假 hs 的钟是真钟（os.time），这里换成能往前拨的
local clock = os.time()
hs.timer.secondsSinceEpoch = function() return clock end
-- 兜底是 doEvery（假 hs 不记 doEvery），这里记下来；fresh194 先清掉 M.start 起的那个（换麦克风检查）
local everys = {}
local doEvery = hs.timer.doEvery
hs.timer.doEvery = function(sec, fn)
  local t = doEvery(sec, fn)
  everys[#everys + 1] = t
  return t
end
local taskNew = hs.task.new                               -- 有的用例让 start 失败：用例中途没过也不连累后面的
local function fresh194() hs.task.new = taskNew; fresh(); everys = {} end
local function guards()
  local out = {}
  for _, t in ipairs(everys) do if t.running then out[#out + 1] = t end end
  return out
end
local function tick() for _, t in ipairs(guards()) do t.fn() end end

it("#194 ① 进程没回 recEnd 就退了：持有者收到「录音进程意外退出」，cur 清掉、兜底停掉，下一次低优先级的也能拿到", function()
  fresh194()
  local why
  local h = M.open("按键", { max = 62, onEnd = function(_, j) why = j.why end })
  local t = proc()
  t.running = false
  t.cb(1, "", "boom")
  eq(why, "录音进程意外退出")
  ok(h.ended, "那段算收了")
  ok(not M.busy(), "cur 清掉")
  eq(#guards(), 0, "兜底跟着停")
  local c, err = M.open("聊天", { max = 32 })
  ok(c ~= nil, "低优先级的也能拿到：" .. tostring(err))
  ok(proc() ~= t and proc().running, "起了新进程")
end)

it("#194 ① 进程根本没起来（start 返回 false；按没有退出回调算）：不留占着的段，下一次能拿到", function()
  fresh194()
  local new = hs.task.new
  hs.task.new = function(...)
    local t = new(...)
    function t:start() return false end
    return t
  end
  local h, err = M.open("按键", { max = 62 })
  hs.task.new = new
  ok(h == nil, "起不来就别给")
  has(err or "", "起不来")
  ok(not M.busy(), "不留 cur")
  ok(not M.running(), "不当它在跑")
  local c, err2 = M.open("聊天", { max = 32 })
  ok(c ~= nil, "下一次能拿到：" .. tostring(err2))
  ok(proc().running, "这次起来了")
end)

it("#194 ② 进程一直不退也不回 recEnd：过了 max + 余量 就停掉进程、清 cur、按失败通知，下一次能拿到", function()
  fresh194()
  local why
  local h = M.open("按键", { max = 62, onEnd = function(_, j) why = j.why end })
  local t = proc()
  eq(#guards(), 1, "开段时就开着兜底")
  ok(M.open("聊天", { max = 32 }) == nil, "按键在录，低的先不给")
  clock = clock + guardSec(62) - 1
  tick()
  ok(not t.terminated and M.busy(), "钟点没到不动")
  clock = clock + 1
  tick()
  ok(t.terminated, "到点 terminate 进程")
  ok(why and why:find("录音进程", 1, true) and why:find("没收好", 1, true), "原因写清：" .. tostring(why))
  ok(h.ended, "那段算收了")
  ok(not M.busy(), "cur 清掉")
  eq(#guards(), 0, "没段了，兜底停掉")
  local c, err = M.open("聊天", { max = 32 })
  ok(c ~= nil, "下一次能拿到：" .. tostring(err))
  ok(proc() ~= t and proc().running, "起了新进程")
end)

it("#194 ② 不给 max 时按默认 60 秒算；唤醒开着时停掉卡住的进程后马上接着起", function()
  fresh194()
  M.setWake(true)
  local t = proc()
  M.open("按键", {})
  clock = clock + guardSec(60) - 1
  tick()
  ok(M.busy(), "还没到")
  clock = clock + 1
  tick()
  ok(not M.busy() and t.terminated, "到了")
  ok(proc() ~= t and proc().running, "唤醒要留着进程：接着起")
end)

it("#194 ③ 正常 recEnd 后兜底停掉；旧进程迟到的退出回调、过了旧段的钟点，都不动新的一段", function()
  fresh194()
  M.setWake(true)
  local t = proc()
  local ends = {}
  local h1 = M.open("按键", { max = 62, onEnd = function(_, j) ends[#ends + 1] = "h1:" .. tostring(j.why) end })
  eq(#guards(), 1)
  M.restart("换了麦克风")                                   -- 录完再重开：recEnd 后旧进程被停掉、起新进程
  say(t, '{"recEnd": "' .. h1.id .. '", "why": "说完"}')
  eq(#guards(), 0, "recEnd 到了，兜底停了")
  ok(t.terminated, "旧进程停了")
  local t2 = proc()
  ok(t2 ~= t and t2.running, "新进程")
  clock = clock + 40
  local h2 = M.open("确认", { max = 62, onEnd = function(_, j) ends[#ends + 1] = "h2:" .. tostring(j.why) end })
  t.cb(0, "", "")                                           -- 旧进程迟到的退出回调
  clock = clock + guardSec(62) - 40 + 1                     -- 过了 h1 的钟点，没过 h2 的
  tick()
  ok(not h2.ended, "新的一段不受影响")
  eq(M.status().who, "确认")
  ok(t2.running and not t2.terminated, "新进程照旧")
  eq(#ends, 1, "只有 h1 收到过一次 onEnd")
  eq(ends[1], "h1:说完")
  eq(#guards(), 1, "h2 的兜底还开着")
end)

it("#194 ③ 持有者在 onEnd 里马上又要了一段：新的那段的兜底照旧开着", function()
  fresh194()
  local h2
  local h1 = M.open("按键", { max = 62, onEnd = function() h2 = M.open("按键", { max = 62 }) end })
  local t = proc()
  say(t, '{"recEnd": "' .. h1.id .. '", "why": "说完"}')
  ok(h2 and M.busy(), "接着录")
  eq(#guards(), 1, "兜底照旧开着")
  clock = clock + guardSec(62)
  tick()
  ok(h2.ended and not M.busy(), "新的那段卡住也照样兜得住")
end)

it("#194 兜底的两个数：max 之上留 30 秒，每 5 秒看一眼", function()
  eq(M.config.recGrace, 30)
  eq(M.config.guardEvery, 5)
end)

-- 验收预核对 #199 第 1 条：被抢走的旧段一直没等到 recEnd，只收它自己，不停进程、不动正在录的新段
it("#194 被抢走的旧段过了钟点还没 recEnd：只把它按超时收掉，进程和正在录的新段照旧", function()
  fresh194()
  local ends = {}
  local c = M.open("聊天", { max = 62, onEnd = function(_, j) ends[#ends + 1] = "c:" .. tostring(j.why) end })
  local t = proc()
  clock = clock + 10
  local k = M.open("按键", { max = 62, onEnd = function(_, j) ends[#ends + 1] = "k:" .. tostring(j.why) end })
  eq(M.status().who, "按键")
  clock = clock + guardSec(62) - 10                         -- 到了聊天那段的钟点，没到按键的
  tick()
  ok(c.ended, "旧段收掉")
  eq(ends[1], "c:录音进程超时没收好")
  ok(not k.ended, "新段照旧")
  ok(t.running and not t.terminated, "进程不停")
  eq(M.status().who, "按键")
  eq(#guards(), 1, "新段的兜底还开着")
  say(t, '{"recEnd": "' .. c.id .. '", "why": "让给 ' .. k.id .. '"}')   -- 迟到的「让给」：不再叫一次
  eq(#ends, 1)
  clock = clock + 10
  tick()
  ok(k.ended and t.terminated, "新段自己卡住了照样停进程")
  eq(ends[2], "k:录音进程超时没收好")
end)

-- 验收预核对 #199 第 2 条：唤醒开着时，进程起不来按 5、15、60 秒、之后每 60 秒自动再试
it("#194 唤醒开着、兜底停掉进程后 start 起不来：按 5、15、60、60 秒退避再试，起来了就不再试", function()
  fresh194()
  M.setWake(true)
  local t = proc()
  M.open("按键", { max = 62 })
  local new = hs.task.new
  local failing = true
  hs.task.new = function(...)
    local x = new(...)
    local start = x.start
    function x:start() if failing then return false end return start(self) end
    return x
  end
  clock = clock + guardSec(62)
  tick()
  ok(t.terminated, "卡住的停了")
  ok(not M.running(), "新的没起来")
  local n = #T.fake.tasks
  for _, sec in ipairs({ 5, 15, 60, 60 }) do
    eq(#timers(sec), 1, sec .. " 秒后再试")
    fire(sec)
    eq(#T.fake.tasks, n + 1, "试了一次")
    n = #T.fake.tasks
  end
  failing = false
  fire(60)
  hs.task.new = new
  ok(M.running() and proc().running, "起来了")
  eq(#timers(5) + #timers(15) + #timers(60), 0, "不再试")
end)

it("#194 唤醒关着时 start 起不来：不自己重试，等下一次有人要", function()
  fresh194()
  local new = hs.task.new
  hs.task.new = function(...) local x = new(...); function x:start() return false end; return x end
  ok(M.open("按键", {}) == nil)
  hs.task.new = new
  eq(#timers(5), 0, "没人要就不试")
  local h, err = M.open("按键", {})
  ok(h ~= nil, "有人要时照常马上试：" .. tostring(err))
end)

it("#194 开会 / 唤醒关着时 start 起不来，之后唤醒恢复：照样起进程，不停在 failed", function()
  fresh194()
  M.setWake(true)
  local t = proc()
  M.setHard(true)
  ok(t.terminated, "开会：唤醒停")
  local new = hs.task.new
  hs.task.new = function(...) local x = new(...); function x:start() return false end; return x end
  ok(M.open("按键", {}) == nil, "起不来")
  hs.task.new = new
  eq(#timers(5), 0, "开会时不自己试")
  M.setHard(false)
  ok(M.running() and proc().running, "开完会唤醒接着起")
end)

M.stop()
T.done()
