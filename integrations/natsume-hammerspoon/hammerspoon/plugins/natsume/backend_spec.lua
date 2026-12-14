-- 角色后端接口（PRO-718，character-backend-interface.md、backend.lua）：
--   1. 方法清单：native.lua 齐全；缺方法的实现过不了 B.check / B.use；
--   2. 假后端（不碰 hs.task、hs.socket）能接上接口：真的 natsume.lua 经 useBackend 换上它，装包、发命令、摆窗、收事件、报故障都走接口；
--   3. stay.lua 的 windowId 也是经接口取的。
-- 证明以后可以多写一种实现、夏目其余部分不动。注意：这份会改全局 hs.*，只能在系统 lua + 假 hs 里跑（test/run.sh）。
local T = dofile((debug.getinfo(1, "S").source:match("^@(.*/)") or "./") .. "../../test/framework.lua")
local it, eq, ok = T.it, T.eq, T.ok

local BK = require("plugins.natsume.backend")
local NATIVE = require("plugins.natsume.native")

-- ---------------------------------------------------------------- 假后端：只记下夏目经接口给它的东西
local function newFake()
  local b = { opts = nil, calls = {}, windows = {}, shows = 0, hides = 0, stops = 0, pointer = {}, id = nil, up = false, isReady = false }
  function b.start(o) b.opts = o; b.up = true; return true end
  function b.stop() b.stops = b.stops + 1; b.up = false end
  function b.running() return b.up end
  function b.ready() return b.isReady end
  function b.call(fn, arg) b.calls[#b.calls + 1] = { fn = fn, arg = arg } end
  function b.window(frame) b.windows[#b.windows + 1] = frame end
  function b.show() b.shows = b.shows + 1 end
  function b.hide() b.hides = b.hides + 1 end
  function b.moved() end
  function b.watchPointer(on) b.pointer[#b.pointer + 1] = on end
  function b.dragWindows(reply) b.reply = reply end
  function b.windowId() return b.id end
  return b
end
local function callsOf(b, fn) local o = {}; for _, c in ipairs(b.calls) do if c.fn == fn then o[#o + 1] = c.arg end end; return o end

T.section("接口清单")

it("native.lua 实现了接口里的每个方法", function()
  local good, missing = BK.check(NATIVE)
  ok(good, "native.lua 缺：" .. table.concat(missing or {}, "、"))
  eq(BK.get(), NATIVE, "默认的后端就是 native.lua 那张表本身（用例直接改它上面的函数）")
end)

it("假后端过得了检查；缺方法的过不了，说得出缺哪几个", function()
  ok(BK.check(newFake()))
  local half = newFake()
  half.windowId, half.dragWindows = nil, nil
  local good, missing = BK.check(half)
  eq(good, false)
  eq(table.concat(missing, "、"), "dragWindows、windowId")
  local good2 = BK.check(nil)
  eq(good2, false)
end)

it("use 缺方法的实现：报错、不换；传 nil 回到 native.lua", function()
  local half = newFake()
  half.stop = nil
  local okUse, err = pcall(BK.use, half)
  eq(okUse, false)
  T.has(tostring(err), "stop", "报错里写出缺的方法")
  eq(BK.get(), NATIVE, "报错后还是原来的")
  local fake = newFake()
  eq(BK.use(fake), fake)
  eq(BK.get(), fake)
  eq(BK.use(nil), NATIVE)
  eq(BK.get(), NATIVE)
end)

it("接口的事件名清单没有重复", function()
  local seen = {}
  for _, e in ipairs(BK.events) do ok(not seen[e], "重复：" .. e); seen[e] = true end
  ok(seen.ready and seen.state and seen.engine and seen.bubble and seen.tap)
end)

-- ---------------------------------------------------------------- 真的 natsume.lua 接假后端
local function stub() local o = {}; return setmetatable(o, { __index = function() return function() return o end end }) end
local SCR = { getUUID = function() return "S1" end, frame = function() return { x = 0, y = 34, w = 1512, h = 948 } end, name = function() return "屏" end }
hs.canvas = { windowLevels = { desktopIcon = 2, floating = 3, overlay = 102, popUpMenu = 101 }, new = function() return stub() end }
hs.screen = { find = function() return SCR end, primaryScreen = function() return SCR end, allScreens = function() return { SCR } end,
  watcher = { new = function() return stub() end } }
hs.distributednotifications = { new = function() return stub() end }
hs.host = { interfaceStyle = function() return "Dark" end, idleTime = function() return 5 end }
hs.mouse = { absolutePosition = function() return { x = 0, y = 0 } end, getCurrentScreen = function() return SCR end }
hs.window = { focusedWindow = function() return nil end, list = function() return {} end, get = function() return nil end }
hs.geometry = { rect = function(x, y, w, h) return { x = x, y = y, w = w, h = h } end }
hs.eventtap.doubleClickInterval = function() return 0.4 end
hs.caffeinate.sessionProperties = function() return {} end
hs.webview = { usercontent = { new = function() return { setCallback = function() end } end }, new = function() return stub() end }
local notes = {}
hs.notify = { new = function(t) notes[#notes + 1] = t; return { send = function(self) self.sent = true; return self end } end }
hs.alert = { show = function() end }

-- 渲染器那一头的东西（进程、套接字）一碰就记下来：夏目不该绕过接口去碰它们
local sockets = 0
hs.socket = { new = function() sockets = sockets + 1; return stub() end }

local N = require("plugins.natsume.natsume")
local desk = { quiet = function() return false end, studying = function() return false end, gaming = function() return false end, test = { flags = {} } }
local ctx = { on = function() end, emit = function() end, use = function(s) if s == "desktop" then return desk end end }

local fake
local function boot()
  N.stop()
  N.shellOff, N.renderError = nil, nil
  sockets = 0
  fake = newFake()
  N.useBackend(fake)
  N.start({ assetsRoot = T.tmp, nativeBin = "/x/natsume-render", idle = { 77, 77 }, daily = true }, ctx)
end
local function bootReady()
  boot()
  fake.opts.message({ type = "ready", box = { w = 118, h = 141 }, gap = 8 })
  fake.opts.message({ type = "engine", state = "ready", ["interface"] = 2, ["capabilities"] = { ["actions"] = { "点头" }, ["poses"] = { "候命" }, ["walk"] = { "right", "left" } } })
  fake.opts.message({ type = "state", ["state"] = "wait", ["target"] = "wait", ["stage"] = "稳态", ["sessionTurn"] = 1 })
  fake.calls, fake.windows = {}, {}
end
local function backToNative()
  N.stop()
  N.shellOff, N.renderError = nil, nil
  N.useBackend(nil)
end

T.section("natsume.lua 接假后端")

it("useBackend 换上：natsume.native 指向它；缺方法的换不上", function()
  local half = newFake()
  half.show = nil
  local okUse = pcall(N.useBackend, half)
  eq(okUse, false)
  eq(N.native, NATIVE, "没换成")
  local f = newFake()
  eq(N.useBackend(f), f)
  eq(N.native, f)
  backToNative()
  eq(N.native, NATIVE, "传 nil 回到 native.lua")
end)

it("start：把包、启用名单、反馈表交给后端的 start；不起渲染器进程、不开套接字", function()
  boot()
  ok(fake.up, "后端被起了")
  local o = fake.opts
  eq(o.pack, T.tmp .. "/" .. N.config.modulePack, "包路径")
  ok(type(o.enabled) == "table" and type(o.enabled["actions"]) == "table" and type(o.enabled["poses"]) == "table" and type(o.enabled["interactions"]) == "table", "启用名单三类都在")
  eq(type(o.feedback), "string", "反馈表是原文")
  eq(type(o.message), "function"); eq(type(o.fail), "function")
  T.has(o.shellConfig, "shell.json", "外壳配置路径照旧传（渲染器专用，别的实现可以不用）")
  eq(sockets, 0, "没碰套接字")
  for _, t in ipairs(T.fake.tasks) do ok(not tostring(t.path):find("natsume-render", 1, true), "没起渲染器进程") end
  backToNative()
end)

it("收事件：ready、engine、state 经 message 进来，状态变成就绪", function()
  boot()
  eq(N.renderStatus(), "starting")
  fake.opts.message({ type = "ready", box = { w = 118, h = 141 }, gap = 8 })
  fake.opts.message({ type = "engine", state = "ready", ["interface"] = 2, ["capabilities"] = { ["actions"] = { "点头" }, ["poses"] = { "候命" }, ["walk"] = { "right", "left" } } })
  fake.opts.message({ type = "state", ["state"] = "wait", ["target"] = "wait", ["stage"] = "稳态", ["sessionTurn"] = 1 })
  eq(N.renderStatus(), "ready")
  eq(N.state()["state"], "wait")
  backToNative()
end)

it("发命令：经 call 到后端，名字和参数原样；没就绪时不发", function()
  boot()
  N.walkNow({ dir = "right" })
  eq(#callsOf(fake, "walk"), 0, "外壳没报 ready 之前不发命令")
  fake.opts.message({ type = "ready", box = { w = 118, h = 141 }, gap = 8 })
  N.walkNow({ dir = "right" })
  local w = callsOf(fake, "walk")
  eq(#w, 1); eq(w[1].dir, "right")
  backToNative()
end)

it("摆窗、显示、收起：窗代理经接口的 window / show / hide，窗口框里没有协议的 type 字段", function()
  bootReady()
  local wv = N.webview()
  wv:frame({ x = 10, y = 20, w = 300, h = 400 })
  local last = fake.windows[#fake.windows]
  ok(last, "后端收到 window")
  eq(last.x, 10); eq(last.y, 20); eq(last.w, 300); eq(last.h, 400)
  eq(last.type, nil, "接口收的是框，type 由实现自己补")
  ok(last.level ~= nil, "带层级")
  local shows, hides = fake.shows, fake.hides
  wv:hide(); eq(fake.hides, hides + 1)
  wv:show(); eq(fake.shows, shows + 1)
  backToNative()
end)

it("她在哪个桌面：stay.lua 经接口取后端的窗口号；后端读不到就是 nil", function()
  local D = require("plugins.natsume.stay")
  local realSpaces = hs.spaces
  hs.spaces = { windowSpaces = function(id) if id == 777 then return { 5 } end return {} end }
  bootReady()
  fake.id = 777
  eq(D.herSpace(), 5)
  fake.id = nil
  eq(D.herSpace(), nil)
  hs.spaces = realSpaces
  backToNative()
end)

it("后端报故障：经 fail 走通知，她不显示；夏目让后端 stop", function()
  boot()
  fake.opts.fail("后端出事了", "尾部日志")
  for _, t in ipairs(T.fake.timers) do if t.running and t.sec == 0 then t.running = false; t.fn() end end
  eq(N.renderStatus(), "failed")
  eq(N.renderError, "后端出事了")
  ok(fake.stops >= 1, "夏目让后端停了")
  ok(#notes >= 1 and tostring(notes[#notes].informativeText):find("渲染器没起来", 1, true), "发了通知")
  backToNative()
end)

it("start 同步失败（nil, 原因）：夏目报「起不来」，不往下走", function()
  N.stop()
  N.shellOff, N.renderError = nil, nil
  local f = newFake()
  f.start = function(o) f.opts = o; return nil, "没有后端" end
  N.useBackend(f)
  N.start({ assetsRoot = T.tmp, nativeBin = "/x/natsume-render", idle = { 77, 77 } }, ctx)
  eq(N.renderStatus(), "failed")
  eq(N.renderError, "没有后端")
  backToNative()
end)

it("stop：夏目停的时候后端也被停", function()
  boot()
  local before = fake.stops
  N.stop()
  ok(fake.stops > before)
  backToNative()
end)

-- ---------------------------------------------------------------- 真的 native.lua（假套接字）：接口里「查窗口」「光标回传」「出错只报一次」的行为
-- 同 shell_spec.lua 的假渲染器：假 hs.task、假 hs.socket 记下写给渲染器的每一行
T.section("native.lua 实现接口的几处时序")

local function nativeRig()
  local rig = { sent = {}, every = {}, sock = nil }
  local realSocket, realEvery, realAttr = hs.socket, hs.timer.doEvery, hs.fs.attributes
  hs.socket = { new = function()
    local s = {}
    function s:setCallback(fn) self.cb = fn; return self end
    function s:connect(_, fn) fn(); return self end
    function s:read() return self end
    function s:write(line)
      for l in line:gmatch("[^\n]+") do
        local okD, t = pcall(hs.json.decode, l)     -- 假 hs 的 JSON 解不了的行只留原文和 type（同 shell_spec.lua）
        rig.sent[#rig.sent + 1] = okD and t or { type = l:match('"type":"([^"]+)"'), raw = l }
      end
      return self
    end
    function s:disconnect() return self end
    rig.sock = s
    return s
  end }
  hs.timer.doEvery = function(sec, fn) local t = realEvery(sec, fn); rig.every[#rig.every + 1] = t; return t end
  hs.fs.attributes = function(p, what)
    if tostring(p):find("natsume-render", 1, true) then return what and "file" or { mode = "file" } end
    return realAttr(p, what)
  end
  function rig.connect() for _, t in ipairs(rig.every) do if t.running then t.fn() end end end
  function rig.feed(t) rig.sock.cb(hs.json.encode(t) .. "\n") end
  function rig.restore() hs.socket, hs.timer.doEvery, hs.fs.attributes = realSocket, realEvery, realAttr end
  function rig.start(o)
    o = o or {}
    return NATIVE.start({ bin = "/x/natsume-render", pack = "/x/包.json", shellConfig = "/x/shell.json",
      enabled = { ["actions"] = {}, ["poses"] = {}, ["interactions"] = {} }, feedback = "null",
      message = o.message or function() end, fail = o.fail or function() end })
  end
  return rig
end

it("native：watchPointer 的入参原样发给渲染器；dragWindows 连上才问，答案按请求号对上，旧请求的答案不收", function()
  local rig = nativeRig()
  ok(rig.start())
  local got = {}
  NATIVE.dragWindows(function(rows) got[#got + 1] = { who = "没连上的", rows = rows } end)
  eq(#rig.sent, 0, "没连上不问")
  rig.connect()
  rig.feed({ type = "status", interface = 2 })
  for _, m in ipairs(rig.sent) do ok(m.type ~= "dragWindows", "连上以后也不补发没连上时的那次查询（不排队）") end
  rig.sent = {}
  NATIVE.watchPointer(true); NATIVE.watchPointer(false)
  eq(rig.sent[1].type, "watchPointer"); eq(rig.sent[1].on, true)
  eq(rig.sent[2].type, "watchPointer"); eq(rig.sent[2].on, false)
  rig.sent = {}
  NATIVE.dragWindows(function(rows) got[#got + 1] = { who = "第一次", rows = rows } end)
  NATIVE.dragWindows(function(rows) got[#got + 1] = { who = "第二次", rows = rows } end)
  eq(#rig.sent, 2)
  eq(rig.sent[1].type, "dragWindows"); eq(rig.sent[2].type, "dragWindows")
  ok(rig.sent[2].request ~= rig.sent[1].request, "请求号不同")
  rig.feed({ type = "dragWindows", request = rig.sent[1].request, rows = { { id = 1 } } })
  eq(#got, 0, "旧请求的答案不收")
  rig.feed({ type = "dragWindows", request = rig.sent[2].request, rows = { { id = 2 } } })
  eq(#got, 1); eq(got[1].who, "第二次"); eq(got[1].rows[1].id, 2)
  rig.feed({ type = "dragWindows", request = rig.sent[2].request, rows = { { id = 3 } } })
  eq(#got, 1, "同一个答案不重复交")
  NATIVE.stop()
  rig.restore()
end)

it("native：异步报错（error）只调一次 fail，随后进程退出的回调不再报；停了以后 running() 为 false", function()
  local rig = nativeRig()
  local fails = {}
  ok(rig.start({ fail = function(why) fails[#fails + 1] = why end }))
  rig.connect()
  local task = T.fake.tasks[#T.fake.tasks]
  rig.feed({ type = "error", why = "坏了" })
  eq(#fails, 1); eq(fails[1], "渲染器报错：坏了")
  eq(NATIVE.running(), false)
  task.cb(1, "", "")
  eq(#fails, 1, "进程随后退出：不再报第二次")
  rig.restore()
end)

it("native：夏目自己 stop 引起的退出不算故障，不调 fail", function()
  local rig = nativeRig()
  local fails = {}
  ok(rig.start({ fail = function(why) fails[#fails + 1] = why end }))
  rig.connect()
  local task = T.fake.tasks[#T.fake.tasks]
  NATIVE.stop()
  task.cb(0, "", "")
  eq(#fails, 0)
  rig.restore()
end)

it("换回 native.lua 以后，别的用例照旧用得着它", function()
  eq(N.native, NATIVE)
  eq(BK.get(), NATIVE)
end)

T.done()
