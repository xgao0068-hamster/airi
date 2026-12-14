-- 留在原桌面（#152 第二步）：开关、渲染器收到的配置、跟着她的小窗口（座板、提示线、落点影子）加不加入所有桌面、
-- 懒建窗口在她不在眼前时不建不显示、全屏坐席不提供、桌面层模式保持原样、她不在眼前时不坐到卡上。
-- 假 hs.spaces：窗口号 → 所在桌面、各屏的活动桌面，测试里改。假 hs.canvas：记下 behavior、显示、删除。
-- 注意：这份会改全局 hs.*，只能在系统 lua + 假 hs 里跑（test/run.sh），别在 Hammerspoon 里 dofile。
local T = dofile((debug.getinfo(1, "S").source:match("^@(.*/)") or "./") .. "../../test/framework.lua")
local it, eq, ok, same = T.it, T.eq, T.ok, T.same

-- ---------------------------------------------------------------- 假环境
local function stub() local o = {}; return setmetatable(o, { __index = function() return function() return o end end }) end
local canvases = {}
local function newCanvas(f)
  local c = { f = f, labels = nil, shown = false, deleted = false, lv = nil }
  function c:behaviorAsLabels(l) self.labels = l; return self end
  function c:level(n) if n == nil then return self.lv end; self.lv = n; return self end
  function c:frame(nf) if nf == nil then return self.f end; self.f = nf; return self end
  function c:show() self.shown = true; return self end
  function c:hide() self.shown = false; return self end
  function c:delete() self.deleted = true; self.shown = false; return self end
  function c:replaceElements() return self end
  function c:appendElements() return self end
  canvases[#canvases + 1] = c
  return c
end
-- 桌面层（desktopIcon + 1）和置顶（floating）要分得开：查「桌面层 + 不加入所有桌面」这个组合有没有发出去
hs.canvas = { windowLevels = { desktopIcon = 2, floating = 10, overlay = 102, popUpMenu = 101 }, new = newCanvas }
local spaceOf, active = {}, {}            -- 窗口号 → { 桌面 }；屏 uuid → 活动桌面
local asked = 0                           -- 问了 hs.spaces.windowSpaces 几次
local frontSpaceType = "user"             -- 你眼前那块屏的活动桌面是什么（"fullscreen" = 全屏应用）
hs.spaces = {
  windowSpaces = function(id) asked = asked + 1; return spaceOf[id] end,
  activeSpaceOnScreen = function() return active.S1 end,
  spaceType = function() return frontSpaceType end,
  activeSpaces = function() return active end,
  watcher = { new = function() return stub() end },
}
hs.host = { interfaceStyle = function() return "Dark" end, idleTime = function() return 5 end }
local function live() local o = {}; for _, c in ipairs(canvases) do if not c.deleted then o[#o + 1] = c end end; return o end

local NV = require("plugins.natsume.native")
local function stayMod() return require("plugins.natsume.stay") end
-- 渲染器报过窗口号 77、她在桌面 4；你眼前的是 active
local function herOn(space, act)
  NV.windowId = function() return 77 end
  spaceOf[77] = { space }
  active = act or { S1 = space }
  local ok2, D = pcall(stayMod)
  if ok2 then D.forget() end
end
local function top() hs.settings.set("zhimo.natsume.mode", "top") end

-- ---------------------------------------------------------------- 开关
T.section("开关：默认开，只在「一直在最前」时生效")

it("默认开；桌面层（默认显示模式）不生效；置顶生效；关掉不生效", function()
  local D = stayMod()
  ok(D.enabled(), "默认开")
  eq(D.active(), false, "桌面层：照旧加入所有桌面")
  top()
  eq(D.active(), true, "置顶 + 开")
  D.set(false)
  eq(hs.settings.get("zhimo.natsume.stayDesktop"), false, "记在本机 hs.settings")
  eq(D.active(), false, "关掉")
end)

it("跟着她的窗口的 behavior：生效时去掉 canJoinAllSpaces、fullScreenAuxiliary，别的不动", function()
  local D = stayMod()
  local base = { "canJoinAllSpaces", "fullScreenAuxiliary", "stationary" }
  same(D.behavior(base), base, "桌面层：原样")
  top()
  same(D.behavior(base), { "stationary" })
  same(D.behavior(base, false), base, "显式给 false")
end)

-- ---------------------------------------------------------------- 渲染器窗口号、她在哪个桌面
T.section("渲染器窗口号和她所在的桌面")

it("native.lua 记下 presentation / status 回报里的窗口号，停了就清掉", function()
  local sock
  hs.socket = { new = function()
    local s = {}
    function s:setCallback(fn) self.cb = fn; return self end
    function s:connect(_, fn) fn(); return self end
    function s:read() return self end
    function s:write() return self end
    function s:disconnect() return self end
    sock = s
    return s
  end }
  local every = {}
  local realEvery, realAttr = hs.timer.doEvery, hs.fs.attributes
  hs.timer.doEvery = function(sec, fn) local t = realEvery(sec, fn); every[#every + 1] = t; return t end
  hs.fs.attributes = function(p, what)
    if tostring(p):match("natsume%-render") then return what and "file" or { mode = "file" } end
    return realAttr(p, what)
  end
  package.loaded["plugins.natsume.native"] = nil
  local N2 = require("plugins.natsume.native")
  local got = {}
  N2.start({ bin = "/x/natsume-render", pack = "/x/p.json", shellConfig = "/x/s.json", message = function(m) got[#got + 1] = m end })
  for _, t in ipairs(every) do if t.running then t.fn() end end
  sock.cb(hs.json.encode({ type = "status", interface = 2 }) .. "\n")
  eq(N2.windowId(), nil, "还没报")
  sock.cb(hs.json.encode({ type = "presentation", visible = true, window = 4242 }) .. "\n")
  eq(N2.windowId(), 4242)
  eq(got[1].type, "presentation", "照旧交给 message")
  sock.cb(hs.json.encode({ type = "status", window = 4343 }) .. "\n")
  eq(N2.windowId(), 4343)
  N2.stop()
  eq(N2.windowId(), nil, "停了清掉")
  hs.timer.doEvery, hs.fs.attributes = realEvery, realAttr
  package.loaded["plugins.natsume.native"] = NV
end)

it("她不在眼前：只在生效、读得到她的桌面、那个桌面没在任何屏上显示时才算", function()
  local D = stayMod()
  top(); herOn(4, { S1 = 9, S2 = 4 })
  eq(D.away(), false, "第二块屏上显示着她的桌面")
  herOn(4, { S1 = 9, S2 = 10 })
  eq(D.away(), true)
  hs.settings.set("zhimo.natsume.mode", "desktop"); D.forget()
  eq(D.away(), false, "桌面层不算")
  top(); NV.windowId = function() return nil end; D.forget()
  eq(D.away(), false, "没报窗口号（旧渲染器）不算")
  herOn(4, { S1 = 9 }); spaceOf[77] = { 4, 9 }; D.forget()
  eq(D.away(), false, "窗口在不止一个桌面上（加入了所有桌面）不算")
end)

-- ---------------------------------------------------------------- 懒建的跟随窗口
T.section("懒建的跟随窗口：绑在她的桌面")

it("生效且她的桌面没显示着：不建、不显示；显示着：建，只设 stationary；她换了桌面：删掉重建", function()
  local D = stayMod()
  canvases = {}
  top(); herOn(4, { S1 = 9 })
  local s = D.slot({ "canJoinAllSpaces", "fullScreenAuxiliary", "stationary" }, function() return hs.canvas.new({}) end)
  eq(s.get(), nil, "她不在眼前")
  eq(#canvases, 0, "没建（建了会绑在你眼前的桌面上）")
  active = { S1 = 4 }
  local c = s.get()
  ok(c, "她的桌面显示着")
  same(c.labels, { "stationary" })
  eq(s.bound(), 4)
  eq(s.get(), c, "同一个桌面：沿用")
  herOn(6)
  local c2 = s.get()
  ok(c.deleted, "她换了桌面（重启渲染器、拖到别的屏）：旧的删掉")
  ok(c2 ~= c); eq(s.bound(), 6)
end)

it("建好以后短时间内不再问 hs.spaces（落点影子每个拖动事件、座板动画每帧都调）；过了 cacheSec 再核对", function()
  local D = stayMod()
  canvases = {}
  top(); herOn(4)
  local s = D.slot({ "canJoinAllSpaces", "stationary" }, function() return hs.canvas.new({}) end)
  local c = s.get()
  asked = 0
  for _ = 1, 30 do eq(s.get(), c) end
  eq(asked, 0, "沿用，不问")
  T.fake.advance(600)
  herOn(6)   -- 她换了桌面（forget 也让留着的作废）
  ok(s.get() ~= c and c.deleted, "过了再核对：重建")
  ok(asked > 0)
end)

it("开关关掉或桌面层：照旧加入所有桌面；读不到她的桌面时也照旧；开关变了就重建", function()
  local D = stayMod()
  canvases = {}
  local s = D.slot({ "canJoinAllSpaces", "stationary" }, function() return hs.canvas.new({}) end)
  herOn(4, { S1 = 9 })
  local c = s.get()
  same(c.labels, { "canJoinAllSpaces", "stationary" }, "桌面层")
  top()
  eq(s.get(), nil, "切到置顶以后她不在眼前：不显示")
  active = { S1 = 4 }
  local c2 = s.get()
  ok(c.deleted and c2 ~= c, "开关生效：重建")
  same(c2.labels, { "stationary" })
  D.set(false)
  local c3 = s.get()
  ok(c2.deleted); same(c3.labels, { "canJoinAllSpaces", "stationary" })
  D.set(true); NV.windowId = function() return nil end
  same(s.get().labels, { "canJoinAllSpaces", "stationary" }, "旧渲染器没报窗口号：她还在所有桌面上，跟着她的也是")
end)

-- ---------------------------------------------------------------- 座板、提示线、全屏坐席
T.section("拖动落座的座板和提示线（windowseat.lua）")
local S = require("plugins.natsume.windowseat")
local function cand() return { ready = true, target = { below = true, x = 300, y = 143, win = { y = 30 } } } end
local function target() return { below = true, x = 300, y = 143 } end

it("开关关：座板、提示线加入所有桌面、全屏里也出现，不再同时设 transient 和 stationary", function()
  S.stop(); canvases = {}
  hs.settings.set("zhimo.natsume.stayDesktop", false)
  herOn(4)
  S.hint(cand(), 1)
  S.board(target(), 1)
  eq(#live(), 2)
  for _, c in ipairs(live()) do same(c.labels, { "canJoinAllSpaces", "fullScreenAuxiliary", "stationary" }) end
  S.stop()
end)

it("生效：座板、提示线只设 stationary；她不在眼前时不建不显示", function()
  S.stop(); canvases = {}
  top(); herOn(4, { S1 = 9 })
  S.hint(cand(), 1)
  S.board(target(), 1)
  eq(#canvases, 0, "她不在眼前：一个都没建")
  active = { S1 = 4 }
  S.hint(cand(), 1)
  S.board(target(), 1)
  eq(#live(), 2)
  for _, c in ipairs(live()) do same(c.labels, { "stationary" }); ok(c.shown) end
  S.hint(nil)
  S.board(nil)
  for _, c in ipairs(live()) do ok(not c.shown, "收起") end
  S.stop()
end)

it("留在原桌面：你眼前那块屏是全屏应用时，她所在桌面的坐席照旧按工作区算（坐着重算时不被判没地方）", function()
  local work = { x = 0, y = 34, w = 1512, h = 948 }
  local screen = { frame = function() return work end, fullFrame = function() return { x = 0, y = 0, w = 1512, h = 982 } end }
  frontSpaceType = "fullscreen"
  eq(S.viewport(screen, {}).fullscreen, true, "桌面层：照旧（她就在全屏里）")
  top()
  local v = S.viewport(screen, {})
  eq(v.fullscreen, false); eq(v.y, 34)
  frontSpaceType = "user"
end)

it("全屏坐席：生效时不提供（她不会在全屏里）；开关关、桌面层照旧提供", function()
  local full = { x = -1512, y = 0, w = 1512, h = 982 }
  local rect = { x = full.x, y = full.y, w = full.w, h = full.h, fullscreen = true }
  local win = { id = 3, x = full.x, y = full.y, w = full.w, h = full.h, stand = true }
  ok(S.target({ win }, rect, 1, -600, 5, 146), "桌面层：照旧")
  top()
  eq(S.target({ win }, rect, 1, -600, 5, 146), nil, "留在原桌面：不提供")
  local normal = { x = 0, y = 30, w = 800, h = 600 }
  ok(S.target({ { id = 1, x = 50, y = 30, w = 620, h = 510, stand = true } }, normal, 1, 340, 36, 170), "普通桌面的窗沿照旧")
  hs.settings.set("zhimo.natsume.stayDesktop", false)
  ok(S.target({ win }, rect, 1, -600, 5, 146), "开关关：照旧")
end)

-- ---------------------------------------------------------------- 窗代理
T.section("窗代理把开关带给渲染器（shellwin.lua）")
local SW = require("plugins.natsume.shellwin")

it("建的时候给的值随第一条 window 带上；改了才多发一条；关掉时不带（渲染器按旧行为）", function()
  local out = {}
  local w = SW.new(function(t) out[#out + 1] = t end, { x = 1, y = 2, w = 3, h = 4 }, 3, nil, true)
  eq(#out, 0, "建的时候不发")
  w:frame({ x = 1, y = 2, w = 3, h = 4 })
  eq(out[1].stayDesktop, true)
  w:stayDesktop(true)
  eq(#out, 1, "没变不发")
  w:stayDesktop(false)
  eq(#out, 2); eq(out[2].stayDesktop, nil, "关：不带")
  eq(w:stayDesktop(), false)
end)

-- ---------------------------------------------------------------- natsume.lua
T.section("natsume.lua：渲染器收到的配置、落点影子、坐卡")
local sent, sock, every = {}, nil, {}
hs.socket = { new = function()
  local s = {}
  function s:setCallback(fn) self.cb = fn; return self end
  function s:connect(_, fn)
    fn()
    self.cb('{"type":"status","interface":2}\n')
    return self
  end
  function s:read() return self end
  function s:write(line)
    for l in line:gmatch("[^\n]+") do
      local okD, t = pcall(hs.json.decode, l)
      sent[#sent + 1] = okD and t or { type = l:match('"type":"([^"]+)"') }
    end
    return self
  end
  function s:disconnect() return self end
  sock = s
  return s
end }
local realEvery = hs.timer.doEvery
hs.timer.doEvery = function(sec, fn) local t = realEvery(sec, fn); every[#every + 1] = t; return t end
local realAttr = hs.fs.attributes
hs.fs.attributes = function(p, what)
  if tostring(p):match("^/tmp/natsume%-render") then return what and "file" or { mode = "file" } end
  if tostring(p):match("natsume%-render$") then return "file" end
  return realAttr(p, what)
end
local SCR = { getUUID = function() return "S1" end, frame = function() return { x = 0, y = 34, w = 1512, h = 948 } end,
  fullFrame = function() return { x = 0, y = 0, w = 1512, h = 982 } end, name = function() return "屏" end }
hs.screen = { find = function() return SCR end, primaryScreen = function() return SCR end, allScreens = function() return { SCR } end,
  watcher = { new = function() return stub() end } }
hs.distributednotifications = { new = function() return stub() end }
hs.mouse = { absolutePosition = function() return { x = 0, y = 0 } end, getCurrentScreen = function() return SCR end }
hs.window = { focusedWindow = function() return nil end, list = function() return {} end, get = function() return nil end, orderedWindows = function() return {} end }
hs.geometry = { rect = function(x, y, w, h) return { x = x, y = y, w = w, h = h } end }
hs.eventtap.doubleClickInterval = function() return 0.4 end

local N = require("plugins.natsume.natsume")
local handlers = {}
local ctx = { on = function(ev, fn) handlers[ev] = fn end, emit = function() end, use = function() return nil end }
local function windows() local o = {}; for _, m in ipairs(sent) do if m.type == "window" then o[#o + 1] = m end end; return o end
local function lastWindow() local w = windows(); return w[#w] end
local function start()
  sent, every = {}, {}
  N.stop()
  N.shellOff = nil
  N.start({ assetsRoot = T.tmp, nativeBin = "/x/natsume-render" }, ctx)
  for _, t in ipairs(every) do if t.running then t.fn() end end
  N._nativeMessage({ type = "ready", box = { w = 118, h = 141 }, gap = 8 })
end

it("置顶 + 开关开（默认）：window 带 stayDesktop；桌面层不带；切开关、切显示模式马上发新的", function()
  top()
  start()
  ok(#windows() > 0, "摆了窗口")
  for _, m in ipairs(windows()) do eq(m.stayDesktop, true, "每一条都带（第一条也是）"); eq(m.level, 10, "第一条就是置顶") end
  ok(N.stayDesktop(), "默认开")
  N.setStayDesktop(false)
  eq(hs.settings.get("zhimo.natsume.stayDesktop"), false, "记在本机")
  eq(lastWindow().stayDesktop, nil, "关：渲染器照旧加入所有桌面")
  N.setStayDesktop(true)
  eq(lastWindow().stayDesktop, true)
  N.setMode("desktop")
  eq(lastWindow().stayDesktop, nil, "桌面层：保持原样（待 Mac 验证）")
  N.setMode("top")
  eq(lastWindow().stayDesktop, true)
  N.setMode("desktop"); N.setStayDesktop(false); N.setStayDesktop(true); N.setMode("top")
  for i, m in ipairs(windows()) do
    ok(not (m.stayDesktop and m.level ~= 10), "第 " .. i .. " 条：桌面层 + 不加入所有桌面（实验里画不出来）不能发出去，level=" .. tostring(m.level))
  end
end)

it("桌面层起来：window 不带 stayDesktop（和改之前一样）", function()
  start()
  for _, m in ipairs(windows()) do eq(m.stayDesktop, nil) end
end)

it("落点影子：开关关时照旧加入所有桌面；生效时只设 stationary，她不在眼前时不画", function()
  hs.settings.set("zhimo.natsume.stayDesktop", false)
  start()
  canvases = {}
  N._shadowSegs({ { lo = 0, hi = 1500, y = 900 } })
  N.drawShadow(400, 700, SCR)
  eq(#live(), 1)
  same(live()[1].labels, { "canJoinAllSpaces", "fullScreenAuxiliary", "stationary" })
  top(); hs.settings.set("zhimo.natsume.stayDesktop", true)
  herOn(4, { S1 = 9 })
  N.drawShadow(400, 700, SCR)
  eq(#live(), 1, "她不在眼前：不新建")
  active = { S1 = 4 }
  N.drawShadow(400, 700, SCR)
  local c = live()[1]
  same(c.labels, { "stationary" }); ok(c.shown)
end)

it("她不在你眼前的桌面上：聊天卡、答案卡开着也不坐上去（卡开在你眼前，她留在原桌面）", function()
  top()
  start()
  herOn(4, { S1 = 4 })
  ok(N.canSit("chat"), "在眼前：照旧能坐")
  eq(N.away(), false)
  active = { S1 = 9 }                       -- 刚切走（N.away 还留着 false）：坐卡要现查
  eq(N.canSit("chat"), false)
  ok(N.away(), "N.away 给走动用")
end)

it("N.away(true) 现查：刚切走时窗口跟踪不拿 cacheSec 内留着的「在眼前」（PR #203 第 7 项）", function()
  top()
  start()
  herOn(4, { S1 = 4 })
  eq(N.away(), false)
  active = { S1 = 9 }
  eq(N.away(), false, "不带 fresh：还用留着的结果（走动每秒看一次）")
  ok(N.away(true), "带 fresh：现查")
end)

it("windowMoved 第 4 个参数 hold：脚下窗口站不下时只返回 false、她不落（窗口跟踪等确认）；不带 hold 照旧落下", function()
  local oldInfo, oldStand = hs.processInfo, N.config.stand
  hs.processInfo = hs.processInfo or { processID = 1 }
  for _, hold in ipairs({ true, false }) do
    top()
    start()
    N.config.stand = true
    local f = { x = 200, y = 560, w = 900, h = 380 }
    local app = { bundleID = function() return "com.apple.TextEdit" end }
    local win = { application = function() return app end, isFullScreen = function() return false end,
      isMinimized = function() return false end, isStandard = function() return true end,
      frame = function() return f end, id = function() return 557 end }
    local stood, whyNot = N.standOn(win, 400)
    ok(stood, "站上窗口：" .. tostring(whyNot))
    eq(N.ground().kind, "window")
    local okMoved, why = N.windowMoved({ x = 200, y = 560, w = 40, h = 380 }, true, nil, hold or nil)   -- 窄到站不下
    eq(okMoved, false); ok(why, "给原因")
    if hold then eq(N.ground().kind, "window", "hold：先不落")
    else ok(N.ground().kind ~= "window", "不带 hold：照旧落下（" .. tostring(N.ground().kind) .. "）") end
    N.toDock()                                -- 收尾：别把落下的动画、脚下留给后面的用例
  end
  N.config.stand = oldStand
  hs.processInfo = oldInfo
end)


-- ---------------------------------------------------------------- 在别的桌面叫她（用户 11-28 新定）：搬到眼前的桌面并留下
T.section("在别的桌面叫她：搬到眼前的桌面")
local function windowsSince(n) local o = {}; for i, m in ipairs(windows()) do if i > n then o[#o + 1] = m end end; return o end

local function summonCase(call, card)
  top()
  start()
  herOn(4, { S1 = 9 })                       -- 她在桌面 4，你在 9
  local before, x = #windows(), N.where().x
  call()
  local w = windowsSince(before)
  ok(#w > 0, "发了 window")
  eq(w[1].stayDesktop, nil, "先临时加入所有桌面")
  ok(N.summonTimer, "等她上到眼前的桌面")
  N.summonTimer.fn()
  eq(lastWindow().stayDesktop, nil, "还没到 9：不设回")
  spaceOf[77] = { 4, 9 }                     -- 渲染器加入了所有桌面：9 上有她了
  N.summonTimer.fn()
  eq(lastWindow().stayDesktop, true, "到了：设回留在原桌面，面板绑到 9")
  eq(N.summonTimer, nil)
  if card then eq(N.ground().kind, "card", "卡开着：搬过来以后照常坐上去（搬之前不坐）")
  else eq(N.where().x, x, "屏幕上的位置不变") end
  for _, m in ipairs(windowsSince(before)) do ok(m.level == 10, "一直是置顶") end
  herOn(9)
  eq(N.away(), false, "她在眼前了")
end

it("呼出启动器（⌘空格）：先 stayDesktop=false，确认到眼前的桌面后再 true", function()
  summonCase(function() handlers["launcher.show"]({}) end)
end)

it("右 ⌥ / 唤醒词（turn listen_start）、聊天卡和答案卡打开（菜单栏聊天也是开聊天卡）：同一个入口", function()
  summonCase(function() N.turn("listen_start") end)
  summonCase(function()
    handlers["natsume.card"]("chat", { x = 600, y = 400, w = 400, h = 300 }, {})
    eq(N.ground().kind, "dock", "搬过来之前不坐卡")
  end, true)
  summonCase(function() handlers["natsume.card"]("ask", { x = 600, y = 400, w = 400, h = 300 }, {}) end, true)
end)

it("跟着她的小窗口搬完以后重建到新桌面", function()
  summonCase(function() handlers["launcher.show"]({}) end)
  canvases = {}
  N._shadowSegs({ { lo = 0, hi = 1500, y = 900 } })
  N.drawShadow(400, 700, SCR)
  eq(#live(), 1); same(live()[1].labels, { "stationary" })
end)

it("她的桌面本来就在某块屏上显示着、开关关、桌面层、藏着：不搬", function()
  top(); start()
  herOn(4, { S1 = 9, S2 = 4 })
  local n = #windows()
  handlers["launcher.show"]({})
  eq(N.summonTimer, nil, "第二块屏显示着她的桌面")
  for _, m in ipairs(windowsSince(n)) do eq(m.stayDesktop, true) end
  herOn(4, { S1 = 9 })
  hs.settings.set("zhimo.natsume.hidden", true)
  N.turn("listen_start")
  eq(N.summonTimer, nil, "藏着")
  hs.settings.set("zhimo.natsume.hidden", false)
  N.setStayDesktop(false)
  N.turn("listen_start")
  eq(N.summonTimer, nil, "开关关")
  N.setStayDesktop(true); N.setMode("desktop")
  N.turn("listen_start")
  eq(N.summonTimer, nil, "桌面层")
end)

it("一直等不到她上到眼前的桌面：到点照样设回，不卡在加入所有桌面", function()
  top(); start()
  herOn(4, { S1 = 9 })
  handlers["launcher.show"]({})
  for _ = 1, 100 do if N.summonTimer then N.summonTimer.fn() end end
  eq(N.summonTimer, nil)
  eq(lastWindow().stayDesktop, true)
end)


it("你在全屏应用里叫她：不搬（全屏里不出现），卡片照常开在全屏里", function()
  top(); start()
  herOn(4, { S1 = 9 })
  frontSpaceType = "fullscreen"
  local n = #windows()
  handlers["launcher.show"]({})
  N.turn("listen_start")
  frontSpaceType = "user"
  eq(N.summonTimer, nil, "没开始搬")
  for _, m in ipairs(windowsSince(n)) do eq(m.stayDesktop, true, "一直留在原桌面") end
end)

N.stop()
T.done()
