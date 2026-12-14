-- core/slow.lua：回调超过 300ms 记一行 core.slow，带插件名和在哪建的；参数、返回值原样传（需求 03 §7 第 2 条）。
local T = dofile((debug.getinfo(1, "S").source:match("^@(.*/)") or "./") .. "framework.lua")
local it, eq, same, ok = T.it, T.eq, T.same, T.ok

-- 真 Hammerspoon 里网页消息和套接字的回调是 C 对象的方法：按 hs.getObjectMetatable 拿到的那张表换。
-- 假 hs 没有这几样，这里补（不动 fake_hs.lua）；必须在 S.start（只换一次）之前装好。
-- 两张表都照 LuaSkin 的样子：__index 指向自己，方法就在表上。
-- 计时器照上游 timer.lua：doEvery 是 module.new(...):start()，跑的时候才去查 hs.timer.new（查到的是换过的那个）
local newTimers = {}
hs.timer.new = function(sec, fn)
  local t = { sec = sec, fn = fn, running = false, every = true }
  function t:start() self.running = true; return self end
  function t:stop() self.running = false; self.stopped = true; return self end
  newTimers[#newTimers + 1] = t
  return t
end
hs.timer.doEvery = function(...) return hs.timer.new(...):start() end
local mts = {}
hs.getObjectMetatable = function(name) return mts[name] end
local ucMt = {}
ucMt.__index = ucMt
function ucMt:setCallback(fn) self.cb = fn; return self end
mts["hs.webview.usercontent"] = ucMt
hs.webview = { usercontent = { new = function(name) return setmetatable({ name = name }, ucMt) end } }
local sockMt = {}
sockMt.__index = sockMt
function sockMt:setCallback(fn) self.cb = fn; return self end
function sockMt:connect(path, fn) self.path = path; if fn then fn() end; return self end
function sockMt:read() return self end
function sockMt:write(line) self.sent = (self.sent or "") .. line; return self end
function sockMt:disconnect() return self end
mts["hs.socket"] = sockMt
local sockets = {}
hs.socket = { new = function(...)                      -- 和真的一样：new(fn) 的回调直接记在对象上，不走 setCallback
  -- 严一点：明着传了参数就得是函数（夏目调的是 hs.socket.new()，包的时候不能多塞一个 nil 过去）
  if select("#", ...) > 0 and type((...)) ~= "function" then error("hs.socket.new：参数要是函数") end
  local s = setmetatable({ cb = (...) }, sockMt)
  sockets[#sockets + 1] = s
  return s
end }

local S = require("core.slow")
local lines = {}
S.start(function(ev, f) lines[#lines + 1] = { ev = ev, f = f } end)
local function slowLines(what)
  local o = {}
  for _, l in ipairs(lines) do if l.ev == "core.slow" and (what == nil or l.f.what == what) then o[#o + 1] = l end end
  return o
end
local function keys(t) local o = {}; for k in pairs(t) do o[#o + 1] = k end; table.sort(o); return table.concat(o, ",") end

T.section("core.slow")

it("快的不记，慢的记一行，参数和返回值原样", function()
  lines = {}
  local fast = S.decorate(function(a, b) return a + b, "x" end, "launcher", "doAfter", "launcher.lua:1")
  local x, y = fast(1, 2)
  eq(x, 3); eq(y, "x")
  eq(#lines, 0)
  local slow = S.decorate(function() T.fake.advance(450) return nil, 7 end, "natsume-roam", "doEvery", "roam.lua:9")
  local a, b = slow()
  eq(a, nil); eq(b, 7, "中间的 nil 也传过去")
  eq(#lines, 1)
  eq(lines[1].ev, "core.slow")
  same(lines[1].f, { by = "natsume-roam", what = "doEvery", site = "roam.lua:9", ms = 450 })
end)

it("出错照样往外抛", function()
  local bad = S.decorate(function() error("坏了") end, "x", "timer")
  ok(not pcall(bad))
end)

it("不是函数原样还回去（hs.task.new 的第三个参数可能是参数表）", function()
  local t = { "a" }
  eq(S.decorate(t, "x", "task"), t)
  eq(S.decorate(nil, "x", "task"), nil)
end)

it("换过的 hs.timer.doAfter 还是建计时器，回调照样跑", function()
  local ran = false
  local tm = hs.timer.doAfter(1, function() ran = true end)
  ok(tm)
  T.fake.fire()
  eq(ran, true)
end)

it("在哪建的：调用栈里没有插件文件时算 core 以外的第一个文件", function()
  local by, site = S.site(1)
  ok(by == "?" or by == "core", tostring(by))
  ok(site == nil or site:find("slow_spec.lua", 1, true), tostring(site))
end)

T.section("网页消息按类型分段（#169）")

it("body.type = ready 的慢回调记成「网页消息 ready」，字段恰好 by / what / site / ms", function()
  lines = {}
  local uc = hs.webview.usercontent.new("launcher")
  uc:setCallback(function() T.fake.advance(400); return "回了" end)
  eq(uc.cb({ body = { type = "ready" } }), "回了", "返回值原样")
  local got = slowLines()
  eq(#got, 1)
  eq(got[1].f.what, "网页消息 ready")
  eq(got[1].f.ms, 400)
  eq(keys(got[1].f), "by,ms,site,what", "字段集合")
  ok(type(got[1].f.site) == "string" and got[1].f.site:find("slow_spec.lua", 1, true), tostring(got[1].f.site))
end)

it("类型名不合规矩（长、中文、空格、不是字符串）、body 不是表时一律记「网页消息 其他」", function()
  local uc = hs.webview.usercontent.new("chat")
  uc:setCallback(function() T.fake.advance(400) end)
  local bad = {
    { body = { type = string.rep("a", 25) } },        -- 25 字节，超了
    { body = { type = "中文" } },
    { body = { type = "ready 夏目说的一整句台词" } },
    { body = { type = "a/b" } },
    { body = { type = 7 } },
    { body = { type = "" } },
    { body = { q = "查的词" } },
    { body = "一段文字" },
    {},
  }
  for i, m in ipairs(bad) do
    lines = {}
    uc.cb(m)
    local got = slowLines()
    eq(#got, 1, "第 " .. i .. " 条")
    eq(got[1].f.what, "网页消息 其他", "第 " .. i .. " 条")
  end
  lines = {}
  uc.cb(nil)
  eq(slowLines()[1].f.what, "网页消息 其他", "消息本身是 nil 也不出错")
  lines = {}
  uc.cb({ body = { type = string.rep("b", 24) } })
  eq(slowLines()[1].f.what, "网页消息 " .. string.rep("b", 24), "正好 24 字节还算")
  lines = {}
  uc.cb({ body = { type = "icon.batch_2:x-y" } })
  eq(slowLines()[1].f.what, "网页消息 icon.batch_2:x-y", "字母数字和 _ . : - 都认")
end)

it("回调里把 body.type 清掉了（启动器的 log 消息就这样）也按进来时的类型记", function()
  lines = {}
  local uc = hs.webview.usercontent.new("launcher")
  uc:setCallback(function(m) m.body.type = nil; T.fake.advance(400) end)
  uc.cb({ body = { type = "log", ev = "pick" } })
  eq(slowLines()[1].f.what, "网页消息 log")
end)

it("网页消息快的不记；setCallback(nil) 原样传", function()
  lines = {}
  local uc = hs.webview.usercontent.new("x")
  uc:setCallback(function() T.fake.advance(5) end)
  uc.cb({ body = { type = "key" } })
  eq(#slowLines(), 0)
  uc:setCallback(nil)
  eq(uc.cb, nil)
end)

T.section("套接字回调（#169）")

it("hs.socket 的 setCallback 包上了：回调里拨 400 毫秒记一行「套接字」", function()
  lines = {}
  local s = hs.socket.new()
  s:setCallback(function(data, tag) T.fake.advance(400); return data .. tostring(tag) end)
  eq(s.cb("x\n", 3), "x\n3", "参数、返回值原样")
  local got = slowLines()
  eq(#got, 1, "就一行")
  eq(got[1].f.what, "套接字")
  eq(keys(got[1].f), "by,ms,site,what")
  eq(got[1].f.ms, 400)
end)

it("hs.socket.new() 不带参数照样建得出来（不多传一个 nil）", function()
  local s = hs.socket.new()
  ok(s, "建出来了")
  eq(s.cb, nil)
end)

it("hs.socket.new(fn) 直接带的回调也包上", function()
  lines = {}
  local s = hs.socket.new(function() T.fake.advance(350) end)
  s.cb("y\n")
  eq(#slowLines("套接字"), 1)
end)

T.section("渲染器读回调按行分类（#169）")

-- 照 plugins/natsume/shell_spec.lua：假渲染器进程、套接字文件「在」、连套接字的 doEvery 手动跑
local every = {}
local wrappedEvery = hs.timer.doEvery
hs.timer.doEvery = function(sec, fn) local t = wrappedEvery(sec, fn); every[#every + 1] = t; return t end
local realAttr = hs.fs.attributes
hs.fs.attributes = function(p, what)
  if tostring(p):match("^/tmp/natsume%-render") then return what and "file" or { mode = "file" } end
  if tostring(p):match("natsume%-render$") then return "file" end
  return realAttr(p, what)
end
local N = require("plugins.natsume.native")
local function startNative(message, fail)
  every, sockets = {}, {}
  ok(N.start({ bin = "/假/natsume-render", message = message, fail = fail }))
  for _, t in ipairs(every) do if t.running then t.fn() end end
  local s = sockets[#sockets]
  ok(s and s.cb, "连上了渲染器套接字")
  s.cb('{"type":"status","interface":2}\n')
  return s
end

it("渲染器回一行 line、处理时卡了 400 毫秒：记一行「渲染器 line」（外面套接字那层另记一行）", function()
  local s = startNative(function(m) if m.type == "line" then T.fake.advance(400) end end)
  lines = {}
  s.cb('{"type":"pos","x":1}\n{"type":"line","text":"夏目说的话"}\n')
  local inner = slowLines("渲染器 line")
  eq(#inner, 1, "渲染器 line 一行")
  eq(inner[1].f.by, "natsume")
  eq(keys(inner[1].f), "by,ms,site,what")
  ok(inner[1].f.site:find("native.lua:", 1, true), tostring(inner[1].f.site))
  eq(inner[1].f.ms, 400)
  eq(#slowLines("渲染器 pos"), 0, "快的那行不记")
  eq(#slowLines("套接字"), 1, "整个读回调那层")
  eq(#slowLines(), 2)
  for _, l in ipairs(lines) do
    for _, v in pairs(l.f) do ok(not tostring(v):find("夏目说的话", 1, true), "日志不带台词") end
  end
  N.stop()
end)

it("渲染器的 type 不合规矩记「渲染器 其他」", function()
  local s = startNative(function() T.fake.advance(400) end)
  lines = {}
  s.cb('{"type":"一句很长的中文台词放在 type 里"}\n')
  eq(#slowLines("渲染器 其他"), 1)
  N.stop()
end)

it("渲染器报 error 之后同一批里后面的行不再交出去", function()
  local got, failed = {}, nil
  local s = startNative(function(m) got[#got + 1] = m.type end, function(why) failed = why end)
  s.cb('{"type":"bubble"}\n{"type":"error","why":"坏了"}\n{"type":"line"}\n')
  eq(table.concat(got, ","), "bubble")
  ok(failed and failed:find("坏了", 1, true), tostring(failed))
end)

T.section("S.time（#169）")

it("S.time 包住的函数慢时记一行、快时不记，参数和返回值原样", function()
  lines = {}
  local a, b = S.time("测试 快", function(x) T.fake.advance(10); return x, nil end, 5)
  eq(a, 5); eq(b, nil)
  eq(#slowLines(), 0)
  local c, d, e = S.time("测试 慢", function(x, y) T.fake.advance(420); return x + y, nil, "z" end, 1, 2)
  eq(c, 3); eq(d, nil); eq(e, "z")
  local got = slowLines()
  eq(#got, 1)
  eq(got[1].f.what, "测试 慢")
  eq(got[1].f.ms, 420)
  eq(keys(got[1].f), "by,ms,site,what")
  ok(got[1].f.site:find("slow_spec.lua", 1, true), tostring(got[1].f.site))
end)

it("S.time 包住的函数出错：照样抛出原来的错误值，也记时", function()
  lines = {}
  local boom = { tag = "原样" }
  local okRun, err = pcall(S.time, "测试 出错", function() T.fake.advance(350); error(boom) end)
  eq(okRun, false)
  eq(err, boom, "错误值原样")
  local got = slowLines("测试 出错")
  eq(#got, 1)
  eq(got[1].f.ms, 350)
  lines = {}
  local okFast, msg = pcall(S.time, "测试 快错", function() error("字符串错误", 0) end)
  eq(okFast, false); eq(msg, "字符串错误")
  eq(#slowLines(), 0, "快的出错不记")
end)

it("S.start 之前（没有写手）S.time 照样跑、不出错", function()
  local saved = package.loaded["core.slow"]
  package.loaded["core.slow"] = nil
  local S2 = require("core.slow")
  package.loaded["core.slow"] = saved
  local r = S2.time("测试 没写手", function() T.fake.advance(500); return "照跑" end)
  eq(r, "照跑")
end)

T.section("按类别汇总（#169）")

local function statLines()
  local o = {}
  for _, l in ipairs(lines) do if l.ev == "core.slow.stats" then o[#o + 1] = l end end
  return o
end

it("汇总计时器留了引用、10 分钟一跳，S.start 再调也不另建", function()
  local tm = S.statsTimer
  ok(tm, "S.statsTimer 拿着")
  eq(tm.sec, 600)
  eq(tm.every, true)
  eq(tm.fn, S.flush, "跳的是 S.flush")
  eq(tm.running, true, "建了就在跑")
  S.start(function(ev, f) lines[#lines + 1] = { ev = ev, f = f } end)
  eq(S.statsTimer, tm, "还是原来那个")
end)

it("汇总自己不被计时：flush 跳一次不进下一段的汇总（上游 doEvery 经过换过的 hs.timer.new）", function()
  S.flush()
  lines = {}
  local w = S.decorate(function() T.fake.advance(40) end, "natsume-roam", "doEvery", "roam.lua:9")
  w()
  S.statsTimer.fn()                                     -- 到点跳一次：这一段记一行
  eq(#statLines(), 1)
  lines = {}
  S.statsMin = 0                                        -- 再快的类别也列出来：flush 要是被包过，这里会多出一条
  S.flush()
  S.statsMin = 16
  eq(#statLines(), 0, "flush 自己没留下样本")
end)

it("插件的 doEvery 回调慢一次只记一类（不再同时算 doEvery 和 timer）", function()
  S.flush()
  lines = {}
  local tm = hs.timer.doEvery(1, function() T.fake.advance(400) end)
  ok(tm and tm.running, "doEvery 照样建出跑着的计时器")
  tm.fn()
  local got = slowLines()
  eq(#got, 1, "慢的只记一行")
  eq(got[1].f.what, "doEvery")
  S.statsMin = 0
  S.flush()
  S.statsMin = 16
  local cats = statLines()[1].f.cats
  eq(#cats, 1, "汇总里只有一类")
  eq(cats[1].what, "doEvery")
  eq(cats[1].n, 1)
end)

it("插件直接 hs.timer.new 的回调照样记成 timer", function()
  lines = {}
  local tm = hs.timer.new(1, function() T.fake.advance(400) end)
  tm.fn()
  eq(#slowLines("timer"), 1)
end)

it("一段时间里按 by + what 攒次数、P50、P95、最大值，记一行后清空；只有 by / what / n / p50 / p95 / max", function()
  S.flush()
  lines = {}
  local w = S.decorate(function(ms) T.fake.advance(ms) end, "natsume-roam", "doEvery", "roam.lua:9")
  for i = 100, 1, -1 do w(i) end                       -- 1..100 毫秒，倒着来，排序得自己排
  local quick = S.decorate(function() T.fake.advance(1) end, "launcher", "doAfter", "launcher.lua:1")
  for _ = 1, 10 do quick() end                          -- 最大 1 毫秒：不列，只算进 quiet
  S.time("渲染器 line", function() T.fake.advance(30) end)
  eq(#slowLines(), 0, "都没到 300 毫秒")
  S.flush()
  local got = statLines()
  eq(#got, 1, "一行")
  eq(keys(got[1].f), "cats,quiet,win")
  eq(got[1].f.win, 600)
  eq(got[1].f.quiet, 1)
  local cats = got[1].f.cats
  eq(#cats, 2)
  same(cats[1], { by = "?", what = "渲染器 line", n = 1, p50 = 30, p95 = 30, max = 30 })
  same(cats[2], { by = "natsume-roam", what = "doEvery", n = 100, p50 = 50, p95 = 95, max = 100 })
  for _, c in ipairs(cats) do eq(keys(c), "by,max,n,p50,p95,what") end
  lines = {}
  S.flush()
  eq(#statLines(), 0, "清空了；空的一段不记")
  for _ = 1, 10 do quick() end
  S.flush()
  eq(#statLines(), 0, "只有一帧以内的回调也不记")
end)

it("网页消息、慢回调也算进汇总；样本满了次数和最大值照样准", function()
  S.flush()
  lines = {}
  local uc = hs.webview.usercontent.new("launcher")
  uc:setCallback(function(m) T.fake.advance(m.body.ms) end)
  uc.cb({ body = { type = "ready", ms = 500 } })
  for _ = 1, 2499 do uc.cb({ body = { type = "key", ms = 20 } }) end
  uc.cb({ body = { type = "key", ms = 90 } })
  S.flush()
  local cats = statLines()[1].f.cats
  eq(#cats, 2)
  eq(cats[1].what, "网页消息 key")
  eq(cats[1].n, 2500, "次数准")
  eq(cats[1].max, 90, "最大值准")
  eq(cats[1].p50, 20)
  eq(cats[2].what, "网页消息 ready")
  eq(cats[2].max, 500)
end)

T.done()
