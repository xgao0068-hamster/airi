-- 去网页联调（离线）：真的 natsume.lua（假 hs）↔ 外壳小桥（engine/core 的 bin/shell_bridge，里面是真的 natsume_core::shell + 引擎 + 0.3.8 包）。
-- 套接字换成两条 FIFO；时间由这里一帧一帧往前拨（Lua 的计时器、渲染器的帧一起走）。覆盖真桌面上出过问题的路：走到中间再躲边、扶边坐。
-- 没编小桥或本机没有骨骼包（云端）时跳过。注意：会改全局 hs.*，只能在系统 lua + 假 hs 里跑（test/run.sh）。
local T = dofile((debug.getinfo(1, "S").source:match("^@(.*/)") or "./") .. "../../test/framework.lua")
local it, eq, ok, same = T.it, T.eq, T.ok, T.same

local CORE = T.root .. "/../engine/core"
local BR = CORE .. "/target/release/shell_bridge"
local config = assert(io.open(T.root .. "/plugins/natsume/natsume.lua", "r"))
local packPath = assert(config:read("*a"):match('modulePack%s*=%s*"([^"]+)"'))
config:close()
local PACK = os.getenv("NATSUME_PACK") or (T.root .. "/../语音助手/" .. packPath)
local function exists(p) local f = io.open(p, "r"); if f then f:close(); return true end; return false end
if not (exists(BR) and exists(PACK)) then
  print("  （跳过：没有 " .. (exists(BR) and PACK or BR) .. "）")
  T.done()
  return
end

-- ---------------------------------------------------------------- 小桥
local IN, OUT = T.tmp .. "/br-in", T.tmp .. "/br-out"
os.execute("mkfifo '" .. IN .. "' '" .. OUT .. "'")
local P = T.root .. "/plugins/natsume/"
-- NATSUME_BRIDGE_FRAMES=1：小桥每帧另写一行 __frame（段名、时刻、view、人物外框），落地对齐那几条用（call 里截下，不交给 Lua）
os.execute(string.format("NATSUME_BRIDGE_FRAMES=1 '%s' '%s' '%s' '%s' '%s' < '%s' > '%s' 2>/dev/null &", BR, CORE .. "/shell.json", PACK, P .. "enabled.json", P .. "feedback-table.json", IN, OUT))
local win = assert(io.open(IN, "w"))
local rout = assert(io.open(OUT, "r"))
local lastFrame = nil      -- 引擎最近一帧画的是什么（{name, t, view, bbox}）
local function call(t)
  win:write(hs.json.encode(t) .. "\n"); win:flush()
  local got = {}
  for line in rout:lines() do
    if line == '{"type":"__end"}' then break end
    if line:sub(1, 18) == '{"type":"__frame",' then lastFrame = hs.json.decode(line) else got[#got + 1] = line end
  end
  return got
end

-- ---------------------------------------------------------------- 假时间（Lua 计时器按到期时刻跑）
local NOW = 0
local timers = {}
local function addTimer(sec, fn, every)
  local t = { due = NOW + sec * 1000, sec = sec, fn = fn, every = every, running = true }
  function t:stop() self.running = false; return self end
  function t:start() self.running = true; return self end
  timers[#timers + 1] = t
  return t
end
hs.timer.doAfter = function(sec, fn) return addTimer(sec, fn, false) end
hs.timer.doEvery = function(sec, fn) return addTimer(sec, fn, true) end
hs.timer.absoluteTime = function() return math.floor(NOW * 1e6) end
hs.timer.secondsSinceEpoch = function() return 1.7e9 + NOW / 1000 end

-- 渲染器发来的行：攒着，下一帧开头交给 Lua（真机上是下一轮 runloop）
local pasteWire, enrichPaste = nil, false
local function receiveLine(line)
  if not pasteWire then return line end
  local msg = hs.json.decode(line)
  if msg and msg.type == "pasteCard" then
    pasteWire[#pasteWire + 1] = msg
    if msg.state == "ready" and enrichPaste then
      msg.png = "data:image/png;base64,fixture"
      return hs.json.encode(msg)
    end
  end
  return line
end
local inbox, sock = {}, nil
hs.socket = { new = function()
  local s = {}
  function s:setCallback(fn) self.cb = fn; return self end
  function s:connect(_, fn) fn(); return self end
  function s:read() return self end
  function s:disconnect() return self end
  function s:write(line)
    for l in line:gmatch("[^\n]+") do for _, r in ipairs(call(hs.json.decode(l) or {})) do inbox[#inbox + 1] = receiveLine(r) end end
    return self
  end
  sock = s
  return s
end }
local realAttr = hs.fs.attributes
hs.fs.attributes = function(p, what)
  if tostring(p):match("^/tmp/natsume%-render") then return what and "file" or { mode = "file" } end
  if tostring(p):match("natsume%-render$") then return "file" end
  return realAttr(p, what)
end

local STEP = 1000 / 60
local function advance(ms)
  local stop = NOW + ms
  while NOW < stop do
    NOW = NOW + STEP
    if #inbox > 0 and sock and sock.cb then
      local batch = inbox; inbox = {}
      sock.cb(table.concat(batch, "\n") .. "\n")
    end
    local due = {}
    for _, t in ipairs(timers) do if t.running and t.due <= NOW + 1e-6 then due[#due + 1] = t end end
    table.sort(due, function(a, b) return a.due < b.due end)
    for _, t in ipairs(due) do
      if t.every then t.due = t.due + t.sec * 1000 else t.running = false end
      t.fn()
    end
    for _, r in ipairs(call({ type = "tick", t = NOW })) do inbox[#inbox + 1] = receiveLine(r) end
  end
end
local function probe() local r = call({ type = "__probe" }); for _, l in ipairs(r) do local m = hs.json.decode(l); if m and m.type == "__probe" then return m end end end

-- ---------------------------------------------------------------- 假桌面（同 shell_spec.lua）
local function stub() local o = {}; return setmetatable(o, { __index = function() return function() return o end end }) end
local screenChanged
local SCR = { getUUID = function() return "S1" end, frame = function() return { x = 0, y = 34, w = 1512, h = 948 } end, name = function() return "屏" end }
local canvases = {}
local function newCanvas(f)
  local c = { shown = false, f = f }
  function c:level() return self end
  function c:behaviorAsLabels(labels) self.behaviors = labels; return self end
  function c:frame(frame) if frame then self.f = frame; return self end; return self.f end
  function c:show() self.shown = true; return self end
  function c:hide() self.shown = false; return self end
  c.delete = c.hide
  canvases[#canvases + 1] = c
  return c
end
hs.canvas = { windowLevels = { desktopIcon = 2, floating = 3, overlay = 102, popUpMenu = 101 }, new = newCanvas }
hs.screen = { find = function() return SCR end, primaryScreen = function() return SCR end, allScreens = function() return { SCR } end, watcher = { new = function(callback) screenChanged = callback; return stub() end } }
hs.distributednotifications = { new = function() return stub() end }
hs.host = { interfaceStyle = function() return "Dark" end, idleTime = function() return 5 end }
hs.mouse = { absolutePosition = function() return { x = 0, y = 0 } end, getCurrentScreen = function() return SCR end }
hs.window = { focusedWindow = function() return nil end, list = function() return {} end, get = function() return nil end, orderedWindows = function() return {} end }
hs.geometry = { rect = function(x, y, w, h) return { x = x, y = y, w = w, h = h } end }
hs.eventtap.doubleClickInterval = function() return 0.4 end
hs.application.applicationForPID = function() return nil end
hs.processInfo = hs.processInfo or { processID = 1 }

local N = require("plugins.natsume.natsume")
local handlers, bus = {}, {}   -- 总线：natsume.lua 听的（launcher.show……）记下来，测试里自己调；发出去的记在 bus
local ctx = { on = function(ev, fn) handlers[ev] = fn end, emit = function(ev, ...) bus[#bus + 1] = { ev, ... } end, use = function() return nil end }
local K = 1.75

N.voice.warm = function() end            -- 预合成台词不跑（要真声音服务）
N.voice.say = function(_, onStart) if onStart then onStart(nil) end end

local function boot()
  hs.settings.set("zhimo.natsume.scale", K)
  -- 闲时托腮 / 日常小动作别在联调中间插进来（假时间一路往前拨，30–90 秒一次的闲时计时器会到点）
  N.start({ nativeBin = "/x/natsume-render", shellConfig = CORE .. "/shell.json", idle = { 3600, 3600 } }, ctx)
  advance(600)
end

T.section("去网页联调：natsume.lua ↔ 真外壳（小桥）")

it("就绪：窗代理摆好，引擎能力到了", function()
  boot()
  ok(N.webview().isShellWindow, "夏目窗口是窗代理")
  ok(N.engine(), "引擎就绪")
  ok(N.webview():frame().w > 0)
end)

-- #171 第 3 组（11-30）：⌘空格呼出只抬眼、安静等你选（react listen 带 quiet、被叫快路），不行正式提裙礼（「正式提裙礼留给主动叫她和打招呼」）；
-- 启动器的事件带第几次呼出，这一轮做成了只点一次头。看引擎的接口状态（小桥 __probe 的 engine）
local function eng() local p = probe(); return p.engine or {}, p.snap or {}, p.page or {} end
local function busSaw(ev, kind) for _, b in ipairs(bus) do if b[1] == ev and b[2] == kind then return true end end; return false end

-- 一帧一帧往前拨，直到引擎在做 name 动作（或不在做任何动作：name = false）；返回用了多少毫秒，超过 max 返回 nil
local function untilAct(name, max)
  local t = 0
  while t <= max do
    local a = eng()["actions"]
    if (name and a == name) or (name == false and a == nil) then return t end
    advance(STEP); t = t + STEP
  end
end
-- 往前拨这么久，数引擎新开始做 name 动作几次（一开头已经在做的那次不算）
local function countAct(name, ms)
  local n, was, t = 0, eng()["actions"] == name, 0
  while t <= ms do
    local now = eng()["actions"] == name
    if now and not was then n = n + 1 end
    was = now
    advance(STEP); t = t + STEP
  end
  return n
end
-- 一帧一帧往前拨，直到实际画到安静倾听停住（静 + 交互「等你输入」开着：姿势.等你输入.停住，P08，⌘空格用）；返回用了多少毫秒和段序，超过 max 毫秒返回 nil
local function untilListen(max)
  local t0, seen = NOW, {}
  while NOW - t0 < max do
    advance(STEP)
    local nm = lastFrame and lastFrame.name or ""
    if seen[#seen] ~= nm then seen[#seen + 1] = nm end
    if nm:find("等你输入.停住", 1, true) then return NOW - t0, table.concat(seen, " → ") end
  end
  return nil, table.concat(seen, " → ")
end

it("启动器（她在候命）：呼出 0.5 秒内停在等你输入（安静倾听）、不行礼、不出气泡；开着一直浮着；收起回候命，过 backDelay 退回", function()
  hs.settings.set("zhimo.natsume.scale", K)
  bus = {}
  handlers["launcher.show"]({}, 1)
  local t0, seen = untilListen(500)
  print(string.format("    候命 → 等你输入停住 %.0f 毫秒；段序 %s", t0 or -1, seen))
  ok(t0, "0.5 秒内停在等你输入")
  local _, sn = eng()
  eq(sn["target"], "listen"); eq(sn["still"], true, "安静倾听")
  local _, _, pg = eng()
  ok(not pg["bubble"], "不出气泡：" .. tostring(pg["sentence"]))
  ok(busSaw("natsume.react", "listen"), "总线照旧发 listen")
  advance(6000)                                   -- 状态机早稳了：启动器开着就一直浮着，不退、不托腮
  ok(not N.calm(), "启动器开着一直浮在前面")
  eq(eng()["actions"], nil, "一直没行礼")
  handlers["launcher.hide"](1)
  advance(500)
  ok(busSaw("natsume.react", "cancel"), "收起没选东西：react cancel 收眼")
  advance(1500)
  local e, s = eng()
  eq(s["state"], "wait"); eq(e["poses"], "候命")
  advance(3500)
  ok(N.calm(), "收起后过 backDelay 退回桌面层")
end)

it("启动器（她在托腮、核对账单）：0.5 秒内停在等你输入，不行礼", function()
  hs.settings.set("zhimo.natsume.scale", K)
  advance(3000)
  N.react("idle")                                 -- 闲时托腮（自动待机，停 4 秒回候命）
  advance(2000)
  eq(eng()["poses"], "托腮")
  handlers["launcher.show"]({}, 2)
  local t0, seen = untilListen(500)
  print(string.format("    托腮 → 等你输入停住 %.0f 毫秒；段序 %s", t0 or -1, seen))
  ok(t0, "托腮 → 等你输入 0.5 秒内")
  handlers["launcher.hide"](2); advance(2000)
  N.turn("listen_start"); advance(1500)
  N.turn("listen_end"); advance(300); N.turn("task_started"); advance(3000)
  eq(eng()["poses"], "核对账单")
  handlers["launcher.show"]({}, 3)
  t0, seen = untilListen(500)
  print(string.format("    核对账单 → 等你输入停住 %.0f 毫秒；段序 %s", t0 or -1, seen))
  ok(t0, "核对账单 → 等你输入 0.5 秒内")
  handlers["launcher.hide"](3); advance(2000)
  eq(select(2, eng())["state"], "wait")
end)

it("启动器：选了应用（这一轮的 done，再来一次也一样）只点一次头、出「打开 A 了。」，之后回候命", function()
  hs.settings.set("zhimo.natsume.scale", K)
  advance(11000)                                  -- 反馈表同一条 10 秒内不重播
  handlers["launcher.show"]({}, 4)
  advance(400)
  handlers["launcher.hide"](4)
  handlers["launcher.done"]("打开 A 了。", 4)
  handlers["launcher.done"]("打开 A 了。", 4)
  local t = untilAct("点头", 800)
  ok(t, "点头")
  local _, s, pg = eng()
  eq(s["target"], "success")
  eq(pg["sentence"], "打开 A 了。")
  eq(countAct("点头", 4000), 0, "只点一次")
  eq(select(2, eng())["state"], "wait")
end)

it("启动器：已经收眼才到的回执、呼出新一轮后上一轮的回执，都不点头", function()
  hs.settings.set("zhimo.natsume.scale", K)
  advance(11000)
  handlers["launcher.show"]({}, 5)
  advance(400)
  handlers["launcher.hide"](5)
  advance(1000)                                   -- 过了 cancelDelay：收眼了
  handlers["launcher.done"]("打开 冷应用 了。", 5)
  eq(countAct("点头", 2000), 0, "迟到的回执不点头")
  handlers["launcher.show"]({}, 6)
  advance(300)
  handlers["launcher.hide"](6)
  handlers["launcher.show"]({}, 7)
  handlers["launcher.done"]("打开 旧的 了。", 6)
  eq(countAct("点头", 1500), 0, "上一轮的回执不接到新一轮")
  eq(select(2, eng())["state"], "listen", "新一轮照旧等你选")
  handlers["launcher.hide"](7); advance(1500)
  eq(select(2, eng())["state"], "wait")
end)

it("启动器：语音带出来的呼出（叫夏目的命令屏）照旧 listen + 轻提裙边", function()
  hs.settings.set("zhimo.natsume.scale", K)
  advance(4000)
  handlers["launcher.show"]({ voice = { state = "ack" } }, 8)
  advance(1500)
  local e, s = eng()
  eq(s["state"], "listen")
  eq(e["poses"], "轻提裙边")
  eq(e["actions"], nil)
  handlers["launcher.hide"](8)
  advance(1500)
  eq(select(2, eng())["state"], "wait")
end)

it("夏目命令从总线进入，完成操作并实际播出对应反馈", function()
  for _, case in ipairs({ { "top", "手放胸口" }, { "desktop", "背手" },
      { "bigger", "抬头" }, { "smaller", "低头" }, { "reset", "点头" } }) do
    advance(11000)
    local before = N.scale()
    handlers["natsume.command"](case[1])
    ok(untilAct(case[2], 700), case[1] .. " 应播 " .. case[2])
    if case[1] == "top" or case[1] == "desktop" then eq(N.mode(), case[1]) end
    if case[1] == "bigger" then ok(N.scale() > before) end
    if case[1] == "smaller" then ok(N.scale() < before) end
    if case[1] == "reset" then eq(N.scale(), N.config.scale.default) end
  end
  N.setScale(K)
  advance(4000)
end)

-- 12-07（PRO-590）旧代码上显示着收到 show 也挥手说「……来了。」，前半条失败
it("show：已经显示着不说话、不挥手；藏着时叫出来挥手", function()
  advance(11000)
  ok(not hs.settings.get("zhimo.natsume.hidden"))
  local said = #bus
  handlers["natsume.command"]("show")
  ok(not untilAct("挥手", 700), "显示着收到 show 不该挥手")
  for i = said + 1, #bus do ok(bus[i][1] ~= "natsume.react", "显示着收到 show 不该发 natsume.react") end
  handlers["natsume.command"]("hide")
  ok(hs.settings.get("zhimo.natsume.hidden"))
  advance(2000)
  handlers["natsume.command"]("show")
  ok(not hs.settings.get("zhimo.natsume.hidden"))
  ok(untilAct("挥手", 700), "藏着时 show 应播挥手")
  advance(4000)
end)

it("行礼中要求静音：立即停声，礼后手指到唇前；出声时放下手，回候命后再出声用试声动作", function()
  advance(3000)
  handlers["natsume.command"]("gesture:示意")    -- 正式提裙礼（#171 起启动器不行，点名还能做）
  ok(untilAct("示意", 700))
  advance(350)
  handlers["natsume.command"]("mute")
  ok(N.muted())
  local clips = {}
  local function awaitClip(name, ms)
    local endAt = NOW + ms
    repeat
      advance(STEP)
      if clips[#clips] ~= lastFrame.name then clips[#clips + 1] = lastFrame.name end
      if lastFrame.name == name then return true end
    until NOW >= endAt
    return false
  end
  local held = awaitClip("姿势.唇前静音.停住", 3500)
  ok(held, "礼后确实举指并到达唇前，实播 " .. table.concat(clips, " → "))
  handlers["natsume.command"]("unmute")
  ok(not N.muted())
  ok(awaitClip("姿势.唇前静音.退出", 400), "从当前唇前手位放下")
  for _ = 1, 110 do advance(STEP); eq(eng()["actions"], nil, "放手后不重复试声") end
  handlers["natsume.command"]("mute")
  ok(awaitClip("姿势.唇前静音.停住", 2000))
  advance(4000)
  eq(eng()["poses"], "候命", "静音持续，手已自然放下")
  ok(N.muted())
  handlers["natsume.command"]("unmute")
  ok(untilAct("取消静音", 600), "候命时轻张口试声")
  advance(3500)
end)

it("走到中间再躲右边：窗口滑到屏幕右边、躲好以后她留在那里", function()
  hs.settings.set("zhimo.natsume.scale", K)   -- T.it 之间假 hs 的设置会清掉
  N.debug.enable("躲边", true)
  N.walk("left", 2500)
  advance(7000)
  local mid = N.where().x
  ok(mid < 1300, "走到了中间 " .. mid)
  local p0 = probe()
  print(string.format("    走完：Lua x=%.2f 外壳 位=%s 左=%s", mid, tostring(p0.page["bit"]), tostring(p0.snap["rootX"])))
  local okE, why = N.debug.edge("right")
  ok(okE, "开始躲：" .. tostring(why))
  -- 窗口往屏幕边滑的那 0.3 秒里页面报一次快照（真桌面上是眨眼）：走完路后外壳的 位（放窗取两位小数）和 左 差一点点，
  -- 这一报会带旧位置的 pos 过来（11-12 真桌面：窗口没到边、躲在半空）
  advance(100)
  if not os.getenv("NO_POKE") then N.face(nil) end
  advance(4900)
  local hid, side = N.edgeHidden()
  ok(hid, "躲着")
  local bw = math.ceil(118 * N.scale())   -- T.it 之间假 hs 的设置会清掉，倍数回到默认
  local f, x = N.webview():frame(), N.where().x
  ok(x > 1512 - bw - 10, string.format("人物框贴到了屏幕右边：x=%.1f（走完在 %.1f）", x, mid))
  ok(math.abs(f.x - x) < 1, string.format("窗口跟着人物框：%.1f / %.1f", f.x, x))
  local p = probe()
  ok(math.abs(p.page["bit"] * N.scale() - x) < 1, string.format("外壳的位 %.2f 和 Lua 的 x 对得上", p.page["bit"]))
  N.debug.edge(false)
  advance(5000)
  ok(not N.edgeHidden())
  ok(math.abs(N.where().x - x) < 1, "出来后留在屏幕边上")
end)

it("站在窗口上扶边坐：窗口往下伸、外壳钉住画面；站起来缩回", function()
  hs.settings.set("zhimo.natsume.scale", K)
  local WF = { x = 400, y = 500, w = 800, h = 400 }
  local win = { id = function() return 77 end, frame = function() return WF end, isStandard = function() return true end,
    isFullScreen = function() return false end, isMinimized = function() return false end,
    application = function() return { bundleID = function() return "com.test" end } end }
  hs.window.list = function() return { { kCGWindowNumber = 77, kCGWindowLayer = 0, kCGWindowAlpha = 1 } } end
  N.winById = function() return win end
  local okS, why = N.standOn(win, 600)
  ok(okS, "站上窗口：" .. tostring(why))
  advance(1500)
  eq(N.ground().kind, "window")
  local f0 = N.webview():frame()
  local okD, why2 = N.debug.sit(true)
  ok(okD, "开始坐：" .. tostring(why2))
  advance(300)
  local f1 = N.webview():frame()
  ok(f1.h > f0.h, string.format("窗口往下伸：%.1f → %.1f", f0.h, f1.h))
  eq(f1.y, f0.y, "窗口顶不动")
  local p = probe()
  ok(p.view:match("sit_pinned: true"), "外壳钉住画面：" .. p.view)
  ok(p.view:match("sit_ext: [1-9]"), "外壳给出下伸量")
  advance(4000)
  ok(N.sitting())
  N.debug.sit(false)
  advance(5000)
  ok(not N.sitting(), "站起来了")
  local f2 = N.webview():frame()
  eq(f2.h, f0.h, "窗口缩回")
  ok(probe().view:match("sit_pinned: false"))
end)


-- 11-12 用户：「现在没有落地动作了」「被抛出下落的时候也要有中间动作」。原因：落到 Dock 上沿时 placeAt → world，
-- 引擎的 world 把「窗口悬空」覆盖清成候命，紧跟的 air off 没有退出可播（3.2.37 的 world 不清覆盖）
local function watchAir(ms, every)
  local seen = {}
  local stop = NOW + ms
  while NOW < stop do
    advance(every or 50)
    local i = probe().iface or {}
    seen[#seen + 1] = { t = NOW, ground = N.ground().kind, cover = i["override"], pose = i["poses"], playing = i["playing"] }
  end
  return seen
end
local function any(seen, f) for _, s in ipairs(seen) do if f(s) then return s end end end

it("从窗口上掉下去：下落全程悬空（停住段），落到 Dock 上沿播着地蹲稳再回候命", function()
  hs.settings.set("zhimo.natsume.scale", K)
  local WF = { x = 400, y = 300, w = 800, h = 400 }
  local win = { id = function() return 78 end, frame = function() return WF end, isStandard = function() return true end,
    isFullScreen = function() return false end, isMinimized = function() return false end,
    application = function() return { bundleID = function() return "com.test" end } end }
  hs.window.list = function() return { { kCGWindowNumber = 78, kCGWindowLayer = 0, kCGWindowAlpha = 1 } } end
  N.winById = function() return win end
  ok(N.standOn(win, 600))
  advance(1500)
  eq(N.ground().kind, "window")
  hs.window.list = function() return {} end       -- 窗口关了
  N.winById = function() return nil end
  N.fall(0, 0)
  local seen = watchAir(2500)
  local mid = any(seen, function(s) return s.ground == "air" end)
  ok(mid, "有下落过程")
  ok(not any(seen, function(s) return s.ground == "air" and not (s.cover == "air" and s.pose == "窗口悬空") end), "下落全程在悬空里")
  local landed = any(seen, function(s) return s.ground == "dock" end)
  ok(landed, "落到了 Dock 上沿")
  ok(any(seen, function(s) return s.ground == "dock" and s.cover == "air" and s.playing end), "落地后在播悬空的退出（着地蹲稳），没被 world 清掉")
  local last = seen[#seen]
  ok(last.cover == nil and last.pose == "候命", "最后回到候命：" .. tostring(last.cover) .. " " .. tostring(last.pose))
end)

it("拎起来（没开牵光标）：拎着就悬空，松手掉下去落地播着地蹲稳", function()
  hs.settings.set("zhimo.natsume.scale", K)
  hs.window.list = function() return {} end
  N.debug.enable("牵光标", false)                 -- 11-12 用户在 enabled.json 打开了牵光标：这条测「没开」那条路，临时关掉
  local f = N.webview():frame()
  N.lift(f.x + 50, f.y + f.h - 40)
  advance(100)
  N.lift(f.x + 50, 300)
  local held = watchAir(600)
  ok(not any(held, function(s) return not (s.cover == "air" and s.pose == "窗口悬空") end), "拎着时一直悬空")
  N.drop(f.x + 50, 300)
  local seen = watchAir(2500)
  ok(any(seen, function(s) return s.ground == "dock" and s.cover == "air" and s.playing end), "落地播着地蹲稳")
  local last = seen[#seen]
  ok(last.cover == nil and last.pose == "候命", "回到候命")
  N.debug.enable("牵光标", true)
end)

it("牵光标开着（被拎起）：拎着是被拎起，松手空中准备停住等落地，落到 Dock 上沿后理裙回候命（world 不打断）", function()
  hs.settings.set("zhimo.natsume.scale", K)
  hs.window.list = function() return {} end
  N.debug.enable("牵光标", true)
  local f = N.webview():frame()
  N.lift(f.x + 50, f.y + f.h - 40)
  advance(100)
  N.lift(f.x + 50, 300)
  local held = watchAir(1500)
  ok(held[#held].cover == "lead" and held[#held].pose == "被拎起", "拎着是被拎起：" .. tostring(held[#held].cover) .. " " .. tostring(held[#held].pose))
  N.drop(f.x + 50, 300)
  local seen = watchAir(3000)
  ok(any(seen, function(s) return s.ground == "dock" and s.cover == "lead" and s.playing end), "落地后接着播理裙")
  local last = seen[#seen]
  ok(last.cover == nil and last.pose == "候命", "回到候命：" .. tostring(last.cover) .. " " .. tostring(last.pose))
  N.debug.enable("牵光标", false)
end)


-- ---------------------------------------------------------------- 落地对齐（11-12 用户：「落地动作和落地不匹配，感觉是先落地，然后才播放了个不自然的落地动作」）
-- 每帧量两条线（屏幕点，y 向下）：物理脚 = 窗口里脚底根的屏幕 y（物理把窗口摆在哪）；画面脚 = 这一帧画出来的人最低点。
-- 着地（窗口不再动）那一刻两条要对上，之后画面脚不再离开地面（蹲稳时脚贴地）。LAND_DUMP=目录 时把曲线写成 CSV；
-- LAND_LEAD=0 时不提前发 air off、LAND_AHEAD=0 时牵光标不预报（修前的样子，对照用，对应的几条会不过）
if os.getenv("LAND_LEAD") then N.config.landLead = tonumber(os.getenv("LAND_LEAD")) end
if os.getenv("LAND_AHEAD") then N.config.leadAhead = tonumber(os.getenv("LAND_AHEAD")) end
-- HOP_CROUCH=0 HOP_WAIT=0 HOP_LEAD=0：跳窗口不等起跳蓄力、一开始就飞、到了才发 air off（修前的样子）
if os.getenv("HOP_CROUCH") then N.config.hopCrouch = tonumber(os.getenv("HOP_CROUCH")) end
if os.getenv("HOP_WAIT") then N.config.hopWait = tonumber(os.getenv("HOP_WAIT")) end
if os.getenv("HOP_LEAD") then N.config.hopLead = tonumber(os.getenv("HOP_LEAD")) end
-- 相邻两帧「画面脚 − 物理脚」最多变多少（1 倍点）：悬空开头以前一帧切过去，脚一下抬 2.4 点
local function maxStep(rows, i0, i1)
  local k, m = N.scale(), 0
  for i = math.max(2, i0), math.min(#rows, i1) do m = math.max(m, math.abs((rows[i].foot - rows[i].root) - (rows[i - 1].foot - rows[i - 1].root)) / k) end
  return m
end
-- kick：先采 3 帧（还站着），再调它开始（看开头那一下），然后接着采
local function footCurve(ms, tag, kick)
  local rows = {}
  local stop = NOW + ms
  local n = 0
  while NOW < stop do
    n = n + 1
    if kick and n == 4 then kick() end
    advance(STEP)
    local f, k = N.webview():frame(), N.scale()
    local v = lastFrame and lastFrame.view or {}
    local bh = math.ceil(141 * k)
    local root = f.y + f.h - bh + (tonumber(v.rootY) or 139) * k
    local foot = lastFrame and lastFrame.bbox and (root + lastFrame.bbox[4] / (tonumber(v.density) or 10.6) * k) or root
    rows[#rows + 1] = { t = NOW, bottom = f.y + f.h, root = root, foot = foot, name = lastFrame and lastFrame.name or "", ft = lastFrame and lastFrame.t or 0, ground = N.ground().kind }
  end
  -- 着地 = 窗口底最后一次变化之后的第一帧
  local land = #rows
  for i = #rows, 2, -1 do if math.abs(rows[i].bottom - rows[i - 1].bottom) > 0.01 then land = i; break end end
  local dir = os.getenv("LAND_DUMP")
  if dir then
    local fh = io.open(dir .. "/" .. tag .. ".csv", "w")
    fh:write("毫秒,窗口底,物理脚(脚底根),画面脚,画面脚-物理脚,段,段内毫秒,地面\n")
    for i, r in ipairs(rows) do
      fh:write(string.format("%.1f,%.2f,%.2f,%.2f,%.2f,%s,%.0f,%s%s\n", r.t - rows[1].t, r.bottom, r.root, r.foot, r.foot - r.root, r.name, r.ft, r.ground, i == land and ",着地" or ""))
    end
    fh:close()
  end
  return rows, land
end
local function checkLanding(rows, land, what)
  local k = N.scale()
  local r = rows[land]
  ok(land > 1 and land < #rows, what .. "：有下落、着地后还有采样")
  -- 着地那一帧：画面脚和物理脚差不到 0.6 点（1 倍）；修前悬空帧收着腿，脚高 2.4 点
  ok(math.abs(r.foot - r.root) <= 0.6 * k, string.format("%s：着地那帧画面脚 − 物理脚 = %.2f 点（%s %.0f 毫秒）", what, (r.foot - r.root) / k, r.name, r.ft))
  local worst = 0
  for i = land, #rows do worst = math.min(worst, rows[i].foot - rows[i].root) end
  ok(worst >= -0.6 * k, string.format("%s：着地后脚不离地（最高离地 %.2f 点）", what, -worst / k))
end

it("落地对齐：从窗口上掉到 Dock 上沿，着地那帧脚踩实，之后蹲稳脚贴地", function()
  hs.settings.set("zhimo.natsume.scale", K)
  local WF = { x = 400, y = 300, w = 800, h = 400 }
  local w = { id = function() return 79 end, frame = function() return WF end, isStandard = function() return true end,
    isFullScreen = function() return false end, isMinimized = function() return false end,
    application = function() return { bundleID = function() return "com.test" end } end }
  hs.window.list = function() return { { kCGWindowNumber = 79, kCGWindowLayer = 0, kCGWindowAlpha = 1 } } end
  N.winById = function() return w end
  ok(N.standOn(w, 600))
  advance(1500)
  hs.window.list = function() return {} end
  N.winById = function() return nil end
  local rows, land = footCurve(1800, "从窗口上掉", function() N.fall(0, 0) end)
  checkLanding(rows, land, "从窗口上掉")
  -- 悬空开头：约 150 毫秒缓过去，不是一帧切过去（11-12）
  local step = maxStep(rows, 1, 16)
  ok(step <= 0.8, string.format("掉落开头脚抬起是缓过去的：相邻两帧最多变 %.2f 点", step))
end)

it("落地对齐：从高处往上斜扔（没开牵光标那条路：悬空 → 着地蹲稳）", function()
  hs.settings.set("zhimo.natsume.scale", K)
  hs.window.list = function() return {} end
  advance(1500)
  local f = N.webview():frame()
  N.simulate({ x = f.x + 20, y = 250, vx = 500, vy = -900 }, nil, {}, nil, true)
  local rows, land = footCurve(2500, "从高处扔")
  checkLanding(rows, land, "从高处扔")
end)

it("落地对齐：拖起来松手（被拎起 → 空中准备停住等落地 → 着地理裙）", function()
  hs.settings.set("zhimo.natsume.scale", K)
  hs.window.list = function() return {} end
  N.debug.enable("牵光标", true)
  advance(1500)
  local f = N.webview():frame()
  N.lift(f.x + 50, f.y + f.h - 40)
  advance(100)
  hs.mouse.absolutePosition = function() return { x = f.x + 50, y = 250 } end   -- 抓牢后按鼠标位置对握点
  N.lift(f.x + 50, 250)
  advance(1500)
  N.drop(f.x + 50, 250)
  local rows, land = footCurve(2500, "拖起来松手")
  checkLanding(rows, land, "拖起来松手")
end)

-- 贴着 Dock 拖、松手只掉一小段（不到 350 毫秒的空中准备）：松手时预报 land{毫秒}，空中准备加速到着地那一刻播完
for _, case in ipairs({ { 760, "拖起来低处松手" }, { 820, "拖起来贴地松手" } }) do
  it("落地对齐：" .. case[2] .. "（掉得近，空中准备加速追上着地）", function()
    hs.settings.set("zhimo.natsume.scale", K)
    hs.window.list = function() return {} end
    N.debug.enable("牵光标", true)
    advance(1500)
    local f = N.webview():frame()
    N.lift(f.x + 50, f.y + f.h - 40)
    advance(100)
    hs.mouse.absolutePosition = function() return { x = f.x + 50, y = case[1] } end   -- 抓牢后按鼠标位置对握点
    N.lift(f.x + 50, case[1])
    advance(1500)
    N.drop(f.x + 50, case[1])
    local rows, land = footCurve(2000, case[2])
    print(string.format("    %s：松手到着地 %.0f 毫秒", case[2], rows[land].t - rows[1].t + STEP))
    checkLanding(rows, land, case[2])
  end)
end


-- 跳窗口对齐（11-12）：原地蹲满起跳蓄力（约 255 毫秒）脚离地那一刻窗口才起飞；落到另一个窗口上沿那一刻脚踩实
it("落地对齐：跳到旁边的窗口（原地蓄力再起飞，着地蹲稳对上落到上沿）", function()
  hs.settings.set("zhimo.natsume.scale", K)
  local function mk(id, F)
    return { id = function() return id end, frame = function() return F end, isStandard = function() return true end,
      isFullScreen = function() return false end, isMinimized = function() return false end,
      application = function() return { bundleID = function() return "com.test" end } end }
  end
  local A, B = mk(81, { x = 300, y = 600, w = 600, h = 300 }), mk(82, { x = 700, y = 450, w = 600, h = 400 })
  hs.window.list = function() return { { kCGWindowNumber = 82, kCGWindowLayer = 0, kCGWindowAlpha = 1 }, { kCGWindowNumber = 81, kCGWindowLayer = 0, kCGWindowAlpha = 1 } } end
  N.winById = function(id) return id == 81 and A or id == 82 and B or nil end
  ok(N.standOn(A, 500))
  advance(2000)
  ok(N.jumpTo(B, 800), "开始跳")
  local rows, land = footCurve(2000, "跳窗口")
  local off = 2
  while off <= #rows and math.abs(rows[off].bottom - rows[1].bottom) < 0.01 do off = off + 1 end
  ok(off <= #rows, "起飞了")
  local k, r = N.scale(), rows[off]
  print(string.format("    跳窗口：起飞在 %.0f 毫秒（%s %.0f 毫秒），着地在 %.0f 毫秒", r.t - rows[1].t + STEP, r.name, r.ft, rows[land].t - rows[1].t + STEP))
  ok(r.t - rows[1].t >= 0.2 * 1000, "原地蹲了起跳蓄力才起飞")
  ok(math.abs(rows[off - 1].foot - rows[off - 1].root) <= 0.6 * k, string.format("起飞前一帧脚还在上沿上（%.2f 点）", (rows[off - 1].foot - rows[off - 1].root) / k))
  checkLanding(rows, land, "跳窗口")
  eq(N.ground().kind, "window")
end)

-- 11-12 美术的 9 个新表情（core/shell-patch.json）：状态机反应换新表情、聊天 / 桌面互动的 face 能换新表情，引擎那一帧真用上
it("新表情：没听懂 → confused；face 换 teasing 再还原回 confused；回候命还原", function()
  hs.settings.set("zhimo.natsume.scale", K)
  N.react("cancel")
  advance(1500)
  N.react("unclear")
  advance(1500)
  eq(probe().snap["expression"], "confused", "没听懂的表情")
  eq(lastFrame and lastFrame.expr, "confused", "引擎画的是 confused")
  N.face("teasing")
  advance(300)
  eq(probe().snap["expression"], "teasing")
  eq(lastFrame and lastFrame.expr, "teasing")
  N.face(nil)
  advance(300)
  eq(probe().snap["expression"], "confused", "还原回状态机的表情")
  N.react("praise")
  advance(1200)
  eq(probe().snap["expression"], "flustered", "praised")
  N.react("cancel")
  advance(3000)
  eq(probe().snap["expression"], "normal", "回候命")
end)
-- 普通动作扩框（11-12，#44）：坐下画到脚底下面 14 点——引擎报 gesture ready，Lua 窗口往下伸、gestureGo；播完报 out，缩回、gestureDone
it("坐下（扩框动作）：窗口往下伸 14×缩放、外壳钉住画面并给出下伸；播完窗口缩回、放开", function()
  hs.settings.set("zhimo.natsume.scale", K)
  N.toDock()
  advance(3000)
  eq(N.ground().kind, "dock")
  local f0 = N.webview():frame()
  eq(N.debug.play("坐下"), true)
  advance(400)
  local f1 = N.webview():frame()
  eq(f1.h - f0.h, math.ceil(14 * N.scale()), string.format("窗口往下伸 14 点：%.1f → %.1f", f0.h, f1.h))
  eq(f1.y, f0.y, "窗口顶不动")
  local p = probe()
  ok(p.view:match("sit_pinned: true"), "外壳钉住画面：" .. p.view)
  ok(p.view:match("sit_ext: 14"), "外壳给出下伸 14")
  ok(N.debug.status().gesture, "Lua 记着在做扩框动作")
  advance(5000)
  ok(not N.debug.status().gesture, "做完了")
  eq(N.webview():frame().h, f0.h, "窗口缩回")
  ok(probe().view:match("sit_pinned: false"), "放开钉住")
end)


-- 11-12 用户：「鼠标拖拽的启动速度调整到最快，要鼠标拖动触发时马上做出动作」。走真的 down → eventtap → 算不算拖 → lift → lead 这条路
-- （eventtap 换成假的，事件由这里喂）；量拖动触发后画面第一次变、抓牢（lead grip → lift.anchor）、进入完（被拎起停住）的时延
local function dragRig()
  local R = { oldUse = ctx.use, oldNew = hs.eventtap.new, oldCheck = hs.eventtap.checkMouseButtons, oldPos = hs.mouse.absolutePosition }
  ctx.use = function(name) if name == "settings" then return { get = function(k) return k == "desktop.drag" end } end return R.oldUse(name) end
  hs.eventtap.new = function(_, fn) R.tap = fn; return { start = function(s) return s end, stop = function(s) return s end } end
  hs.eventtap.checkMouseButtons = function() return { left = true } end
  local ty = hs.eventtap.event.types
  ty.leftMouseDragged, ty.leftMouseUp = ty.leftMouseDragged or 6, ty.leftMouseUp or 2
  function R.ev(kind, x, y) return { location = function() return { x = x, y = y } end, getType = function() return ty[kind] end } end
  function R.press(px, py, origin)
    R.tap = nil
    hs.mouse.absolutePosition = function() return { x = px, y = py } end
    for _, l in ipairs(call({ type = "__down", screen = origin and origin.screen, offset = origin and origin.offset })) do inbox[#inbox + 1] = l end
    advance(STEP)
    ok(R.tap, "收到 down、开了 eventtap")
  end
  function R.restore()
    ctx.use, hs.eventtap.new, hs.eventtap.checkMouseButtons, hs.mouse.absolutePosition = R.oldUse, R.oldNew, R.oldCheck, R.oldPos
  end
  return R
end
-- 拖动触发以后逐帧看：第一次换段、抓牢、进入完
local function liftTimes(ms)
  local before = lastFrame and lastFrame.name or ""
  local t0, first, grip, stay = NOW, nil, nil, nil
  while NOW - t0 < ms do
    advance(STEP)
    local nm = lastFrame and lastFrame.name or ""
    if not first and nm ~= before then first = NOW - t0 end
    local st = N.debug.status().lift
    if not grip and st and st.anchor then grip = NOW - t0 end
    if not stay and nm:find("被拎起.停住", 1, true) then stay = NOW - t0 end
  end
  return first, grip, stay
end

it("拖动一触发马上有动作：单击手抖、很快松开的小挪动不算拖；拖够了下一帧就伸手，约 150 毫秒抓牢、250 毫秒内进入完", function()
  hs.settings.set("zhimo.natsume.scale", K)
  hs.window.list = function() return {} end
  N.debug.enable("牵光标", true)
  local R = dragRig()
  N.react("cancel")
  advance(2500)
  local f = N.webview():frame()
  local px, py = f.x + 50, f.y + f.h - 40
  -- 单击手抖 1.5 点
  R.press(px, py); advance(20)
  R.tap(R.ev("leftMouseDragged", px + 1.5, py)); R.tap(R.ev("leftMouseUp", px + 1.5, py))
  ok(not N.lifted(), "单击手抖 1.5 点不算拖")
  -- 挪了 3 点、不到 dragHold 就松开（快速单击、双击里的一下）
  R.press(px, py); advance(30)
  R.tap(R.ev("leftMouseDragged", px + 3, py))
  ok(not N.lifted(), "3 点、按住不到 dragHold 不算拖")
  R.tap(R.ev("leftMouseUp", px + 3, py))
  ok(not N.lifted())
  advance(1000)
  -- 正常拖：挪 6 点马上算
  R.press(px, py); advance(10)
  R.tap(R.ev("leftMouseDragged", px + 6, py - 2))
  ok(N.lifted(), "挪 6 点马上算拖")
  local first, grip, stay = liftTimes(700)
  print(string.format("    拖动触发后：画面第一次变 %s 毫秒，抓牢 %s 毫秒，进入完 %s 毫秒", tostring(first and math.floor(first + 0.5)), tostring(grip and math.floor(grip + 0.5)), tostring(stay and math.floor(stay + 0.5))))
  ok(first and first <= 34, "下一帧（≤ 33 毫秒）就开始变")
  ok(grip and grip <= 200, "约 150 毫秒抓牢")
  ok(stay and stay <= 270, "约 250 毫秒进入完")
  if not os.getenv("NATSUME_PACK") then eq(N.debug.status().lift.anchor.t, nil, "桌面收手动作沿用按下位置") end
  if N.debug.status().lift.anchor.t == nil then
    local held = N.webview():frame()
    eq(held.x, f.x + 6, "收手时继续从按下的位置跟随")
    eq(held.y, f.y - 2, "手腕收回不会把人物框拉向光标")
  end
  R.tap(R.ev("leftMouseUp", px + 6, py - 2))
  advance(3000)
  -- 慢慢挪：2 点、按住过了 dragHold 才算
  R.press(px, py); advance(100)
  R.tap(R.ev("leftMouseDragged", px + 2, py))
  ok(N.lifted(), "慢慢挪 2 点、按住过了 dragHold 算拖")
  R.tap(R.ev("leftMouseUp", px + 2, py))
  advance(3000)
  R.restore()
end)

it("快速起拖保留鼠标按下点，连续移动和越过屏幕顶部时不偏离抓点", function()
  N.toDock(); N.react("cancel"); advance(2500)
  local r, f = dragRig(), N.webview():frame()
  local originalList, reads = hs.window.list, 0
  hs.window.list = function() reads = reads + 1; return {} end
  local dx, dy = 45, 65
  local x, y = f.x + dx, f.y + dy
  r.press(x + 42, y - 27, { screen = { x, y }, offset = { dx, dy } })
  local started, first = N.lifted(), N.webview():frame()
  local slip = 0
  for i = 1, 20 do
    x, y = -32 + i, SCR:frame().y + 20 - i
    r.tap(r.ev("leftMouseDragged", x, y)); advance(STEP)
    local pos = N.webview():frame()
    slip = math.max(slip, math.abs(pos.x + dx - x), math.abs(pos.y + dy - y))
  end
  local movingReads = reads
  r.tap(r.ev("leftMouseUp", x, y)); advance(3000)
  hs.window.list = originalList
  r.restore()
  ok(started, "按下消息送达时已移过门槛，停手也要跟上")
  eq(first.x, f.x + 42); eq(first.y, f.y - 27)
  ok(slip <= .01, string.format("经过抓牢和贴顶时，抓点最大误差 %.3f", slip))
  eq(movingReads, 0, "连续移动期间不读系统窗口清单")
end)

it("抓牢过渡沿用这次拖动的最后坐标，系统光标停在另一块屏幕也不瞬移", function()
  N.toDock(); N.react("cancel"); advance(2500)
  local r, f = dragRig(), N.webview():frame()
  local x, y = f.x + 65, f.y + 70
  r.press(x - 10, y)
  hs.mouse.absolutePosition = function() return { x = x + 2500, y = y - 900 } end
  r.tap(r.ev("leftMouseDragged", x, y))
  local maxJump = 0
  for frame = 1, 30 do
    if frame == 6 then x = x + 20; r.tap(r.ev("leftMouseDragged", x, y)) end
    advance(STEP)
    maxJump = math.max(maxJump, math.abs(N.webview():frame().x - f.x))
  end
  local grip = assert(N.debug.status().lift.anchor)
  local errorX = math.abs(N.webview():frame().x + grip.x - x)
  r.tap(r.ev("leftMouseUp", x, y)); advance(3000); r.restore()
  ok(maxJump < f.w, string.format("过渡中最大水平位移 %.1f 点", maxJump))
  ok(errorX <= 1, string.format("停手后握点偏离最后的拖动坐标 %.1f 点", errorX))
end)

it("拖动时她正在托腮 / 做动作：不播完退出 / 动作，从当前画面直接缓过去伸手，约 200 毫秒抓牢", function()
  hs.settings.set("zhimo.natsume.scale", K)
  hs.window.list = function() return {} end
  N.debug.enable("牵光标", true)
  local R = dragRig()
  for _, case in ipairs({ { "托腮", function() N.react("idle") end, 4000, 200 }, { "点头", function() N.debug.play("点头") end, 300, 200 },
      { "挥手", function() N.debug.play("挥手") end, 600, 240 }, { "提裙边", function() N.debug.play("提裙边") end, 700, 220 },
      { "提裙屈膝礼", function() handlers["launcher.show"]({}) end, 700, 280 } }) do
    N.react("cancel")
    advance(2500)
    case[2]()
    advance(case[3])
    local f = N.webview():frame()
    local px, py = f.x + 50, f.y + f.h - 40
    R.press(px, py); advance(10)
    R.tap(R.ev("leftMouseDragged", px + 6, py))
    local first, grip, stay = liftTimes(1500)
    print(string.format("    在%s时拖：画面第一次变 %s 毫秒，抓牢 %s 毫秒，进入完 %s 毫秒", case[1], tostring(first and math.floor(first + 0.5)), tostring(grip and math.floor(grip + 0.5)), tostring(stay and math.floor(stay + 0.5))))
    ok(first and first <= 34, case[1] .. "：下一帧就开始变")
    if case[1] == "提裙屈膝礼" then handlers["launcher.hide"]() end
    ok(grip and grip <= case[4], string.format("%s：%d 毫秒内抓牢（以前 1.7 秒 / 等动作做完）", case[1], case[4]))
    R.tap(R.ev("leftMouseUp", px + 6, py))
    advance(3000)
  end
  R.restore()
end)
it("贴顶及全屏落座：停稳展开、指尖对齐、随窗口移动并能重新拖起", function()
  hs.settings.set("zhimo.natsume.scale", K)
  N.toDock()
  N.react("cancel")
  advance(2500)
  local beforeWindows, beforeLookup = hs.window.list, N.winById
  local wf = { x = 275, y = SCR:frame().y, w = 900, h = 680 }
  local fullscreen, oldSpaces, oldFullFrame, oldUi = false, hs.spaces, SCR.fullFrame, hs.uielement
  local onWindowChanged
  hs.uielement = { watcher = { windowMoved = 1, windowResized = 2, windowMinimized = 3, elementDestroyed = 4 } }
  SCR.fullFrame = function() return { x = 0, y = 0, w = 1512, h = 982 } end
  hs.spaces = { activeSpaceOnScreen = function() return 1 end,
    spaceType = function() return fullscreen and "fullscreen" or "user" end }
  local win = { id = function() return 91 end, frame = function() return wf end, isStandard = function() return not fullscreen end,
    isFullScreen = function() return fullscreen end, isMinimized = function() return false end,
    newWatcher = function(_, fn)
      onWindowChanged = fn
      return { start = function(self) return self end, stop = function() onWindowChanged = nil end }
    end,
    application = function() return { bundleID = function() return "com.test" end } end }
  local reads, hidden, covered, pid = 0, false, false, 500
  local function windowRows()
    if hidden then return {} end
    local wins = { { kCGWindowNumber = 91, kCGWindowOwnerPID = pid,
      kCGWindowBounds = { X = wf.x, Y = wf.y, Width = wf.w, Height = wf.h } } }
    if covered then table.insert(wins, 1, { kCGWindowNumber = 92, kCGWindowOwnerPID = 501,
      kCGWindowBounds = { X = wf.x + wf.w / 2 - 100, Y = wf.y, Width = 200, Height = wf.h } }) end
    return wins
  end
  hs.window.list = function() reads = reads + 1; return windowRows() end
  N.winById = function(id) return id == 91 and win or nil end
  local R = dragRig()
  local function startNearEdge(pause)
    local f = N.webview():frame()
    local px, py = f.x + 50, f.y + f.h - 60
    R.press(px, py); advance(20)
    R.tap(R.ev("leftMouseDragged", px + 6, py))
    if pause ~= false then advance(420) end
    local a = pause == false and { x = px - f.x, y = py - f.y } or assert(N.debug.status().lift.anchor)
    local k, scr = N.scale(), fullscreen and SCR:fullFrame() or SCR:frame()
    local x = wf.x + wf.w / 2 - math.ceil(N.config.box.w * k) / 2 + a.x
    local y = math.max(scr.y, wf.y - (N.config.box.h - 2) * k) + a.y
    R.tap(R.ev("leftMouseDragged", x, y))
    return x, y
  end
  local function boardVisible()
    for _, c in ipairs(canvases) do if c.shown and c[3] then return true, c end end
    return false
  end
  local function hintVisible()
    for _, c in ipairs(canvases) do if c.shown and c[1] and c[1].strokeDashPattern then return c[1].strokeDashPattern end end
  end

  -- 用实际坐姿帧的骨骼锚和画布视图换算屏幕位置，并与外部窗沿/座板独立比较。
  local function aligned(tag, expectedX, expectedY)
    local seat, view = assert(lastFrame.seat, tag), lastFrame.view
    local f, k = N.webview():frame(), seat.zoom
    local dpr = view.dpr / k
    local tolerance = .5 / dpr + .001
    local function pixel(p) return math.floor(p * dpr + .5) / dpr end
    local canvasX = (seat.left and 0 or f.w - seat.boxW * k) + seat.canvasDx * k
    local canvasY = f.h - (f.bubbleBelow or 0) - math.ceil(seat.extension * k) - seat.boxH * k
    local function position(name)
      local p = assert(seat.anchors[name], name)
      return f.x + pixel(canvasX) + (view.rootX + p[1] / view.density) * k,
        f.y + pixel(canvasY) + (view.rootY + p[2] / view.density) * k
    end
    local x, y = position("窗口座面")
    -- 新包把锚放在掌缘着力处，旧包记录的是高出指尖 8 点的掌根。
    local fingertipOffset = N.debug.status().sit.surface.visible and 0 or 8 * k
    ok(math.abs(x - expectedX) <= tolerance and math.abs(y + fingertipOffset - expectedY) <= tolerance,
      string.format("%s：可见接触误差 (%.3f, %.3f) 点", tag, x - expectedX, y + fingertipOffset - expectedY))
    local _, leftY = position("左掌根接触点")
    local _, rightY = position("右掌根接触点")
    ok(math.abs(leftY + fingertipOffset - expectedY) <= tolerance
      and math.abs(rightY + fingertipOffset - expectedY) <= tolerance, tag .. "：指尖贴合上沿")
  end
  local function alignedOnBoard(tag)
    local shown, c = boardVisible()
    ok(shown, tag .. "：座板可见")
    local board = c[1].frame
    aligned(tag, c.f.x + board.x + board.w / 2, c.f.y + board.y)
  end

  -- 复现从按下开始一直在移动的那一拖。异步查询稍晚回来，主线程一次也不能读窗口。
  local originalQuery, queries = N.native.dragWindows, {}
  N.native.dragWindows = function(callback) queries[#queries + 1] = callback; return true end
  local x, y = startNearEdge(false)
  local coldReads = reads
  eq(#queries, 1, "拎起时立即请求窗口几何")
  for i = 1, 18 do
    R.tap(R.ev("leftMouseDragged", x + i * 2, y))
    if i == 3 then queries[1](windowRows()) end
    advance(STEP)
    if i > 5 then eq(#assert(hintVisible()), 2, "连续移动时窗沿虚线可见") end
  end
  eq(reads, coldReads, "连续移动时主线程没有读窗口")
  R.tap(R.ev("leftMouseDragged", x, y + 130)); advance(45)
  eq(hintVisible(), nil, "移出候选窗沿即收起虚线")
  local shadow = false
  for _, c in ipairs(canvases) do if c.shown and c[1] and c[1].type == "oval" then shadow = true end end
  ok(shadow, "移出窗沿后落点影子可见")
  R.tap(R.ev("leftMouseUp", x, y + 130))
  queries[1](windowRows()); advance(2500)
  eq(hintVisible(), nil, "前一次拖动的迟到回复不能重开提示")
  N.native.dragWindows = originalQuery
  N.toDock(); advance(1000)

  x, y = startNearEdge()
  advance(240)
  eq(#assert(hintVisible()), 0, "真实等待够时显示实线")
  local testsBeforeMove = reads
  wf.x = wf.x + wf.w
  assert(onWindowChanged)(nil, hs.uielement.watcher.windowMoved)
  for i = 1, 36 do
    R.tap(R.ev("leftMouseDragged", x + (i % 2), y))
    advance(STEP)
    eq(hintVisible(), nil, "同焦点窗口移走时，继续微移也没有旧提示")
  end
  eq(reads, testsBeforeMove, "持续拖动补充确认没有重新枚举窗口")
  R.tap(R.ev("leftMouseUp", x, y))
  ok(not N.ground().seatedByDrag, "松手不会落到移走的窗沿")
  advance(2500)
  wf.x = 275
  N.toDock(); advance(2000)
  x, y = startNearEdge()
  local initialReads = reads
  for step = 1, 40 do
    R.tap(R.ev("leftMouseDragged", x + step, y))
    N.windows() -- 桌面上的另一个窗口观察者同时来取清单
    advance(STEP)
  end
  eq(reads, initialReads, "连续移动期间计时器和外部观察者都复用清单")
  advance(160)
  ok(reads > initialReads, "停顿后重查窗口")
  covered = true
  advance(310)
  eq(hintVisible(), nil, "同一应用内遮挡变化也会清掉静止提示")
  covered = false
  advance(510)
  eq(#assert(hintVisible()), 0, "重新露出并停稳后恢复提示")
  -- 最后一次确认和 mouseUp 之间的变化，没有计时器或系统通知帮忙。
  for _, change in ipairs({ "关闭", "遮挡", "移位", "窗口号复用" }) do
    if change == "关闭" then hidden = true
    elseif change == "遮挡" then covered = true
    elseif change == "移位" then wf.y = wf.y + 16
    else pid = 502 end
    R.tap(R.ev("leftMouseUp", x + 40, y))
    ok(not N.ground().seatedByDrag, change .. "后松手不能沿用旧坐席")
    hidden, covered, pid, wf.y = false, false, 500, SCR:frame().y
    advance(2500); N.toDock(); advance(2000)
    x, y = startNearEdge()
    R.tap(R.ev("leftMouseDragged", x + 40, y))
    advance(270)
    eq(#assert(hintVisible()), 0, "下一轮停稳，提示已确认")
  end
  R.tap(R.ev("leftMouseUp", x + 40, y))
  advance(2500); N.toDock(); advance(2000)
  x, y = startNearEdge()
  eq(#assert(hintVisible()), 2, "拖近先显示虚线")
  advance(95)
  R.tap(R.ev("leftMouseUp", x, y))
  advance(2500)
  eq(N.ground().kind, "dock", "提前松手正常落地")
  eq(boardVisible(), false)

  x, y = startNearEdge()
  advance(240)
  eq(#assert(hintVisible()), 0, "停稳后是实线")
  eq(boardVisible(), false, "按住时还没有座板")
  R.tap(R.ev("leftMouseUp", x, y))
  eq(N.ground().id, 91, "有效松手锚定该窗口")
  ok(N.ground().seatedByDrag)
  advance(100)
  ok(boardVisible(), "松手后生成座板")
  local max = N.config.scale.max
  local toe, lowering, firstContact, planted
  for _ = 1, 85 do
    advance(STEP)
    if lastFrame.name == "姿势.坐窗口边沿.进入" then
      lowering = true
      if N.debug.status().sit.surface.visible and lastFrame.t >= 680 then
        alignedOnBoard("手已扶稳、身体仍在下沉")
        planted = true
      end
    end
    if lastFrame.name == "姿势.坐窗口边沿.停住" and not firstContact then
      alignedOnBoard("第一帧坐稳")
      firstContact = true
    end
    if lastFrame.view.seatToeSway then toe = true end
  end
  eq(lastFrame.name, "姿势.坐窗口边沿.停住")
  ok(lowering, "座板打开后播放完整的扶边落座")
  if not os.getenv("NATSUME_PACK") then eq(N.debug.status().sit.surface.visible, true, "桌面使用实际掌缘锚") end
  if N.debug.status().sit.surface.visible then ok(planted, "落座前有掌缘锁住座沿的连续画面") end
  ok(toe, "坐下后有一次脚尖动作")
  alignedOnBoard("坐稳后的座板")
  advance(900)
  eq(lastFrame.view.seatToeSway, nil, "脚尖动作不循环")
  local _, before = boardVisible()
  local boardX = before.f.x
  wf.x, wf.y = wf.x + 72, wf.y + 18.25
  ok(N.windowMoved(wf, true))
  local _, after = boardVisible()
  eq(after.f.x, boardX + 72)
  advance(100)
  eq(lastFrame.name, "姿势.坐窗口边沿.停住", "同步窗口位置保留坐姿")
  alignedOnBoard("窗口斜移后的座板")
  local bodyWidth = N.webview():frame().w
  N.say("坐稳了。", { hold = 1000 })
  advance(300)
  ok(N.webview():frame().w > bodyWidth, "气泡已把人物窗口扩宽")
  local talk = N.webview():frame()
  ok(talk.bubbleBelow and talk.bubbleBelow > 8 and talk.y + talk.h <= SCR:frame().y + SCR:frame().h, "贴顶时气泡在脚下且整句留在屏幕内")
  alignedOnBoard("右贴并显示气泡时的座板")
  advance(1200)
  eq(N.webview():frame().bubbleBelow, nil)
  alignedOnBoard("收起气泡后的座板")

  local f = N.webview():frame()
  local px, py = f.x + f.w / 2, f.y + f.h - 55
  R.press(px, py); advance(60)
  R.tap(R.ev("leftMouseUp", px, py))
  advance(220)
  ok(boardVisible(), "轻点仍留着座板")
  R.press(px, py); advance(20)
  R.tap(R.ev("leftMouseDragged", px + 16, py + 20))
  advance(420)
  eq(boardVisible(), false, "实际重新拖动后收回")
  R.tap(R.ev("leftMouseDragged", px + 16, py + 150))
  R.tap(R.ev("leftMouseUp", px + 16, py + 150))
  advance(1750)
  eq(N.ground().kind, "dock")

  -- 第二次拖动在座板刚开、下沉中或坐稳后，都要走一次新的进入和抓牢。
  N.debug.enable("牵光标", true)
  wf.y = SCR:frame().y
  for _, sample in ipairs({
    { 45, "姿势.被拎起.停住" },
    { 550, "姿势.坐窗口边沿.进入" },
    { 1650, "姿势.坐窗口边沿.停住" },
  }) do
    x, y = startNearEdge()
    advance(260)
    eq(#assert(hintVisible()), 0, "第一次已停稳在目标窗沿")
    R.tap(R.ev("leftMouseUp", x, y))
    advance(sample[1])
    ok(boardVisible(), "第二次按下前座板已打开")
    eq(lastFrame.name, sample[2], "覆盖指定的坐下阶段")
    local f = N.webview():frame()
    local px, py = f.x + f.w / 2, f.y + 75
    R.press(px, py)
    local dx, dy = px + 30, py + 260
    R.tap(R.ev("leftMouseDragged", dx, dy))
    ok(N.lifted(), "再次拖动已经开始")
    N.native.call("sitGo", {})
    local entered, bridge
    for _ = 1, 60 do
      advance(STEP)
      if lastFrame.name == "姿势.坐窗口边沿.拎起" then bridge = true end
      if lastFrame.name == "姿势.被拎起.进入" then entered = true end
      if N.debug.status().lift.anchor then break end
    end
    if sample[2] == "姿势.坐窗口边沿.停住" and not os.getenv("NATSUME_PACK") then
      ok(bridge, "从坐稳直接接坐姿拎起过渡")
    end
    ok(entered, "经过一次新的拎起进入段")
    ok(N.debug.status().lift.anchor, "重新发出抓牢回执")
    eq(boardVisible(), false, "第二次拖动时座板已撤下")
    R.tap(R.ev("leftMouseUp", dx, dy))
    advance(2700)
    eq(N.ground().kind, "dock")
    eq(lastFrame.name, "姿势.候命.停住")
    N.toDock(); advance(800)
  end

  for _, sample in ipairs({ { K, 105 }, { 3, 105 }, { .75, 170 }, { .75, 0 } }) do
    local k, gap = sample[1], sample[2]
    local tag = string.format("坐窗沿 %.2f 倍、净空 %d 点", k, gap)
    N.setScale(k)
    advance(900)
    wf.y = SCR:frame().y + gap * k
    x, y = startNearEdge()
    advance(240)
    R.tap(R.ev("leftMouseUp", x, y))
    if k == max or k == N.config.scale.min then
      local before = N.webview():frame()
      eq(N.resize(k == max and 1 or -1), k)
      ok(N.ground().seatedByDrag, "限幅 no-op 保留窗沿坐姿")
      same(N.webview():frame(), before)
    end
    local contacted = false
    for _ = 1, 100 do
      advance(STEP)
      if lastFrame.name == "姿势.坐窗口边沿.停住" then
        contacted = true
        if gap == 0 then alignedOnBoard(tag .. "第一帧")
        else aligned(tag .. "第一帧", wf.x + wf.w / 2, wf.y) end
        break
      end
    end
    ok(contacted, tag .. "进入坐姿")
    eq(N.ground().id, 91)
    eq(boardVisible(), gap == 0)
    advance(900)
    if gap == 0 then alignedOnBoard(tag .. "坐稳")
    else aligned(tag .. "坐稳", wf.x + wf.w / 2, wf.y) end
    N.toDock()
    advance(900)
  end
  N.setScale(K)
  advance(500)
  wf.y = SCR:frame().y + 130 * K
  x, y = startNearEdge()
  advance(240)
  R.tap(R.ev("leftMouseUp", x, y))
  advance(1750)
  eq(N.ground().id, 91)
  eq(boardVisible(), false, "全屏前直接坐窗沿")

  fullscreen = true
  wf = { x = 0, y = 0, w = 1512, h = 982 }
  screenChanged()
  ok(N.windowMoved(wf, true), "已坐稳的窗口全屏时改用窗下坐席")
  eq(N.ground().id, 91)
  local _, c = boardVisible()
  eq(c.f.y + c[1].frame.y, 113 * K, "坐席以屏幕物理上沿为准")
  local auxiliary = false
  for _, label in ipairs(c.behaviors) do if label == "fullScreenAuxiliary" then auxiliary = true end end
  ok(auxiliary, "座板允许出现在全屏空间")
  advance(100)
  alignedOnBoard("同一窗口进入全屏后的指尖")
  N.toDock()
  advance(1000)

  eq(N.windowOK(win), nil, "全屏窗口仍不提供自动站立")
  x, y = startNearEdge()
  advance(240)
  eq(#assert(hintVisible()), 0, "全屏窗口能确认拖放目标")
  R.tap(R.ev("leftMouseUp", x, y))
  advance(1750)
  eq(N.ground().id, 91)
  alignedOnBoard("在全屏空间里手动拖放")
  N._nativeMessage({ type = "presentation", visible = true })
  N.watchHover("座上测试", true)
  N._nativeMessage({ type = "hover", on = true })
  eq(bus[#bus][1], "natsume.hover")
  eq(bus[#bus][2], true, "知道指针进入坐着的人物")
  ok(N.calm(), "坐稳时可以回应歌名悬停")
  N._nativeMessage({ type = "presentation", visible = false })
  eq(bus[#bus][2], false, "藏起时收起悬停提示")
  N._nativeMessage({ type = "hover", on = false })
  N._nativeMessage({ type = "presentation", visible = true })
  N.watchHover("座上测试", false)
  if not os.getenv("NATSUME_PACK") then
    ok(N.seatMove(), "坐稳后可直接触发闲时动作")
    advance(100)
    ok(({ ["动作.坐沿换手"] = true, ["动作.坐沿晃脚"] = true, ["动作.坐沿往下看"] = true })[lastFrame.name], lastFrame.name)
    advance(2000)
    eq(lastFrame.name, "姿势.坐窗口边沿.停住")
    alignedOnBoard("闲时动作播完回原座板")
  end
  for _, key in ipairs({ "copied", "pasted", "saved" }) do
    ok(N.feedback(key)); advance(320)
    eq(lastFrame.name, "姿势.坐窗口边沿.停住")
    eq(assert(lastFrame.view.seatFeedback, key .. "应在坐着时画出道具").kind, key)
    alignedOnBoard("全屏坐着回应 " .. key)
    advance(1000)
    eq(lastFrame.view.seatFeedback, nil, "动作结束后收起道具")
  end
  N.toDock()
  advance(900)
  R.restore()
  hs.spaces, SCR.fullFrame, hs.uielement = oldSpaces, oldFullFrame, oldUi
  hs.window.list, N.winById = beforeWindows, beforeLookup
end)

-- 11-12 用户：「鼠标 hover 到躲边的夏目时让她探出头，我把她拖出来」
local function startEdge(side, k)
  hs.settings.set("zhimo.natsume.scale", k or K)
  hs.mouse.absolutePosition = function() return { x = 700, y = 300 } end
  N.toDock(); advance(2000)
  local okE, why = N.debug.edge(side)
  ok(okE, "开始躲：" .. tostring(why))
end
local function hideRight(k)
  startEdge("right", k)
  advance(5500)
  ok(N.edgeHidden(), "躲好了")
  eq(eng()["override"], "edge")
end
it("躲边状态在最大倍率继续放大时保留原位", function()
  N.setScale(N.config.scale.max)
  hideRight(N.config.scale.max)
  local before = N.webview():frame()
  eq(N.resize(1), N.config.scale.max)
  ok(N.edgeHidden())
  same(N.webview():frame(), before)
  N.setScale(K)
  advance(3000)
end)
it("躲边探头：鼠标停在露出来的头上 0.2 秒探出头（退出段 250 毫秒那帧停住），移开 0.5 秒缩回停住；探头不算出来、不算理她", function()
  hideRight()
  ok(lastFrame and lastFrame.name == "姿势.躲屏幕边右.停住", "躲着：" .. tostring(lastFrame and lastFrame.name))
  local z = N.peekZone()
  local n0 = #bus
  hs.mouse.absolutePosition = function() return { x = z.x + z.w / 2, y = z.y + z.h / 2 } end
  advance(150)
  eq(lastFrame.name, "姿势.躲屏幕边右.停住", "停够 0.2 秒才探")
  advance(700)
  eq(lastFrame.name, "内部.探头", "探出头")
  ok(math.abs(lastFrame.t - 250) < 1, "停在探头点：" .. tostring(lastFrame.t))
  eq(eng()["override"], "edge", "还是躲边覆盖")
  ok(N.edgeHidden(), "Lua 还当她躲着")
  for i = n0 + 1, #bus do ok(not (bus[i][1] == "natsume.edge" or bus[i][1] == "natsume.react" or bus[i][1] == "natsume.turn"), "没报出来、没算理她：" .. tostring(bus[i][1])) end
  hs.mouse.absolutePosition = function() return { x = 700, y = 300 } end
  advance(400)
  eq(lastFrame.name, "内部.探头", "移开不到 0.5 秒还探着")
  advance(800)
  eq(lastFrame.name, "姿势.躲屏幕边右.停住", "缩回去躲好")
  ok(N.edgeHidden())
end)
it("躲边时两侧都跳过复制、保存、粘贴、音量与闲时反馈", function()
  N.placeAt(SCR, 600); advance(150)
  for _, side in ipairs({ "left", "right" }) do
    startEdge(side)
    for _, stage in ipairs({ "进入", "躲稳", "探头" }) do
      if stage == "进入" then
        advance(500)
      elseif stage == "躲稳" then
        advance(5200)
      else
        local z = N.peekZone()
        hs.mouse.absolutePosition = function() return { x = z.x + z.w / 2, y = z.y + z.h / 2 } end
        advance(950)
        eq(lastFrame.name, "内部.探头")
      end
      for _, feedback in ipairs({ "copied", "saved", "pasted", "volUpLow" }) do
        eq(N.feedback(feedback), false, side .. " " .. stage)
      end
      N.react("idle")
      N.native.call("feedback", { name = "copied" })
      local pos = N.where()
      N.native.call("world", { w = pos.frame.w / K, x = (pos.x - pos.frame.x) / K })
      advance(100)
      ok(N.edgeHidden(), side .. " " .. stage)
      eq(eng()["override"], "edge", "坐标同步保留躲边")
      eq(eng()["actions"], nil)
    end
    N.edgeOut("关闭自动躲边")
    N.edgeOut("重复退出")
    advance(3500)
    ok(not N.edgeHidden())
    eq(eng()["override"], nil)
    eq(eng()["actions"], nil, "之前跳过的反馈无补播")
  end
end)

it("强制摆位在准备、进入、躲稳、探头和退出各发一次回执", function()
  for _, stage in ipairs({ "准备", "进入", "躲稳", "探头", "退出" }) do
    startEdge("right")
    if stage ~= "准备" then advance(stage == "进入" and 500 or 5500) end
    if stage == "探头" then
      local z = N.peekZone()
      hs.mouse.absolutePosition = function() return { x = z.x + z.w / 2, y = z.y + z.h / 2 } end
      advance(900)
      eq(lastFrame.name, "内部.探头")
    elseif stage == "退出" then
      N.edgeOut("用户手动退出")
      advance(250)
    end
    local n0 = #bus
    N.placeAt(SCR, 600)
    N.placeAt(SCR, 620)
    advance(550)
    ok(not N.edgeHidden(), stage .. " Lua 清理")
    eq(eng()["override"], nil, stage .. " Rust 清理")
    eq(lastFrame.name, "姿势.候命.停住")
    ok(math.abs(N.where().x - 620) < 1, "保留最终位置")
    local out = 0
    for i = n0 + 1, #bus do
      if bus[i][1] == "natsume.edge" and bus[i][2] == false then out = out + 1 end
    end
    eq(out, 1, stage)
  end
end)

it("显示器变化保留躲边，移除当前显示器才强制重定位", function()
  hideRight()
  screenChanged(); advance(550)
  ok(N.edgeHidden(), "原来的显示器还在")
  eq(eng()["override"], "edge")
  local another = { getUUID = function() return "S2" end, name = function() return "第二块屏幕" end,
    frame = function() return { x = 1512, y = 34, w = 1920, h = 1000 } end }
  hs.screen.find = function(id) return id == "S2" and another or nil end
  hs.screen.primaryScreen = function() return another end
  screenChanged(); advance(550)
  eq(N.where().screen, another)
  ok(not N.edgeHidden())
  eq(eng()["override"], nil)
  ok(table.concat(N.log, "\n"):find("躲边回执 out（显示器移除）", 1, true))
  hs.screen.find, hs.screen.primaryScreen = function() return SCR end, function() return SCR end
  N.placeAt(SCR, 600); advance(150)
end)

it("语音唤醒和点击可以叫她出来", function()
  hideRight()
  N.turn("listen_start")
  advance(3300)
  ok(not N.edgeHidden())
  eq(eng()["override"], nil)
  eq(eng()["poses"], "轻提裙边")
  N.turn("cancel"); advance(3000)
  hideRight()
  inbox[#inbox + 1] = hs.json.encode({ type = "tap", y = 0.3 })
  advance(3500)
  ok(not N.edgeHidden())
  eq(eng()["override"], nil)
  ok(table.concat(N.log, "\n"):find("躲边回执 out（点击）", 1, true))
end)

it("躲着直接拖：从躲边接到被拎起（不先播退出），躲边状态清干净，松手照常落地理裙", function()
  if not N.edgeHidden() then hideRight() end
  N.debug.enable("牵光标", true)
  local f = N.webview():frame()
  local x0, y0 = f.x + f.w - 30, f.y + f.h - 150
  N.lift(x0, y0)
  advance(100)
  ok(busSaw("natsume.edge", false), "报了出来（edge out）")
  ok(not N.edgeHidden(), "Lua 清掉躲边")
  ok(not N.debug.status().stay, "躲过的位置也清了")
  eq(eng()["override"], "lead", "接到牵光标")
  ok(lastFrame.name:match("^姿势%.被拎起") or lastFrame.name == "姿势.候命.停住", "没播躲边退出：" .. tostring(lastFrame.name))
  hs.mouse.absolutePosition = function() return { x = 900, y = 300 } end
  N.lift(900, 300)
  advance(1500)
  ok(lastFrame.name:match("^姿势%.被拎起"), "被拎起：" .. tostring(lastFrame.name))
  N.drop(900, 300)
  local rows, land = footCurve(2500, "躲着直接拖")
  checkLanding(rows, land, "躲着直接拖")
  advance(3000)
  eq(eng()["override"], nil, "落地回候命")
end)

-- 11-12 美术 0.3.9 交接：倒茶这类长动作中被叫（语音唤醒、命令屏走 react listen；口令 turn listen_start），原来按取消接续「播完原段、最多 3 倍」
-- 要 3.32 秒才进倾听。被叫走快路（called：从当前画面缓过去接到回候命路上插值得过去的一帧，余段快放，倾听进入加速）：0.5 秒内到倾听停住
local function untilFrame(pat, ms)
  local t0 = NOW
  while NOW - t0 < ms do
    advance(STEP)
    if lastFrame and lastFrame.name:find(pat, 1, true) then return NOW - t0 end
  end
end
it("倒茶 1100 毫秒时被叫（react listen / turn listen_start）：0.5 秒内到倾听停住；倒茶不倒放", function()
  hs.settings.set("zhimo.natsume.scale", K)
  for _, how in ipairs({ "react", "turn" }) do
    N.react("cancel")
    advance(2500)
    ok(N.debug.play("倒茶") == true, "播倒茶")
    advance(1100)
    local seen = {}
    if how == "react" then N.react("listen") else N.turn("listen_start") end
    local t0 = NOW
    local done
    while NOW - t0 < 1500 and not done do
      advance(STEP)
      local nm = lastFrame and lastFrame.name or ""
      if seen[#seen] ~= nm then seen[#seen + 1] = nm end
      if nm:find("轻提裙边.停住", 1, true) then done = NOW - t0 end
    end
    print(string.format("    倒茶中被叫（%s）：%s 毫秒到倾听停住；段序 %s", how, tostring(done and math.floor(done + 0.5)), table.concat(seen, " → ")))
    ok(done and done <= 500, how .. "：0.5 秒内到倾听停住")
    for _, nm in ipairs(seen) do ok(not nm:find("反向", 1, true), "没有倒着播：" .. nm) end
    N.turn("cancel")
    N.react("cancel")
    advance(2500)
  end
end)

it("其他反应照旧按美术的取消接续收（只有被叫走快路）", function()
  hs.settings.set("zhimo.natsume.scale", K)
  N.react("cancel")
  advance(2500)
  N.debug.play("挥手")
  advance(600)
  N.react("success")
  advance(STEP * 2)
  ok(lastFrame and not lastFrame.name:find("内部.过渡", 1, true), "success 不走快路：" .. tostring(lastFrame and lastFrame.name))
  advance(4000)
end)

it("接卡：用原图在 cue 接住，进入实际目标窗口才确认，重复回执无效", function()
  advance(4500)
  local originalFocus, originalLookup, originalCanvas, originalImage =
    hs.window.focusedWindow, N.winById, hs.canvas.new, hs.image
  local destination = { x = 850, y = 220, w = 450, h = 440 }
  local visible, loaded = true, true
  local app = { pid = function() return 87 end, bundleID = function() return "demo.target" end }
  local win = { id = function() return 19 end, application = function() return app end,
    isVisible = function() return visible end, frame = function() return destination end }
  app.allWindows = function() return { win } end
  hs.window.focusedWindow = function() return win end
  N.winById = function(id, pid) if pid == 87 and id == 19 then return win end end
  local boxes, deleted, transform = {}, 0, nil
  hs.canvas.new = function(f)
    local c = stub()
    boxes[#boxes + 1] = f
    function c:frame(frame) boxes[#boxes + 1] = frame; return self end
    function c:delete() deleted = deleted + 1 end
    function c:appendElements(el) transform = el.transformation; return self end
    return c
  end
  hs.image = { imageFromURL = function(uri) if loaded and uri:find("^data:image/png;base64,") then return {} end end }
  pasteWire, enrichPaste = {}, true

  N.placeAt(SCR, 600); advance(350)
  eq(N.feedback("pasted"), true)
  advance(850)
  eq(lastFrame.name, "动作.粘贴成功.宿主接管")
  eq(#boxes, 0, "cue 之前宿主不抢卡")
  advance(1750)
  eq(pasteWire[1].state, "ready")
  eq(pasteWire[2].state, "started")
  eq(pasteWire[3].state, "handoff")
  eq(pasteWire[4].state, "placed")
  ok(transform and transform.m11 < 0 and transform.m22 < 0, "卡片沿用原附件方向")
  eq(deleted, 1)
  ok(boxes[1].x < destination.x and boxes[1].y > destination.y)
  local last = boxes[#boxes]
  ok(last.x >= destination.x and last.x + last.w <= destination.x + destination.w + 0.01)
  ok(last.y >= destination.y and last.y + last.h <= destination.y + destination.h + 0.01)
  N.native.call("pasteCard", { op = "placed", id = pasteWire[4].id }); advance(100)
  eq(#pasteWire, 4)

  advance(4200)
  pasteWire, visible = {}, true
  eq(N.feedback("pasted"), true)
  advance(1200)
  visible = false
  advance(2350)
  eq(pasteWire[#pasteWire].state, "cancelled")
  eq(deleted, 1, "目标已关闭时没有接卡画布")

  advance(9500)
  pasteWire, visible, loaded = {}, true, false
  eq(N.feedback("pasted"), true)
  advance(350)
  eq(lastFrame.name, "动作.粘贴成功", "读不到素材时仍有普通粘贴反馈")
  eq(pasteWire[#pasteWire].state, "cancelled")
  pasteWire = nil
  hs.window.focusedWindow, N.winById, hs.canvas.new, hs.image =
    originalFocus, originalLookup, originalCanvas, originalImage
end)

-- 放在最后：前面几条按累计时间对齐帧，中间插进来会挪动它们的相位
it("启动器连按呼出、收起、再呼出（每下 150 毫秒）：最后一次 0.5 秒内停在等你输入；收起后 1.5 秒内回候命，不行礼", function()
  hs.settings.set("zhimo.natsume.scale", K)
  N.react("cancel")
  advance(4000)
  for i = 20, 23 do
    handlers["launcher.show"]({}, i); advance(150)
    handlers["launcher.hide"](i); advance(150)
  end
  handlers["launcher.show"]({}, 24)
  local t0, seen = untilListen(500)
  print(string.format("    连按后 → 等你输入停住 %.0f 毫秒；段序 %s", t0 or -1, seen))
  ok(t0, "最后一次呼出 0.5 秒内停在等你输入")
  handlers["launcher.hide"](24)
  advance(1500)
  local e, s = eng()
  eq(s["state"], "wait"); eq(e["poses"], "候命"); eq(e["actions"], nil)
end)

it("启动器：做成了但没换姿势（acted、设置、藏起）：收起后悄悄收眼回候命，过 backDelay 退回", function()
  hs.settings.set("zhimo.natsume.scale", K)
  N.react("cancel"); advance(4000)
  for _, how in ipairs({ "acted", "settings", "hide" }) do
    handlers["launcher.show"]({}, 30); ok(untilListen(500), how .. "：先停在等你输入")
    handlers["launcher.hide"](30)
    if how == "acted" then handlers["launcher.acted"]({ quiet = true }, 30) else handlers["natsume.command"](how) end
    advance(1500)
    local e, sn = eng()
    eq(sn["state"], "wait", how); eq(e["poses"], "候命", how)
    if how == "hide" then handlers["natsume.command"]("show"); advance(3000)
    else advance(3500); ok(N.calm(), how .. "：过 backDelay 退回桌面层") end
  end
end)

T.done()
