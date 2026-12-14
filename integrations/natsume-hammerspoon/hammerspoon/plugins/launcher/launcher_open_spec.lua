-- 启动器确认打开应用（#169 PR-3）：已经在跑的照旧同步激活；没在跑的（冷启动）不在主线程上等，交给 /usr/bin/open -b 跑，
-- 跑完退出码是 0 才说「打开了」，不是 0 说打不开；前台观察在派发之前就登记好；同一个应用被后来那次确认顶掉的、
-- 启动器停了以后才到的旧回执都丢掉。网页、窗口、应用都是假的，open 只看假 hs.task 收到了什么，测试自己喂退出码。
local T = dofile((debug.getinfo(1, "S").source:match("^@(.*/)") or "./") .. "../../test/framework.lua")
local it, eq, ok = T.it, T.eq, T.ok

local cap = { order = {} }
local function stub()
  return setmetatable({}, { __index = function(t) return function() return t end end })
end
hs.hotkey = {
  new = function()
    local h = stub()
    function h:enable() return self end
    return h
  end,
  getHotkeys = function() return {} end,
}
hs.webview = {
  usercontent = { new = function()
    local u = stub()
    function u:setCallback(fn) cap.onMessage = fn; return self end
    return u
  end },
  new = function() return stub() end,
}
hs.eventtap.new = function() return stub() end
hs.eventtap.event.types.leftMouseDown, hs.eventtap.event.types.rightMouseDown = 1, 3
hs.timer.delayed = { new = function() return stub() end }
hs.canvas = { windowLevels = { modalPanel = 8 } }
hs.mouse = { getCurrentScreen = function() return { fullFrame = function() return { x = 0, y = 0, w = 1440, h = 900 } end } end }
hs.keycodes = { currentSourceID = function() return "com.apple.keylayout.ABC" end, currentMethod = function() return nil end }
hs.host.interfaceStyle = function() return nil end
hs.window = { focusedWindow = function() return nil end }
hs.application.runningApplications = function() return {} end

-- 哪些 bundle 在跑；同步激活只许给在跑的用（冷应用调了就算错，记下来）
local runningBids = {}
local sync = { calls = 0, cold = 0 }
local function fakeApp(bid)
  return { bundleID = function() return bid end, name = function() return bid end, path = function() return nil end,
    pid = function() return 1 end, kind = function() return 1 end, activate = function() end }
end
hs.application.applicationsForBundleID = function(bid) return runningBids[bid] and { fakeApp(bid) } or {} end
hs.application.launchOrFocusByBundleID = function(bid)
  sync.calls = sync.calls + 1
  if not runningBids[bid] then sync.cold = sync.cold + 1 end
  cap.order[#cap.order + 1] = "dispatch"
  return true
end
-- 前台观察：登记（start）记一笔，好和派发比先后
hs.application.watcher.new = function(fn)
  local w = stub()
  function w:start() cap.order[#cap.order + 1] = "watch"; self.running = true; return self end
  function w:stop() self.running = false; return self end
  return w
end
hs.application.watcher.activated = 5
-- hs.task：start 记一笔派发
local taskNew = hs.task.new
hs.task.new = function(...)
  local t = taskNew(...)
  local start = t.start
  function t:start() cap.order[#cap.order + 1] = "dispatch"; return start(self) end
  return t
end

local emits = {}
local ctx = { provide = function() end, use = function() return nil end, on = function() end,
  emit = function(ev, arg, id) emits[#emits + 1] = { ev = ev, arg = arg, id = id } end }

local M = require("plugins.launcher.launcher")
M.config.appDirs = { T.tmp }
M.config.extraApps = {}
M.config.panes = {}
M.config.logDetail = true                -- 前台观察只在详细日志开着时登记
local function boot()
  M.start({}, ctx)
  T.fake.fire()                          -- 拼页（下一拍）
  cap.onMessage({ body = { type = "ready" } })
end
boot()

local function page(msg) cap.onMessage({ body = msg }) end
local function reopen()
  if M.visible() then M.hide(false, "测试") end
  T.fake.fire()
  M.show()
  ok(M.visible(), "呼出来了")
  return M.seq()
end
local function opens()
  local o = {}
  for _, t in ipairs(T.fake.tasks) do if t.path == "/usr/bin/open" then o[#o + 1] = t end end
  return o
end
local function said(ev)
  local o = {}
  for _, e in ipairs(emits) do if e.ev == "launcher." .. ev then o[#o + 1] = e.arg end end
  return o
end
-- 带着的「第几次呼出」（emit 的最后一个参数，#171 第 3 组）
local function ids(ev)
  local o = {}
  for _, e in ipairs(emits) do if e.ev == "launcher." .. ev then o[#o + 1] = e.id == nil and "nil" or e.id end end
  return o
end
local function reset()
  emits, cap.order = {}, {}
  sync.calls, sync.cold = 0, 0
end
local function confirm(name, bid)
  local gen = reopen()
  reset()
  page({ type = "open", path = "/Applications/" .. name .. ".app", bundleID = bid, gen = gen })
end
local function before(a, b)
  local ia, ib
  for i, x in ipairs(cap.order) do
    if x == a and not ia then ia = i end
    if x == b and not ib then ib = i end
  end
  return ia ~= nil and ib ~= nil and ia < ib
end

T.section("冷启动：交给 open -b，不在主线程上等")

it("没在跑的应用：不调同步激活，起 /usr/bin/open -b；open 跑完退出码 0 才说打开了", function()
  confirm("Cold1", "x.cold1")
  eq(sync.cold, 0, "冷应用不该调 launchOrFocusByBundleID")
  local o = opens()
  eq(#o, 1, "起了一个 open")
  eq(o[1] and table.concat(o[1].args or {}, " "), "-b x.cold1", "按 bundle ID 开")
  ok(o[1] and o[1].running, "open 已经起了（task 留着引用）")
  eq(#said("done"), 0, "open 还没跑完，不先说打开了")
  ok(not M.visible(), "面板先收起，马上能呼出下一轮")
  o[1].cb(0, "", "")
  eq(#said("done"), 1, "退出码 0：说打开了")
  eq(#said("fail"), 0)
end)

it("前台观察在派发之前登记（冷、热都是）", function()
  confirm("Cold2", "x.cold2")
  ok(before("watch", "dispatch"), "冷：先登记前台观察再派发，实际 " .. table.concat(cap.order, ","))
  local o = opens()
  if o[1] then o[1].cb(0, "", "") end
  runningBids["x.hot2"] = true
  confirm("Hot2", "x.hot2")
  ok(before("watch", "dispatch"), "热：先登记前台观察再激活，实际 " .. table.concat(cap.order, ","))
end)

it("open -b 退出码不是 0：再按路径开一次，还不行就说打不开，不说打开了", function()
  confirm("Bad", "x.bad")
  local o = opens()
  ok(o[1], "起了 open -b")
  if o[1] then o[1].cb(1, "", "LSOpen 失败") end
  local o2 = opens()
  eq(#o2, 2, "退回按路径开")
  eq(o2[2] and table.concat(o2[2].args or {}, " "), "/Applications/Bad.app")
  eq(#said("done"), 0, "还没成，不说打开了")
  if o2[2] then o2[2].cb(1, "", "打不开") end
  eq(#said("done"), 0, "失败不说打开了")
  eq(#said("fail"), 1, "说打不开")
  -- 前台观察跟着撤掉：10 秒的超时不再记一行
  local log0 = #(T.read(M.trace.path) or "")
  T.fake.fire()
  local log = (T.read(M.trace.path) or ""):sub(log0 + 1)
  ok(not log:find('"timeout":true', 1, true), "失败以后前台观察撤了，不记超时")
end)

it("open -b 退出码不是 0，按路径开成了：说打开了", function()
  confirm("Moved", "x.moved")
  local o = opens()
  if o[1] then o[1].cb(1, "", "LSOpen 失败") end
  local o2 = opens()
  if o2[2] then o2[2].cb(0, "", "") end
  eq(#said("done"), 1)
  eq(#said("fail"), 0)
end)

T.section("热：已经在跑的照旧同步激活")

it("在跑的应用：同步激活一次、马上说打开了，不起 open", function()
  runningBids["x.hot"] = true
  confirm("Hot", "x.hot")
  eq(sync.calls, 1)
  eq(#opens(), 0)
  eq(#said("done"), 1)
end)

T.section("重复确认、旧回执、插件停了")

it("同一个冷应用还在开着又确认一次（语音连说两遍）：两个 open 都跑完也只说一次打开了", function()
  reset()
  M.actions.openApp("/Applications/Dup.app", "x.dup", "语音")
  M.actions.openApp("/Applications/Dup.app", "x.dup", "语音")
  eq(sync.cold, 0, "冷应用不调同步激活")
  local o = opens()
  eq(#o, 2, "两次都交给 open（open 对正在开的应用只是再叫一次）")
  for _, t in ipairs(o) do t.cb(0, "", "") end
  eq(#said("done"), 1, "只认后一次的结果，只说一次")
end)

it("旧回执：同一个应用后来又确认了一次，先前那次迟到的失败丢掉（不说、不再按路径重试），只认后一次的", function()
  reset()
  M.actions.openApp("/Applications/Slow.app", "x.slow", "语音")
  local gen = reopen()
  page({ type = "open", path = "/Applications/Slow.app", bundleID = "x.slow", gen = gen })
  local o = opens()
  eq(#o, 2)
  if o[1] then o[1].cb(1, "", "迟到的失败") end
  eq(#said("fail"), 0, "旧的那次迟到的失败不说")
  eq(#opens(), 2, "旧的那次也不再按路径重试")
  if o[2] then o[2].cb(0, "", "") end
  eq(#said("done"), 1, "这一次的成功照说")
end)

it("冷启动的 open 还没回，应用已经起来了又确认一次（走同步激活）：先前那次的回执作废，只说一次", function()
  reset()
  M.actions.openApp("/Applications/Warm.app", "x.warm", "语音")
  local o = opens()
  eq(#o, 1)
  runningBids["x.warm"] = true            -- 进程已经有了，第二次确认走热路径
  M.actions.openApp("/Applications/Warm.app", "x.warm", "语音")
  eq(#said("done"), 1, "第二次同步激活成功，马上说了")
  if o[1] then o[1].cb(0, "", "") end
  eq(#said("done"), 1, "先前那次 open 迟到的成功不再说第二遍")
end)

-- Mac Studio 实测第 3 项（#169 issuecomment-7249447813）：计算器启动快，第一次 open -b 45 ms 就回来、已经说过；
-- 449 ms 后第二次确认时应用已在跑，走同步激活，又说一次。同一个应用 1.5 秒内再成功只记日志、不再说
it("冷 open 很快回来、已经说过，1 秒内同一应用再确认走同步激活：只说一次打开了；过了 1.5 秒再开照说", function()
  reset()
  M.actions.openApp("/Applications/Calc.app", "x.calc", "语音")
  local o = opens()
  eq(#o, 1)
  if o[1] then o[1].cb(0, "", "") end
  eq(#said("done"), 1, "冷启动成功：说了")
  runningBids["x.calc"] = true
  T.fake.advance(450)
  M.actions.openApp("/Applications/Calc.app", "x.calc", "语音")
  eq(#said("done"), 1, "449 ms 后又确认同一个：不再说第二遍")
  eq(#said("acted"), 1, "但告诉夏目做成了（launcher.acted），免得她当成取消")
  T.fake.advance(1600)
  M.actions.openApp("/Applications/Calc.app", "x.calc", "语音")
  eq(#said("done"), 2, "过了 1.5 秒再开：照说")
  runningBids["x.calc"] = nil
end)

it("1 秒内先后打开两个不同的应用：各说各的", function()
  reset()
  runningBids["x.a"], runningBids["x.b"] = true, true
  M.actions.openApp("/Applications/A.app", "x.a", "语音")
  M.actions.openApp("/Applications/B.app", "x.b", "语音")
  eq(#said("done"), 2)
  runningBids["x.a"], runningBids["x.b"] = nil, nil
end)

it("取消：open 还没跑完启动器就停了（单独重载），回执丢掉", function()
  reset()
  M.actions.openApp("/Applications/Gone.app", "x.gone", "语音")
  local o = opens()
  eq(#o, 1)
  M.stop()
  if o[1] then o[1].cb(0, "", "") end
  eq(#said("done"), 0, "停了以后到的回执不说")
  boot()
end)

T.section("事件带第几次呼出（#171 第 3 组：夏目只认这一轮的回执）")

it("show / hide 带这次呼出的编号", function()
  reset()
  local gen = reopen()
  M.hide(false, "测试")
  eq(ids("show")[1], gen, "show 带编号")
  eq(said("hide")[1], gen, "hide 带编号（hide 没有别的参数，编号就是第一个）")
end)

it("冷应用的回执在下一轮呼出之后才到：带的是确认那一轮的编号，不是新一轮的", function()
  confirm("Late", "x.late")
  local first = M.seq()
  local o = opens()
  local second = reopen()
  ok(second ~= first)
  if o[1] then o[1].cb(0, "", "") end
  eq(#said("done"), 1)
  eq(ids("done")[1], first, "回执带确认那一轮的编号")
  M.hide(false, "测试")
end)

it("热应用、同一应用刚说过（acted）、打不开（fail）都带这一轮的编号", function()
  runningBids["x.h3"] = true
  confirm("H3", "x.h3")
  local gen = M.seq()
  eq(ids("done")[1], gen, "热：done 带编号")
  confirm("H3", "x.h3")
  local gen2 = M.seq()
  eq(ids("acted")[1], gen2, "acted 带编号")
  runningBids["x.h3"] = nil
  T.fake.advance(1600)
  confirm("Bad3", "x.bad3")
  local gen3 = M.seq()
  local o = opens()
  if o[1] then o[1].cb(1, "", "x") end
  o = opens()
  if o[2] then o[2].cb(1, "", "x") end
  eq(ids("fail")[1], gen3, "fail 带编号")
end)

it("复制、打开文件、打开网址、去搜的回执带这一轮的编号", function()
  hs.pasteboard = hs.pasteboard or { setContents = function() return true end }
  hs.urlevent = hs.urlevent or { openURL = function() end }
  hs.http = hs.http or { encodeForQuery = function(q) return q end }
  for _, msg in ipairs({ { type = "copy", text = "x" }, { type = "openPath", path = "/tmp/x" }, { type = "openURL", url = "https://example.com" }, { type = "search", q = "x" } }) do
    local gen = reopen()
    reset()
    local before = #opens()
    msg.gen = gen
    page(msg)
    local o = opens()
    for i = before + 1, #o do o[i].cb(0, "", "") end
    eq(ids("done")[1], gen, msg.type .. " 的 done 带编号")
  end
end)

it("语音命令屏里选中冷应用（「执行」「第几个」：启动器开着时页面发 open）：回执带这一轮的编号，话照样发出去（夏目迟到也照说）", function()
  if M.visible() then M.hide(false, "测试") end
  T.fake.fire()
  M.show({ voice = { state = "ack" } })
  local gen = M.seq()
  reset()
  page({ type = "open", path = "/Applications/VCold.app", bundleID = "x.vcold", gen = gen, src = "语音" })
  local o = opens()
  eq(#o, 1, "冷应用走 open -b")
  if o[1] then o[1].cb(0, "", "") end
  eq(said("done")[1], "打开 VCold 了。", "那句话照发")
  eq(ids("done")[1], gen, "带编号：夏目那边只丢动作，不丢这句")
end)

it("启动器收着时语音打开应用（M.actions.openApp）：回执不带编号（不是哪一轮呼出的），夏目照旧说", function()
  if M.visible() then M.hide(false, "测试") end
  runningBids["x.v"] = true
  reset()
  M.actions.openApp("/Applications/V.app", "x.v", "语音")
  eq(#said("done"), 1)
  eq(ids("done")[1], "nil", "收着时没有这一轮")
  runningBids["x.v"] = nil
end)

T.done()
