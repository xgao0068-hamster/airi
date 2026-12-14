-- PRO-563：坐着被拎起，窗口的下伸（坐沿腿画在脚底根下面）留到过渡段播完才缩（体验验收 5ef15c18 未通过）。
-- 旧做法：引擎一报 sit out，Lua 只把 lift.size.h 改小、窗口晚到下一次鼠标移动才缩，渲染器那边的钉画面（sit_ext）却已经放了：
--   坐稳拎起时腰以下被切（窗口缩了、腿还在画）；原生全屏 / 贴顶座板鼠标不动，人物先下跳（sit_ext 先掉）再上跳（窗口后缩）。
-- 约定：sit out 带「过渡」= 引擎还在播过渡段，窗口先不缩；引擎报 lead bridged（进了被拎起）才缩窗口并发 sitDone；
--   拎着时松手（M.drop）还没等到 bridged，先照同样的顺序收；sit out 不带「过渡」（没有过渡段）当场收，不等下一次鼠标移动。
-- 渲染器那边（钉住到 sitDone 才放、bridged 的时机）见 engine/core/src/play/tests.rs「PRO-563」那几条。
-- 假渲染器同 focus_pose_spec.lua。注意：这份会改全局 hs.*，只能在系统 lua + 假 hs 里跑（test/run.sh）。
local T = dofile((debug.getinfo(1, "S").source:match("^@(.*/)") or "./") .. "../../test/framework.lua")
local it, eq, ok, same = T.it, T.eq, T.ok, T.same

local sent, every = {}, {}
local function stub() local o = {}; return setmetatable(o, { __index = function() return function() return o end end }) end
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
      sent[#sent + 1] = okD and t or { type = l:match('"type":"([^"]+)"'), raw = l }
    end
    return self
  end
  function s:disconnect() return self end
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
local winRows = {}                           -- hs.window.list 返回的窗口表（kCG 行）；坐席探测、松手时读它
local scrTop = 34                            -- 假屏幕可见区上沿（菜单栏下沿）；贴顶座板的用例坐稳后把它拨到窗口顶边之下
local SCR = { getUUID = function() return "S1" end, frame = function() return { x = 0, y = scrTop, w = 1512, h = 948 } end, name = function() return "屏" end }
hs.canvas = { windowLevels = { desktopIcon = 2, floating = 3, overlay = 102, popUpMenu = 101 }, new = function() return stub() end }
hs.screen = { find = function() return SCR end, primaryScreen = function() return SCR end, allScreens = function() return { SCR } end,
  watcher = { new = function() return stub() end } }
hs.distributednotifications = { new = function() return stub() end }
hs.host = { interfaceStyle = function() return "Dark" end, idleTime = function() return 5 end }
hs.mouse = { absolutePosition = function() return { x = 0, y = 0 } end, getCurrentScreen = function() return SCR end }
hs.window = { focusedWindow = function() return nil end, list = function() return winRows end, get = function() return nil end }
hs.processInfo = hs.processInfo or { processID = 1 }   -- 从卡上掉下去时读窗口表（windowGeometry）要自己的进程号
hs.geometry = { rect = function(x, y, w, h) return { x = x, y = y, w = w, h = h } end }
hs.eventtap.doubleClickInterval = function() return 0.4 end
hs.caffeinate.sessionProperties = function() return {} end
hs.webview = { usercontent = { new = function() return { setCallback = function() end } end }, new = function() return stub() end }

local N = require("plugins.natsume.natsume")
local MOVE0 = { N.config.studyMove[1], N.config.studyMove[2] }   -- 默认专注小动作间隔（boot17 改成 {311, 311} 之前存一份）
local F = {}
local desk = {
  quiet = function() return F.studying end, studying = function() return F.studying == true end, gaming = function() return false end,
  test = { flags = F },
}
local handlers = {}
local svcs = {}                              -- 别的服务（#259：口令 listen、聊天 chat），各用例自己放
local ctx = { on = function(ev, fn) handlers[ev] = fn end, emit = function() end, use = function(s) if s == "desktop" then return desk end; return svcs[s] end }

local function connect() for _, t in ipairs(every) do if t.running then t.fn() end end end
local function calls(fn) local o = {}; for _, m in ipairs(sent) do if m.type == "natsume" and m.fn == fn then o[#o + 1] = m.arg end end; return o end
local function studies() local o = {}; for _, r in ipairs(calls("react")) do if r.kind == "study" then o[#o + 1] = r end end; return o end
local function cancels() local n = 0; for _, r in ipairs(calls("react")) do if r.kind == "cancel" then n = n + 1 end end; return n end
local function runAfter(sec)
  local n, list = 0, {}
  for i, t in ipairs(T.fake.timers) do list[i] = t end
  for _, t in ipairs(list) do
    if t.running and math.abs(t.sec - sec) < 1e-6 then t.running = false; n = n + 1; t.fn() end
  end
  return n
end
local function fsm(st, target, phase) N._nativeMessage({ type = "state", ["state"] = st, ["target"] = target or st, ["stage"] = phase or "稳态", ["sessionTurn"] = 1 }) end
local OLD_CAPS = { ["actions"] = { "点头", "捧沙漏计时" }, ["poses"] = { "候命", "捧沙漏" }, ["walk"] = { "right", "left" } }
local function boot(caps)
  sent, every, handlers = {}, {}, {}
  for k in pairs(svcs) do svcs[k] = nil end
  N.stop()
  N.shellOff = nil
  for k in pairs(F) do F[k] = nil end
  N.start({ assetsRoot = T.tmp, nativeBin = "/x/natsume-render", idle = { 77, 77 }, stand = true }, ctx)
  connect()
  N._nativeMessage({ type = "ready", box = { w = 118, h = 141 }, gap = 8 })
  N._nativeMessage({ type = "engine", state = "ready", ["interface"] = 2, ["capabilities"] = caps or OLD_CAPS })
  fsm("wait")
  runAfter(0.4)
  sent = {}
end

-- ---------------------------------------------------------------- 用例
local function seatWindow()
  return { id = function() return 7 end, frame = function() return { x = 300, y = 600, w = 700, h = 300 } end,
    application = function() return { bundleID = function() return "com.example.x" end } end,
    isFullScreen = function() return false end, isMinimized = function() return false end, isStandard = function() return true end }
end
-- 坐稳（下伸 76 点），开着牵光标；返回 { 没下伸时的窗高, 下伸后的窗高, 下伸的像素 }
local EXT = 76
local function seated(caps)
  scrTop = 34
  SCR.fullFrame, winRows = nil, {}              -- 全屏几何和窗口表只在要用的用例里设
  boot(caps)
  N.debug.enable("牵光标", true)
  local okS, whyS = N.standOn(seatWindow(), 500)
  ok(okS, "站上窗口：" .. tostring(whyS))
  local okD, whyD = N.sitDown()
  ok(okD, "坐下：" .. tostring(whyD))
  local base = N.webview():frame().h
  N._nativeMessage({ type = "sit", state = "ready", ["reachDown"] = EXT })
  local full = N.webview():frame().h
  local ext = math.ceil(EXT * N.scale())
  eq(full - base, ext, "坐下后窗口往下伸")
  sent = {}
  return base, full, ext
end
-- 发给渲染器的消息里，第 i 条是不是窗口摆位 / sitDone
local function firstIndex(pred) for i, m in ipairs(sent) do if pred(m) then return i end end end
local function isWindow(m) return m.type == "window" end
local function isSitDone(m) return m.type == "natsume" and m.fn == "sitDone" end

T.section("PRO-563 坐着被拎起：窗口下伸留到过渡段播完")

it("sit out 带「过渡」：拎着、鼠标动也不缩窗口、不发 sitDone；lead bridged 才缩，且先 sitDone 再摆窗口，顶边不动", function()
  local base, full, ext = seated()
  N.lift(500, 400)
  N._nativeMessage({ type = "sit", state = "out", ["transition"] = true })
  eq(N.webview():frame().h, full, "过渡段还在画腿：窗口先不缩")
  eq(#calls("sitDone"), 0, "不发 sitDone：引擎还钉着画面")
  N.lift(500, 410)
  eq(N.webview():frame().h, full, "鼠标继续动，拎着的窗口也还是伸着的")
  local top = N.webview():frame().y
  sent = {}
  N._nativeMessage({ type = "lead", state = "bridged" })
  eq(#calls("sitDone"), 1, "进了被拎起：发 sitDone")
  eq(N.webview():frame().h, base, "窗口缩回没下伸的高度")
  eq(N.webview():frame().y, top, "只缩下沿，顶边不动（脚底根和镜头不跳）")
  local a, b = firstIndex(isSitDone), firstIndex(isWindow)
  ok(a and b and a < b, "先 sitDone 再摆窗口（和站起来一样：渲染器摆窗时当场重画，那一帧下伸已经放了）：" .. tostring(a) .. " " .. tostring(b))
  N._nativeMessage({ type = "lead", state = "bridged" })
  eq(#calls("sitDone"), 1, "重复的 bridged 不再发")
  N.lift(500, 420)
  eq(N.webview():frame().h, base, "之后拎着的窗口一直是缩回的高度")
end)

it("拎着、过渡段没播完就松手：先收下伸（sitDone + 缩窗口）再往下走", function()
  local base, full = seated()
  N.lift(500, 400)
  N._nativeMessage({ type = "sit", state = "out", ["transition"] = true })
  eq(#calls("sitDone"), 0)
  N.config.stand = false
  N.drop(500, 400)
  eq(#calls("sitDone"), 1, "松手前先放开钉住")
  local a = firstIndex(isSitDone)
  ok(a, "发了 sitDone")
  eq(N.webview():frame().h, base, "松手落地时窗口不带下伸")
  N._nativeMessage({ type = "lead", state = "bridged" })
  eq(#calls("sitDone"), 1, "松手以后才到的 bridged 不再收一次")
end)

it("sit out 不带「过渡」（没有过渡段）：当场缩窗口并发 sitDone，不等下一次鼠标移动", function()
  local base, full = seated()
  N.lift(500, 400)
  N._nativeMessage({ type = "sit", state = "out" })
  eq(#calls("sitDone"), 1)
  eq(N.webview():frame().h, base, "没有下一次鼠标移动，窗口也要当场缩")
end)

it("没拎着时来的 bridged（晚到、重复）：什么都不做", function()
  boot()
  N._nativeMessage({ type = "lead", state = "bridged" })
  eq(#calls("sitDone"), 0)
end)

-- ---------------------------------------------------------------- 贴顶 / 原生全屏座板（黑盒 16:14Z c0adc2c7 未通过）
-- 座板贴着屏幕上沿时，坐着的窗口顶边在屏幕可见区上沿之外（贴顶 y=-16、全屏 y=-55，可见区上沿 = 菜单栏下沿）。
-- 渲染器摆窗时 AppKit 把面板推到可见区上沿，再把人物框往上挪回去对准按下点（app.rs layout 的 pinned 那段），
-- 被拎起的姿势头顶在人物框顶边附近，于是头顶被面板顶边平直截断。Lua 的窗口框要如实说她在哪：
-- 拎起时把窗口顶边缓缓放回可见区上沿（liftSink 秒，缓动），不一帧跳下去，也不一直留在屏幕外。
local TOP_OUT = 66                                     -- 贴顶座板：窗口顶边在可见区上沿之外这么多点
local function seatedAtTop()                         -- 坐稳（和别的用例同一个搭法），再把可见区上沿拨到窗口顶边之下 TOP_OUT 点
  local a, b, c = seated()                           -- （真机：贴顶 / 原生全屏座板的窗口顶边是 -16.4 / -55.4，可见区上沿 30）
  scrTop = N.webview():frame().y + TOP_OUT
  return a, b, c
end
local function windowTops()                          -- 发给渲染器的窗口摆位里，followPointer 的那些的 y
  local o = {}
  for _, m in ipairs(sent) do if isWindow(m) then o[#o + 1] = m.y end end
  return o
end
local function tickSink(n)                           -- 假时钟走 n 个 1/60 秒，跑当下在跑的 1/60 秒计时器
  for _ = 1, n do
    T.fake.advance(1000 / 60)
    for _, t in ipairs(every) do
      if t.running and math.abs(t.sec - 1 / 60) < 1e-9 then t.fn() end
    end
  end
end

it("贴顶座板：窗口顶边在屏幕可见区之外，拎起后缓缓放回可见区上沿（头顶不被面板顶边截）", function()
  local base, full = seatedAtTop()
  local y0 = N.webview():frame().y
  ok(y0 < scrTop, "前提：坐稳后窗口顶边在可见区上沿之外：" .. tostring(y0))
  local f = N.webview():frame()
  local px, py = f.x + 100, f.y + 200
  sent = {}
  N.lift(px, py)
  ok(math.abs(N.webview():frame().y - y0) < 1e-6, "拎起那一帧不跳：窗口顶边还在原处")
  N._nativeMessage({ type = "sit", state = "out", ["transition"] = true })
  local prev, worst = y0, 0
  for i = 1, 40 do                                   -- 约 0.67 秒：过渡段 + 缓动
    N.lift(px + i, py)                               -- 水平拖，纵向不动
    tickSink(1)
    local y = N.webview():frame().y
    worst = math.max(worst, math.abs(y - prev)); prev = y
    if i == 22 then N._nativeMessage({ type = "lead", state = "bridged" }) end
  end
  local sink = scrTop - y0
  ok(worst <= sink / 10, "相邻两帧窗口顶边最多动总距离（" .. tostring(sink) .. "）的十分之一（不一帧跳下去）：" .. tostring(worst))
  ok(math.abs(N.webview():frame().y - scrTop) < 1e-6, "窗口顶边落到可见区上沿（面板不用被 AppKit 推）：" .. tostring(N.webview():frame().y))
  eq(N.webview():frame().h, base, "缩窗已做完")
  local tops = windowTops()
  for i = 1, #tops do ok(tops[i] >= y0 - 1e-6 and tops[i] <= scrTop + 1e-6, "每一条摆位都在原处和可见区上沿之间：" .. tostring(tops[i])) end
end)

it("贴顶座板拎起：sitDone 仍紧跟缩窗口，缩窗口时顶边不动（放回可见区不碰缩窗那一条）", function()
  local base, full = seatedAtTop()
  local f = N.webview():frame()
  local px, py = f.x + 100, f.y + 200
  N.lift(px, py)
  N._nativeMessage({ type = "sit", state = "out", ["transition"] = true })
  N.lift(px + 5, py)
  tickSink(5)                                        -- 缓动才走了一点
  eq(N.webview():frame().h, full, "过渡段没播完，窗口还伸着")
  sent = {}
  local topBefore = N.webview():frame().y
  N._nativeMessage({ type = "lead", state = "bridged" })
  local a, b = firstIndex(isSitDone), firstIndex(isWindow)
  ok(a and b and a < b, "先 sitDone 再摆窗口：" .. tostring(a) .. " " .. tostring(b))
  local win = sent[b]
  eq(win.h, base, "缩回没下伸的高度")
  ok(math.abs(win.y - topBefore) < 1e-6, "缩窗口那条的顶边就是当时的顶边：" .. tostring(win.y) .. " " .. tostring(topBefore))
  local before = N.webview():frame().y
  tickSink(1)
  ok(N.webview():frame().h == base, "之后窗口高度不再变")
  ok(N.webview():frame().y >= before, "缓动继续往下放，不往回走")
end)

it("普通窗沿座板（窗口顶边本来就在可见区里）：拎起、缓动计时器都不动窗口顶边", function()
  local base, full = seated()
  local y0 = N.webview():frame().y
  ok(y0 >= scrTop, "前提：窗口顶边在可见区里：" .. tostring(y0))
  local f = N.webview():frame()
  local px, py = f.x + 100, f.y + 200
  N.lift(px, py)
  N._nativeMessage({ type = "sit", state = "out", ["transition"] = true })
  for i = 1, 40 do
    N.lift(px + i, py)
    tickSink(1)
    ok(math.abs(N.webview():frame().y - y0) < 1e-6, "窗口顶边不变（第 " .. i .. " 帧）：" .. tostring(N.webview():frame().y))
  end
end)

it("贴顶座板拎起、缓动途中松手：缓动停掉，不再摆跟手窗口", function()
  local base = seatedAtTop()
  N.config.stand = false
  local f = N.webview():frame()
  local px, py = f.x + 100, f.y + 200
  N.lift(px, py)
  N._nativeMessage({ type = "sit", state = "out", ["transition"] = true })
  tickSink(3)
  N.drop(px, py)
  sent = {}
  tickSink(10)
  for _, m in ipairs(sent) do ok(not (isWindow(m) and m.followPointer), "松手以后不再有跟手窗口摆位") end
end)

-- ---------------------------------------------------------------- 贴顶 / 原生全屏座板松手回座（黑盒 16:52Z c0f6c623 未通过）
-- 拎起后窗口顶边被放回可见区上沿（下沉了 sinkY）。座位探测拿「被拎着的头顶」和窗口上沿比距离（窗下座位 22 点内才算），
-- 旧代码用已下沉的窗框算头顶：贴顶窗口（上沿在可见区下 9 点）头顶 = 可见区上沿，差 9 点，能回座；
-- 原生全屏的座位以物理屏幕上沿为准（比可见区上沿高 30 点，窗口行 y = 物理上沿），头顶 = 可见区上沿，差 30 点 > 22，探测不到、松手落 Dock。
-- 真机的松手走 dragTap 的 leftMouseUp，带鼠标坐标；也测一遍不带坐标的 N.drop()。
local function tickSeat(n)                             -- 假时钟走 n 个 1/60 秒：缓动计时器每步跑，1/30 秒的座位探测计时器隔一步跑
  for i = 1, n do
    T.fake.advance(1000 / 60)
    for _, t in ipairs(every) do
      if t.running and (math.abs(t.sec - 1 / 60) < 1e-9 or (i % 2 == 0 and math.abs(t.sec - 1 / 30) < 1e-9)) then t.fn() end
    end
  end
end
local WIN_ID = 99
-- geo.sink：窗口顶边在可见区上沿之外多少点（贴顶 46、全屏 85）；geo.fullscreen：窗口行铺满物理屏幕，物理上沿比可见区上沿高 30 点
-- 返回松手后的 N.ground()、松手有没有报错
local function dragSeatDrop(geo, withCoords)
  seated()
  local y0 = N.webview():frame().y
  scrTop = y0 + geo.sink
  local row
  if geo.fullscreen then
    local fullTop = scrTop - 30
    SCR.fullFrame = function() return { x = 0, y = fullTop, w = 1512, h = 978 } end
    row = { X = 0, Y = fullTop, Width = 1512, Height = 978 }
  else
    row = { X = N.webview():frame().x - 400, Y = scrTop + 9, Width = 1000, Height = 900 }
  end
  winRows = { { kCGWindowNumber = WIN_ID, kCGWindowOwnerPID = 501, kCGWindowBounds = row } }
  local win = { id = function() return WIN_ID end, frame = function() return { x = row.X, y = row.Y, w = row.Width, h = row.Height } end,
    application = function() return { bundleID = function() return "com.example.y" end } end,
    isFullScreen = function() return geo.fullscreen == true end, isMinimized = function() return false end,
    isStandard = function() return geo.fullscreen ~= true end }
  local oldLookup, oldQuery, queries = N.winById, N.native.dragWindows, {}
  N.winById = function(id) if id == WIN_ID then return win end end
  N.native.dragWindows = function(cb) queries[#queries + 1] = cb; return true end
  N.debug.enable("扶边坐", true)
  N.config.stand = true
  local f = N.webview():frame()
  local px, py = f.x + 100, f.y + 200
  N.lift(px, py, true)
  ok(#queries == 1, "前提：拎起时请求了窗口几何")
  N._nativeMessage({ type = "sit", state = "out", ["transition"] = true })
  for i = 1, 40 do                                     -- 约 0.67 秒：过渡段 + 缓动；水平拖，纵向不动
    N.lift(px + i, py)
    tickSeat(1)
    if i == 3 then queries[1](winRows) end
    if i == 22 then N._nativeMessage({ type = "lead", state = "bridged" }) end
  end
  px = px + 40
  tickSeat(24)                                         -- 手停住 0.4 秒：候选确认满 0.15 秒
  local sunk = math.abs(N.webview():frame().y - scrTop) < 1e-6
  local okD, errD
  if withCoords then okD, errD = pcall(N.drop, px, py) else okD, errD = pcall(N.drop) end
  local g = N.ground()
  N.winById, N.native.dragWindows = oldLookup, oldQuery
  ok(sunk, "前提：松手前窗口顶边已经放回可见区上沿")
  return g, okD, errD
end
local function seatedByDrop(label, geo, withCoords)
  it(label, function()
    local g, okD, errD = dragSeatDrop(geo, withCoords)
    ok(g.seatedByDrag and g.id == WIN_ID, "松手回座（落在窗口 " .. WIN_ID .. " 的座板上）：ground=" .. tostring(g.kind) .. " id=" .. tostring(g.id)
      .. (okD and "" or ("；松手报错：" .. tostring(errD))))
    ok(g.fullscreen == (geo.fullscreen == true), "ground().fullscreen 如实说是不是原生全屏座板：" .. tostring(g.fullscreen))
  end)
end
T.section("PRO-563 拎起后松手回座：坐席探测不被下沉带偏")
seatedByDrop("贴顶座板（窗口上沿在可见区下 9 点）拎起、鼠标位置松手：回座", { sink = 46 }, true)
seatedByDrop("贴顶座板拎起、不带坐标松手：回座", { sink = 46 }, false)
seatedByDrop("原生全屏座板（物理上沿比可见区上沿高 30 点）拎起、鼠标位置松手：回座", { sink = 85, fullscreen = true }, true)
seatedByDrop("原生全屏座板拎起、不带坐标松手：回座", { sink = 85, fullscreen = true }, false)

-- ---------------------------------------------------------------- PRO-681：拎起下沉以后不回座，直接松手落到别处
-- 全屏座板拎起后窗框下沉了 sinkY（这里 85 点）。松手时站上别的窗口、落地用的是下沉后的窗框，也就是她在屏幕上的位置；
-- 这和坐席探测（用没下沉的窗框，见上一节）不一样。这两条在改动前的代码上就通过：补的是之前没覆盖的路径。
local SINK = 85
local function liftedAndSunk()
  seated()
  scrTop = N.webview():frame().y + SINK
  N.config.stand = true
  local f = N.webview():frame()
  local px, py = f.x + 100, f.y + 200
  N.lift(px, py)
  N._nativeMessage({ type = "sit", state = "out", ["transition"] = true })
  tickSink(30)
  N._nativeMessage({ type = "lead", state = "bridged" })
  local g = N.webview():frame()
  ok(math.abs(g.y - scrTop) < 1e-6, "前提：窗口顶边已经下沉到可见区上沿：" .. tostring(g.y))
  return px, py, g
end

T.section("PRO-681 拎起下沉后松手落到别处：按屏幕上看到的位置算")

it("下沉后松手，脚下 10 点处有别的窗口上沿：站上去（按下沉前的位置算会差 95 点、接不住）", function()
  local px, py, g = liftedAndSunk()
  local foot = math.floor(N.config.footPad * N.scale() + 0.5)
  local feet = g.y + g.h                                  -- 缩窗以后窗框底就是她框底
  local row = { X = g.x - 400, Y = feet + 10 - foot, Width = 1000, Height = 300 }
  winRows = { { kCGWindowNumber = WIN_ID, kCGWindowOwnerPID = 501, kCGWindowBounds = row } }
  local win = { id = function() return WIN_ID end, frame = function() return { x = row.X, y = row.Y, w = row.Width, h = row.Height } end,
    application = function() return { bundleID = function() return "com.example.y" end } end,
    isFullScreen = function() return false end, isMinimized = function() return false end, isStandard = function() return true end }
  local oldLookup = N.winById
  N.winById = function(id) if id == WIN_ID then return win end end
  local okD, errD = pcall(N.drop, px, py)
  local gr = N.ground()
  N.winById = oldLookup
  ok(okD, "松手不报错：" .. tostring(errD))
  eq(gr.kind, "window", "站到窗口上")
  eq(gr.id, WIN_ID)
  ok(math.abs(N.webview():frame().y + N.webview():frame().h - (row.Y + foot)) < 1e-6, "脚踩在那个窗口的上沿")
end)

it("下沉后松手，脚下没有窗口：从屏幕上的位置开始往下掉（不先跳回下沉前的高处），落到 Dock", function()
  local px, py, g = liftedAndSunk()
  winRows = {}
  local okD, errD = pcall(N.drop, px, py)
  ok(okD, "松手不报错：" .. tostring(errD))
  eq(N.ground().kind, "air", "开始往下掉")
  tickSink(1)
  local y = N.webview():frame().y
  ok(y >= g.y - 1e-6 and y - g.y < 5, "第一帧接着松手时的位置往下：" .. tostring(g.y) .. " → " .. tostring(y))
  tickSink(300)
  eq(N.ground().kind, "dock", "落到 Dock 上沿")
end)

N.stop()
T.section("PRO-667 坐着回应听歌：在坐姿里晃脚，不起身")

local SEAT_CAPS = { ["actions"] = { "点头", "坐沿晃脚" }, ["poses"] = { "候命", "坐窗口边沿" }, ["walk"] = { "right", "left" } }
-- fromDrag 只有拖放那条路（landInSeat）会设，这里直接改调试入口交出来的坐姿状态
local function dragSeated()
  seated(SEAT_CAPS)
  N.debug.status().sit.fromDrag = true
  N._nativeMessage({ type = "sit", state = "settled" })
  N._nativeMessage({ type = "presentation", visible = true })
  sent = {}
end

it("拖到窗沿坐稳：发「坐沿晃脚」（带 idle），还坐着，不发起身、不发反馈", function()
  dragSeated()
  ok(N.calm(), "坐稳时算闲着")
  ok(N.seatReact("坐沿晃脚"))
  local g = calls("gesture")
  eq(#g, 1)
  eq(g[1].kind, "坐沿晃脚")
  eq(g[1].idle, true)
  ok(N.sitting(), "还坐着")
  eq(#calls("sit"), 0, "没叫起身")
  eq(#calls("feedback"), 0)
end)

it("关了日常小动作也回应（听歌反应不是日常小动作）", function()
  dragSeated()
  local was = N.config.daily
  N.config.daily = false
  local done = N.seatReact("坐沿晃脚")
  N.config.daily = was
  ok(done)
end)

it("还没坐稳、她自己坐下的、包里没有这个动作：不做", function()
  seated(SEAT_CAPS)
  N._nativeMessage({ type = "presentation", visible = true })
  sent = {}
  eq(N.seatReact("坐沿晃脚"), false, "自己坐下的")
  N.debug.status().sit.fromDrag = true
  eq(N.seatReact("坐沿晃脚"), false, "还没坐稳")
  dragSeated()
  eq(N.seatReact("坐沿换手"), false, "包里没有")
  eq(#calls("gesture"), 0)
end)

T.done()
