-- 启动器的性能采集（#222）：每次真的亮出来记一个「启动器 呼出」样本（毫秒）；没亮（已经开着、网页没好）不记。
-- 卡顿检测那个 0.1 秒的计时器每跳记一个「启动器 主线程延迟」（比 100 毫秒多出来的部分），超过 slowMs 的另数一次「启动器 卡顿」。
-- 只有数字：前台应用名、搜索词不进性能段。
local T = dofile((debug.getinfo(1, "S").source:match("^@(.*/)") or "./") .. "../../test/framework.lua")
local it, eq, ok = T.it, T.eq, T.ok

local PY = require("plugins.launcher.pinyin")
PY.dir = T.tmp .. "/启动器"
PY.file = PY.dir .. "/拼音.json"

local cap = {}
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
  new = function()
    local w = stub()
    function w:evaluateJavaScript() return self end
    function w:show() T.fake.advance(cap.showCost or 0); return self end   -- 亮出来花多久
    return w
  end,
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
-- 前台应用带着能认出来的名字：性能段里不能出现
hs.application.frontmostApplication = function()
  return { name = function() return "秘密应用" end, bundleID = function() return "com.secret.Example" end, pid = function() return 4242 end,
    path = function() return "/Applications/秘密应用.app" end }
end
-- 卡顿检测的 0.1 秒计时器：抓下来自己跳
local every = {}
local doEvery = hs.timer.doEvery
hs.timer.doEvery = function(sec, fn)
  local t = doEvery(sec, fn)
  every[#every + 1] = t
  return t
end

local APPDIR = T.tmp .. "/应用"
os.execute("mkdir -p '" .. APPDIR .. "'")
local iconReads = 0
hs.image = { iconForFile = function()
  iconReads = iconReads + 1
  error("启动器不应读取图标")
end }

local M = require("plugins.launcher.launcher")
M.config.appDirs = { APPDIR }
M.config.extraApps = {}
M.config.panes = { { "Fixture", "", "test.fixture" } }
M.config.logDetail = true
M.start()
T.fake.fire()
cap.onMessage({ body = { type = "ready" } })
for _ = 1, 20 do if #T.fake.timers == 0 then break end T.fake.fire() end

local okP, P = pcall(require, "core.perf")
local function seg(body)
  if not okP then error("没有 core.perf") end
  P.file = T.tmp .. "/perf/perf.jsonl"
  P.flush()
  body()
  return P.flush()
end

T.section("launcher.show")

it("真的亮出来记一个「启动器 呼出」样本（毫秒）；已经开着再呼出不记", function()
  eq(iconReads, 0, "ready 期间读图标次数")
  cap.showCost = 37
  local s = seg(function()
    M.show({ query = "我的秘密搜索词" })
    M.show()                                            -- 已经开着：跳过，不记
  end)
  ok(s, "写了一段")
  eq(s.hist["launcher.show"].n, 1)
  ok(s.hist["launcher.show"].max >= 37, "亮出来那下算进去：" .. tostring(s.hist["launcher.show"].max))
  local text = T.read(P.file) or ""
  ok(#text > 0, "读到了性能段文件（读不到时下面的「不带」会空过）")
  for _, w in ipairs({ "秘密", "com.secret", "4242", "我的秘密搜索词" }) do ok(not text:find(w, 1, true), "不带 " .. w) end
  M.hide(false, "测试")
  T.fake.fire()
  cap.showCost = 0
end)

T.section("启动器 主线程延迟、卡顿")

it("卡顿检测每跳记「比 100 毫秒多出来的」；超过 slowMs（300）的另数一次「启动器 卡顿」", function()
  eq(T.fake.tickEvery(every, 0.1, 10), 0, "只开详细日志时没有诊断心跳")
  M.diagnoseLag(true)
  M.diagnoseLag(true)
  local tick
  for _, t in ipairs(every) do if t.sec == 0.1 and t.running then eq(tick, nil, "只有一个心跳"); tick = t end end
  ok(tick, "卡顿检测的计时器在跑")
  tick.fn()                                            -- 先跳一下，对齐「上一跳」
  local s = seg(function()
    T.fake.advance(100); tick.fn()                     -- 准点：多出 0
    T.fake.advance(105); tick.fn()                     -- 多出 5
    T.fake.advance(600); tick.fn()                     -- 多出 500：卡了
  end)
  local h = s.hist["launcher.main-thread-delay"]
  eq(h.n, 3)
  eq(h.max, 500)
  eq(s.counts["launcher.stalls"], 1)
  M.diagnoseLag(false)
  eq(T.fake.tickEvery(every, 0.1, 10), 0, "结束诊断立即停表")
end)

T.done()
