-- 按应用换陪伴方式（watch/apps.lua）的「安静的应用」标志 appQuiet 什么时候置上、什么时候清（#242 第 12 步：新 MBP 在 7ee1dc10 上
-- Terminal → Finder 后 30 秒一直是「安静应用」）。假应用监视器（记下回调，手动发激活 / 失活 / 退出）+ 假前台应用。跑：sh test/run.sh apps
local T = dofile((debug.getinfo(1, "S").source:match("^@(.*/)") or "./") .. "../../test/framework.lua")
local it, eq, ok = T.it, T.eq, T.ok

local G = require("plugins.natsume-desktop.gate")
local Apps = require("plugins.natsume-desktop.watch.apps")

local TERM, FINDER = "com.apple.Terminal", "com.apple.finder"
local function app(bid) return { bundleID = function() return bid end, name = function() return bid end } end

-- 起一个 apps 监视：front = 当前真前台（frontmostApplication 读到的）；返回 env（env.fire(事件, 应用) 发监视器事件）
local function start(frontBid)
  local env = { front = app(frontBid), logs = {} }
  local W = { launched = 1, terminated = 2, hidden = 3, unhidden = 4, activated = 5, deactivated = 6 }
  W.new = function(fn)
    env.cb = fn
    local w = {}
    function w:start() return self end
    function w:stop() return self end
    return w
  end
  hs.application.watcher = W
  hs.application.frontmostApplication = function() return env.front end
  local C = { keep = function(o) return o end, drop = function() end, on = function() end,
    after = function(sec, fn) return hs.timer.doAfter(sec, fn) end }
  local D = { ctx = C, flags = {}, cfg = { perApp = true, appModes = { [TERM] = "quiet" } }, G = G,
    log = function(ev, f) env.logs[#env.logs + 1] = { ev, f } end, flushBacklog = function() end }
  env.D, env.F = D, D.flags
  env.Ap = Apps.start(D)
  env.fire = function(ev, bid) env.cb(bid, W[ev], app(bid)) end
  return env
end
-- 跑掉到点的复查（0.5 秒那个）
local function runRecheck()
  local n = 0
  for _, t in ipairs(T.fake.timers) do
    if t.running and math.abs(t.sec - 0.5) < 1e-6 then t.running = false; n = n + 1; t.fn() end
  end
  return n
end

T.section("watch/apps.lua：安静的应用（appQuiet）")

it("安静的应用在前台时挡住；切到 Finder 放行；再切回来又挡（守护）", function()
  local e = start(TERM)
  eq(e.F.appQuiet, true, "启动时 Terminal 在前台")
  e.front = app(FINDER); e.fire("activated", FINDER)
  eq(e.F.appQuiet, false)
  e.front = app(TERM); e.fire("activated", TERM)
  eq(e.F.appQuiet, true)
end)

it("激活回调那一刻 frontmostApplication 还是刚离开的 Terminal：用回调带来的 Finder，切过去立刻放行", function()
  local e = start(TERM)
  eq(e.F.appQuiet, true)
  e.fire("activated", FINDER)                -- 前台读回来还是 Terminal（e.front 没改）
  eq(e.F.appQuiet, false, "按旧前台读，appQuiet 一直挂着")
  local last = e.logs[#e.logs]
  ok(last and last[1] == "app" and last[2].app == FINDER and last[2].mode == "normal" and last[2].via == "激活", "日志：" .. tostring(last and last[2].via))
end)

it("安静的应用退出（只有 terminated，没有激活事件）：0.5 秒后按真前台放行", function()
  local e = start(TERM)
  e.front = app(FINDER)
  e.fire("terminated", TERM)
  eq(runRecheck(), 1, "退出后没排复查")
  eq(e.F.appQuiet, false)
end)

it("事件全丢了（前台已经换成 Finder）：查询时 Ap.refresh 现对一次就放行", function()
  local e = start(TERM)
  e.front = app(FINDER)
  eq(e.F.appQuiet, true, "没事件时还挂着（就是 Mac 上看到的）")
  e.Ap.refresh()
  eq(e.F.appQuiet, false)
end)

T.done()
