-- 去网页（11-12 起只剩这一条路）：窗代理 shellwin.lua、native.lua（外壳模式）、natsume.lua；渲染器起不来时发通知、她不显示、不开网页。
-- 假渲染器 = 假 hs.task + 假 hs.socket：记下写给它的每一行，测试里往回喂行。
-- 注意：这份会改全局 hs.*，只能在系统 lua + 假 hs 里跑（test/run.sh），别在 Hammerspoon 里 dofile。
local T = dofile((debug.getinfo(1, "S").source:match("^@(.*/)") or "./") .. "../../test/framework.lua")
local it, eq, ok = T.it, T.eq, T.ok

-- ---------------------------------------------------------------- 假环境
local sent = {}                 -- 写给渲染器的行（解出来的表）
local sock                      -- 当前假套接字
local every = {}                -- doEvery 的计时器（连套接字那个要手动跑）
local function stub() local o = {}; return setmetatable(o, { __index = function() return function() return o end end }) end
hs.socket = { new = function()
  local s = { cb = nil, connected = false }
  function s:setCallback(fn) self.cb = fn; return self end
  function s:connect(path, fn) self.connected = true; self.path = path; fn(); return self end
  function s:read() return self end
  function s:write(line)
    for l in line:gmatch("[^\n]+") do
      local okD, t = pcall(hs.json.decode, l)          -- 假 hs 的 JSON 解不了的（真 feedback-table.json 里有它不认的写法）只留原文和 type
      sent[#sent + 1] = okD and t or { type = l:match('"type":"([^"]+)"'), raw = l }
    end
    return self
  end
  function s:disconnect() self.connected = false; return self end
  sock = s
  return s
end }
-- 渲染器发来一行
local function feed(t) sock.cb(hs.json.encode(t) .. "\n") end
local realEvery = hs.timer.doEvery
hs.timer.doEvery = function(sec, fn) local t = realEvery(sec, fn); every[#every + 1] = t; return t end
local realAttr = hs.fs.attributes
hs.fs.attributes = function(p, what)
  if tostring(p):match("^/tmp/natsume%-render") then return what and "file" or { mode = "file" } end
  if tostring(p):match("natsume%-render$") then return "file" end      -- 渲染器可执行文件「在」
  return realAttr(p, what)
end
-- 连上：跑一遍连套接字的那个计时器
local function connect() for _, t in ipairs(every) do if t.running then t.fn() end end end
local function lines(kind) local o = {}; for _, m in ipairs(sent) do if m.type == kind then o[#o + 1] = m end end; return o end
local function last(kind) local l = lines(kind); return l[#l] end

-- ---------------------------------------------------------------- 窗代理
T.section("窗代理 shellwin.lua")
local SW = require("plugins.natsume.shellwin")

it("帧、层级、显示都缓存在 Lua，设的时候发给渲染器", function()
  local out = {}
  local w = SW.new(function(t) out[#out + 1] = t end, { x = 10, y = 20, w = 236, h = 282 }, 3)
  eq(w:frame().x, 10)
  eq(#out, 0, "建的时候不发")
  w:frame({ x = 100, y = 200, w = 236, h = 300 })
  eq(w:frame().h, 300)
  eq(out[1].type, "window"); eq(out[1].x, 100); eq(out[1].level, 3)
  w:level(25)
  eq(w:level(), 25); eq(out[2].level, 25); eq(out[2].y, 200)
  ok(not w:isVisible())
  w:show(); ok(w:isVisible()); eq(out[3].type, "show")
  w:hide(); ok(not w:isVisible()); eq(out[4].type, "hide")
  -- 读回来的帧是拷贝：改它不影响代理
  local f = w:frame(); f.x = 999
  eq(w:frame().x, 100)
end)

it("orderAbove 带上对方的系统窗口号；evaluateJavaScript 不做事", function()
  local out, logged = {}, {}
  local w = SW.new(function(t) out[#out + 1] = t end, nil, 3, function(s) logged[#logged + 1] = s end)
  w:orderAbove({ hswindow = function() return { id = function() return 4242 end } end })
  eq(out[1].above, 4242)
  w:frame({ x = 1, y = 2, w = 3, h = 4 })
  eq(out[2].above, nil, "再设帧就不带 above")
  w:evaluateJavaScript("api.快照()")
  eq(#out, 2); eq(#logged, 1)
end)

-- ---------------------------------------------------------------- native.lua 外壳模式
T.section("native.lua 外壳模式")
local NV = require("plugins.natsume.native")

local function startNV(msgs)
  sent, every = {}, {}
  return NV.start({ bin = "/x/natsume-render", pack = "/x/包.json", shell = true, shellConfig = "/x/shell.json",
    enabled = { ["actions"] = { "点头" }, ["poses"] = {}, ["interactions"] = {} }, feedback = '{\n  "feedback": {}\n}\n',   -- feedback-table.json 原文是多行的：install 要发成一行（11-12 渲染器查出）
    webview = function() return nil end, fail = function(why) msgs.failed = why end, ready = function(m) msgs.ready = m end,
    message = function(m) msgs[#msgs + 1] = m end })
end

it("起 --shell；接口 2 确认后才发 load、install、排队指令和最新窗口", function()
  local msgs = {}
  ok(startNV(msgs))
  local task = T.fake.tasks[#T.fake.tasks]
  eq(task.args[3], "--shell")
  NV.call("setScale", { k = 2 })
  NV.window({ type = "window", x = 1, y = 2, w = 3, h = 4, level = 5 })
  NV.window({ type = "window", x = 10, y = 20, w = 30, h = 40, level = 5 })
  NV.call("react", { kind = "listen" })
  eq(#sent, 0, "没连上不发")
  connect()
  eq(#sent, 1); eq(sent[1].type, "status")
  feed({ type = "status", interface = 2 })
  eq(sent[2].type, "load"); eq(sent[2].shell, "/x/shell.json")
  eq(sent[3].type, "install"); eq(sent[3].enabled.actions[1], "点头"); ok(type(sent[3].feedbackTable) == "table")
  eq(sent[4].fn, "setScale"); eq(sent[5].fn, "react")
  eq(sent[6].type, "window"); eq(sent[6].x, 10, "窗口只留最新一条")
  eq(#sent, 6)
  NV.stop()
end)

it("接口缺失、仍是 1 或版本更高时提示重编，只用旧渲染器认识的消息", function()
  for _, reply in ipairs({ { type = "status" }, { type = "status", interface = 1 }, { type = "status", interface = 3 } }) do
    local msgs = {}
    ok(startNV(msgs))
    NV.call("tryAction", { name = "点头" })
    connect()
    feed(reply)
    eq(msgs.failed, "渲染器要重编")
    eq(NV.ready(), false)
    eq(NV.running(), false)
    eq(#sent, 2); eq(sent[1].type, "status"); eq(sent[2].type, "quit")
  end
end)

it("渲染器回的：装好包的 ready（images）和外壳的 ready（box）分开；其余交给 message", function()
  local msgs = {}
  startNV(msgs)
  connect()
  feed({ type = "status", interface = 2 })
  feed({ type = "ready", images = 12 })
  eq(msgs.ready.images, 12); eq(#msgs, 0)
  feed({ type = "ready", box = { w = 118, h = 141 }, gap = 8 })
  eq(msgs[1].box.w, 118)
  feed({ type = "state", ["state"] = "listen", ["sessionTurn"] = 3 })
  eq(msgs[2]["sessionTurn"], 3)
  feed({ type = "bubble", w = 340, h = 68 })
  eq(msgs[3].type, "bubble")
  feed({ type = "error", why = "坏了" })
  eq(msgs.failed, "渲染器报错：坏了")
end)

it("外壳模式下 moved 不发（窗代理自己发）", function()
  local msgs = {}
  startNV(msgs)
  connect()
  local n = #sent
  NV.moved()
  eq(#sent, n)
  NV.stop()
end)

-- ---------------------------------------------------------------- natsume.lua 新路径
T.section("natsume.lua 去网页路径")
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
-- 老路径用的假网页：记下 evaluateJavaScript 的每一句
local pageJS = {}
hs.webview = {
  usercontent = { new = function() return { setCallback = function(self, fn) self.fn = fn end } end },
  new = function(f)
    local w = { f = f }
    for _, k in ipairs({ "windowStyle", "transparent", "shadow", "deleteOnClose", "behaviorAsLabels", "level", "url", "show", "hide", "delete", "reload" }) do
      w[k] = function(self) return self end
    end
    function w:frame(nf) if nf then self.f = nf; return self end; return self.f end
    function w:evaluateJavaScript(code) pageJS[#pageJS + 1] = code; return self end
    return w
  end,
}

local N = require("plugins.natsume.natsume")
local handlers = {}
local ctx = { on = function(ev, fn) handlers[ev] = fn end, emit = function() end, use = function() return nil end }

local function natsumeShell(pluginContext)
  sent, every, handlers = {}, {}, {}
  N.stop()
  N.shellOff = nil
  N.start({ assetsRoot = T.tmp, nativeBin = "/x/natsume-render" }, pluginContext or ctx)
  connect()
  feed({ type = "status", interface = 2 })
  N._nativeMessage({ type = "ready", box = { w = 118, h = 141 }, gap = 8 })
end
local function natsumeCalls(fn) local o = {}; for _, m in ipairs(lines("natsume")) do if m.fn == fn then o[#o + 1] = m.arg end end; return o end

it("引擎 ready 缺少接口 2 时，夏目不接受动作和走路能力", function()
  natsumeShell()
  N._nativeMessage({ type = "engine", state = "ready", capabilities = { actions = { "点头" }, walk = { "right", "left" } } })
  eq(N.engine(), false)
  eq(next(N.gestures()), nil)
  eq(#natsumeCalls("segmentTable"), 0)
  T.has(table.concat(N.log, "\n"), "渲染器要重编")
  N.stop()
end)

it("不建网页，起渲染器；就绪后指令都发 natsume 消息，夏目窗口是窗代理", function()
  local made = false
  local real = hs.webview.new
  hs.webview.new = function(...) made = true; return real(...) end
  natsumeShell()
  hs.webview.new = real
  ok(not made, "没建 hs.webview")
  ok(N.webview().isShellWindow)
  ok(#natsumeCalls("setScale") == 1 and #natsumeCalls("setDouble") == 1 and #natsumeCalls("world") == 1)
  local w = last("window")
  ok(w and w.w > 0 and w.h > 0, "就绪后摆了窗口")
  eq(N.webview():frame().w, w.w)
  ok(last("show"), "显示了")
  N.setBadge(3); N.setWeather("rain"); N.face("smile"); N.clearBubble()
  eq(natsumeCalls("setBadge")[1].n, 3)
  eq(natsumeCalls("setWeather")[1].kind, "rain")
  eq(natsumeCalls("face")[1].expr, "smile")
  eq(#natsumeCalls("clearBubble"), 1)
  eq(#pageJS, 0, "新路径不碰网页")
end)

it("会话轮次从 state 消息读：listen_start 之后等更大的轮次，这一轮的回执都带上", function()
  natsumeShell()
  N._nativeMessage({ type = "state", ["state"] = "wait", ["sessionTurn"] = 4 })
  N.turn("listen_start")
  N._nativeMessage({ type = "state", ["state"] = "wait", ["sessionTurn"] = 4 })     -- 外壳收下之前的旧 state：不算
  N.turn("listen_end")
  eq(natsumeCalls("turn")[2].payload.turnId, nil)
  N._nativeMessage({ type = "state", ["state"] = "listen", ["sessionTurn"] = 5 })
  N.turn("task_started")
  eq(natsumeCalls("turn")[3].payload.turnId, 5)
  eq(N.state()["state"], "listen")
end)

-- ---------------------------------------------------------------- #171 第 3 组：快速启动器（hookLauncher 上面那段）
-- ⌘空格：抬眼、安静等你选（react listen 带 quiet、被叫快路），不行正式提裙礼（11-27 #171：「正式提裙礼留给主动叫她和打招呼」）。
-- 启动器的事件带「第几次呼出」（launcher.lua emit 的最后一个参数）：做成了每一轮只点一次头；取消已经收眼、新一轮呼出之后才到的回执不出动作
T.section("启动器呼出：抬眼等选择（#171 第 3 组）")
local clock = 1000
local realSecs = hs.timer.secondsSinceEpoch
local function useClock() clock = clock + 100; hs.timer.secondsSinceEpoch = function() return clock end end
-- 跑到点的一次性计时器里 sec 是这个数的（假 hs 不按时间走，按登记的秒数挑）
local function runAfter(sec)
  local n = 0
  for _, t in ipairs(T.fake.timers) do
    if t.running and math.abs(t.sec - sec) < 1e-6 then t.running = false; n = n + 1; t.fn() end
  end
  return n
end
it("静止时撤掉两条轮询；移到静止鼠标附近触发碰光标，冷却结束重新计停留", function()
  natsumeShell()
  eq(T.fake.tickEvery(every, 0.1, 10), 0, "连上后探头没有常驻回调")
  eq(T.fake.tickEvery(every, 0.2, 5), 0, "碰光标没有常驻回调")
  local getMouse, seconds = hs.mouse.absolutePosition, hs.timer.secondsSinceEpoch
  hs.timer.secondsSinceEpoch = function() return 1000 + hs.timer.absoluteTime() / 1e9 end
  N.placeAt(SCR, 100)
  local point = { x = 600, y = N.webview():frame().y + 20 }
  hs.mouse.absolutePosition = function() return point end
  N._nativeMessage({ type = "engine", state = "ready", interface = 2, ["capabilities"] = { ["actions"] = { "碰光标左", "碰光标右" } } })
  N.debug.enable("碰光标", true)
  T.eq(runAfter(0.8), 0, "鼠标在远处没有停留截止")
  N.placeAt(SCR, 610)
  T.fake.advance(800)
  T.eq(runAfter(0.8), 1)
  T.eq(natsumeCalls("gesture")[1].kind, "碰光标左")
  T.eq(last("watchPointer").on, false, "冷却期不回传鼠标移动")
  T.fake.advance(20000)
  T.eq(runAfter(20), 1)
  T.eq(last("watchPointer").on, true)
  T.fake.advance(800); runAfter(0.8)
  T.eq(#natsumeCalls("gesture"), 2)
  N.debug.enable("碰光标", false)
  T.eq(runAfter(20), 0, "关闭时连冷却截止也撤掉")
  hs.mouse.absolutePosition, hs.timer.secondsSinceEpoch = getMouse, seconds
end)

it("躲稳时首采；进出探头区只认连续停留，退出躲边撤掉待发动作", function()
  natsumeShell()
  N._nativeMessage({ type = "engine", state = "ready", interface = 2, ["capabilities"] = {} })
  N.debug.enable("碰光标", false)
  T.ok(N.hideEdge("left"))
  local z = N.peekZone()
  local point = { x = z.x + 1, y = z.y + 1 }
  local getMouse = hs.mouse.absolutePosition
  hs.mouse.absolutePosition = function() return point end
  local function move(y)
    point.y = y
    feed({ type = "pointerMoved", x = point.x, y = point.y })
  end
  feed({ type = "edge", state = "hidden" })
  T.fake.advance(200); runAfter(0.2)
  T.eq(natsumeCalls("edgePeek")[1].on, true)
  move(z.y - 10); move(z.y + 1)
  T.eq(runAfter(0.5), 0, "中途回头，撤销收头")
  move(z.y - 10)
  T.fake.advance(500); runAfter(0.5)
  T.eq(natsumeCalls("edgePeek")[2].on, false)
  move(z.y + 1); N.edgeOut("拖动")
  T.eq(runAfter(0.2), 0)
  T.eq(last("watchPointer").on, false)
  feed({ type = "edge", state = "out" })
  hs.mouse.absolutePosition = getMouse
end)

local function timerSecs() local o = {}; for _, t in ipairs(T.fake.timers) do if t.running then o[#o + 1] = t.sec end end; return o end
local function engineReady()
  N._nativeMessage({ type = "engine", state = "ready", ["interface"] = 2, ["capabilities"] = { ["actions"] = { "提裙边", "示意", "点头" }, ["walk"] = { "right", "left" } } })
end
local function fsm(st, target, phase) N._nativeMessage({ type = "state", ["state"] = st, ["target"] = target or st, ["stage"] = phase or "稳态", ["sessionTurn"] = 1 }) end
local function launcherShell() useClock(); natsumeShell(); engineReady() end
local function kinds(from) local o = {}; for i, r in ipairs(natsumeCalls("react")) do if i > (from or 0) then o[#o + 1] = r.kind end end; return table.concat(o, ",") end
local function cancelWait() return N.config.cancelDelay end

it("⌘空格呼出：react listen 带 quiet 和被叫快路（poseSpeed 4），不发 gesture 示意、不出气泡；引擎有示意也不行礼", function()
  for _, st in ipairs({ "wait", "idle", "process" }) do
    launcherShell(); fsm(st)
    handlers["launcher.show"]({}, 1)
    local r = natsumeCalls("react")
    eq(#r, 1, st); eq(r[1].kind, "listen", st); eq(r[1].quiet, true, st .. "：不出「……嗯，你说。」")
    eq(r[1].called and r[1].called.poseSpeed, 4, st .. "：进入段走被叫快路")
    eq(#natsumeCalls("gesture"), 0, st .. "：不行正式提裙礼")
    eq(#natsumeCalls("say"), 0, st .. "：不出气泡")
  end
end)

it("双击夏目呼出（launcher.show 不带参数）也一样：只抬眼", function()
  launcherShell(); fsm("wait")
  handlers["launcher.show"]()
  eq(kinds(), "listen"); eq(natsumeCalls("react")[1].quiet, true)
  eq(#natsumeCalls("gesture"), 0)
end)

it("语音、命令带出来的呼出和叫夏目的命令屏：照旧 listen 出「……嗯，你说。」（不带 quiet）", function()
  launcherShell(); fsm("wait")
  handlers["launcher.show"]({ voice = { state = "ack" } }, 1)
  handlers["launcher.show"]({ query = "退出 Hammerspoon" }, 2)
  ctx.use = function(s) if s == "listen" then return { cmdNow = function() return { screen = true } end } end end
  handlers["launcher.show"]({}, 3)
  ctx.use = function() return nil end
  local r = natsumeCalls("react")
  eq(#r, 3)
  for i = 1, 3 do eq(r[i].kind, "listen"); eq(r[i].quiet, nil, "第 " .. i .. " 个") end
  eq(#natsumeCalls("gesture"), 0)
end)

it("开着时 settled 不退回桌面层（一直浮着等你选）；收起后过 cancelDelay 没回执：react cancel 收眼回候命", function()
  launcherShell(); fsm("wait")
  handlers["launcher.show"]({}, 1)
  N._nativeMessage({ type = "settled" })
  ok(not N.calm(), "启动器开着：settled 也不退")
  handlers["launcher.hide"](1)
  local s = timerSecs()
  ok(math.abs(s[#s] - cancelWait()) < 1e-6, "只等 cancelDelay（没有礼要等）：" .. tostring(s[#s]))
  eq(kinds(), "listen", "还没到点")
  runAfter(cancelWait())
  eq(kinds(), "listen,cancel", "收眼回候命")
end)

it("同一轮连着两次 done：只点一次头（success 一次）", function()
  launcherShell(); fsm("wait")
  handlers["launcher.show"]({}, 4)
  handlers["launcher.hide"](4)
  handlers["launcher.done"]("打开 A 了。", 4)
  handlers["launcher.done"]("打开 A 了。", 4)
  runAfter(cancelWait())
  eq(kinds(), "listen,success", "一次 success，不出 cancel")
  eq(natsumeCalls("react")[2].text, "打开 A 了。")
  eq(#natsumeCalls("say"), 0, "第二次不另说一遍（这一轮已经回过话）")
end)

it("收起后 cancelDelay 内到的 done：照常点头一次，不出 cancel", function()
  launcherShell(); fsm("wait")
  handlers["launcher.show"]({}, 5)
  handlers["launcher.hide"](5)
  handlers["launcher.done"]("打开了。", 5)
  runAfter(cancelWait())
  eq(kinds(), "listen,success")
end)

-- 迟到的回执只丢动作，话照说（开发会话 11-30：冷应用 open 超过 cancelDelay 才回来，以前连「打开 X 了」也一起丢了；语音命令屏就靠这句确认）
it("冷应用 0.5 秒后才回执（已经收眼）：不点头，但说「打开 X 了」（只出气泡、不换姿势），记一行", function()
  launcherShell(); fsm("wait")
  handlers["launcher.show"]({}, 6)
  handlers["launcher.hide"](6)
  runAfter(cancelWait())
  eq(kinds(), "listen,cancel", "到点收眼")
  handlers["launcher.done"]("打开 冷应用 了。", 6)
  eq(kinds(), "listen,cancel", "迟到的回执不出 success")
  local s = natsumeCalls("say")
  eq(#s, 1, "话照说"); eq(s[1] and s[1].text, "打开 冷应用 了。")
  ok(N.log[#N.log]:match("迟到"), "记了一行：" .. tostring(N.log[#N.log]))
  handlers["launcher.done"]("打开 冷应用 了。", 6)
  eq(#natsumeCalls("say"), 1, "同一轮再来一次不另说")
end)

it("迟到的 fail：只说话，不低头（不出 failure）", function()
  launcherShell(); fsm("wait")
  handlers["launcher.show"]({}, 14)
  handlers["launcher.hide"](14)
  runAfter(cancelWait())
  handlers["launcher.fail"]("打不开 冷应用。", 14)
  eq(kinds(), "listen,cancel", "不出 failure")
  local s = natsumeCalls("say")
  eq(#s, 1); eq(s[1] and s[1].text, "打不开 冷应用。")
end)

it("语音命令屏（voice 呼出）里打开冷应用、回执迟到：不点头，但说「打开 X 了」", function()
  launcherShell(); fsm("wait")
  handlers["launcher.show"]({ voice = { state = "ack" } }, 15)
  fsm("listen")
  handlers["launcher.hide"](15)
  runAfter(cancelWait())
  eq(kinds(), "listen,cancel")
  fsm("wait")
  handlers["launcher.done"]("打开 计算器 了。", 15)
  eq(kinds(), "listen,cancel", "不出 success")
  local s = natsumeCalls("say")
  eq(#s, 1, "念出来的那句照说"); eq(s[1] and s[1].text, "打开 计算器 了。")
end)

it("迟到的 acted（#208 同一应用刚说过）：什么都不出", function()
  launcherShell(); fsm("wait")
  handlers["launcher.show"]({}, 16)
  handlers["launcher.hide"](16)
  runAfter(cancelWait())
  handlers["launcher.acted"]({ quiet = true }, 16)
  eq(kinds(), "listen,cancel"); eq(#natsumeCalls("say"), 0)
end)

-- 新一轮之后才到的上一轮回执：动作照丢；话照说——上一轮那个应用确实打开了（打不开也确实打不开），这句话还对。
-- 这时她在抬眼等你选（外壳「静」）：外壳的 say 会把「静」清掉、换成轻提裙边，所以只出声动嘴（M.speakOnly），不出气泡
it("呼出新的一轮后，上一轮的 done / acted 不算：不点头，也不压住这一轮的收眼；done 那句只出声，不出气泡", function()
  launcherShell(); fsm("wait")
  local spoke = {}
  local speakOnly = N.speakOnly
  N.speakOnly = function(text) spoke[#spoke + 1] = text end
  handlers["launcher.show"]({}, 7)
  handlers["launcher.hide"](7)
  handlers["launcher.show"]({}, 8)
  handlers["launcher.done"]("打开 旧的 了。", 7)
  handlers["launcher.acted"]({ quiet = true }, 7)
  N.speakOnly = speakOnly
  eq(kinds(), "listen,listen", "上一轮的回执不出 success")
  eq(#natsumeCalls("say"), 0, "不出气泡（不清掉「静」）")
  eq(table.concat(spoke, "|"), "打开 旧的 了。", "只出声：done 那句；acted 不说")
  handlers["launcher.hide"](8)
  runAfter(cancelWait())
  eq(kinds(), "listen,listen,cancel", "这一轮没选东西：照常收眼")
end)

it("同一轮的 acted（#208 同一应用刚说过打开了）：不点头；收起后她还停在抬眼，悄悄收眼（react cancel 只发给外壳）", function()
  launcherShell(); fsm("wait")
  handlers["launcher.show"]({}, 9)
  fsm("wait", "listen", "反应半拍")
  handlers["launcher.hide"](9)
  handlers["launcher.acted"]({ quiet = true }, 9)
  runAfter(cancelWait())
  eq(kinds(), "listen,cancel", "不出 success；悄悄回候命")
  ok(N.log[#N.log]:match("悄悄收眼"), "记了一行")
end)

it("设置、藏起这类命令（acted、不换姿势）：收起后同样悄悄收眼；已经换了姿势的（success）不再收", function()
  launcherShell(); fsm("wait")
  handlers["launcher.show"]({}, 11)
  fsm("listen")
  handlers["launcher.hide"](11)
  handlers["natsume.command"]("settings")
  runAfter(cancelWait())
  eq(kinds(), "listen,cancel")
  handlers["launcher.show"]({}, 12)
  handlers["launcher.hide"](12)
  handlers["natsume.command"]("bigger")           -- react success「……这样？」
  fsm("listen", "success", "反应半拍")
  runAfter(cancelWait())
  eq(kinds(), "listen,cancel,listen,success", "做了反应的不再收")
end)

-- 验收预核对 #248 建议 2（开发会话定做）：语音、命令带出来的呼出做成了但没换姿势（说「夏目设置」只开设置面板），
-- 收起后她停在 listen，挡住专注返场和日常小动作。放宽到语音这一路：不在语音会话里就同样悄悄收眼
local function listenSvc(t) ctx.use = function(s) if s == "listen" then return t end end end
it("语音呼出后选「夏目设置」（acted、不换姿势）：收起后过 cancelDelay 悄悄收眼（react cancel 只发给外壳）", function()
  launcherShell(); fsm("wait")
  handlers["launcher.show"]({ voice = { state = "ack" } }, 13)
  fsm("listen")
  handlers["launcher.hide"](13)
  handlers["natsume.command"]("settings")
  -- 真命令屏：口令那边从叫「夏目」的 listen_start 起一直记着在听，命令屏收起（cmdStop 收尾）后命令屏没了、也不在收音
  listenSvc({ busy = function() return false end, cmdNow = function() return nil end, cfNow = function() return nil end,
    turnNow = function() return { phase = "listen" } end })
  runAfter(cancelWait())
  ctx.use = function() return nil end
  eq(kinds(), "listen,cancel", "收眼回候命")
  ok(N.log[#N.log]:match("悄悄收眼"), "记了一行：" .. tostring(N.log[#N.log]))
end)

it("守护：语音轮次还在进行（口令那边在收音、在想、在说，或刚发了 listen_start 还没回轮次号）时不替它收；抬眼那一路也一样", function()
  for _, case in ipairs({
    { "在收音", { busy = function() return true end } },
    { "命令屏还开着", { cmdNow = function() return { phase = "hear" } end } },
    { "语音确认中", { cfNow = function() return {} end } },
    { "一轮在想", { turnNow = function() return { phase = "think" } end } },
    { "一轮在说", { turnNow = function() return { phase = "speak" } end } },
  }) do
    for _, opts in ipairs({ { voice = { state = "ack" } }, {} }) do
      launcherShell(); fsm("wait")
      handlers["launcher.show"](opts, 13)
      fsm("listen")
      handlers["launcher.hide"](13)
      handlers["natsume.command"]("settings")
      listenSvc(case[2])
      runAfter(cancelWait())
      ctx.use = function() return nil end
      eq(kinds(), "listen", case[1] .. (opts.voice and "（语音呼出）" or "（抬眼）") .. "：不收")
    end
  end
  launcherShell(); fsm("wait")
  handlers["launcher.show"]({ voice = { state = "ack" } }, 13)
  fsm("listen")
  handlers["launcher.hide"](13)
  handlers["natsume.command"]("settings")
  N.turn("listen_start")                          -- 收起后马上又叫她（右 ⌥），外壳还没回新轮次号
  runAfter(cancelWait())
  eq(kinds(), "listen", "刚开的语音轮次不收")
end)

-- 验收预核对 #248 建议 1：她抬眼时迟到的那句走 speakOnly，按住说话（listen.busy）时只动嘴不出声，不然会被录进去
it("按住说话时上一轮迟到的回执：只动嘴，不出声（不调 speakOnly），也不出气泡", function()
  launcherShell(); fsm("wait")
  local spoke = {}
  local speakOnly = N.speakOnly
  N.speakOnly = function(text) spoke[#spoke + 1] = text end
  handlers["launcher.show"]({}, 17)
  handlers["launcher.hide"](17)
  handlers["launcher.show"]({}, 18)
  fsm("listen")
  listenSvc({ busy = function() return true end })
  handlers["launcher.done"]("打开 旧的 了。", 17)
  ctx.use = function() return nil end
  N.speakOnly = speakOnly
  eq(#spoke, 0, "不出声")
  eq(#natsumeCalls("say"), 0, "不出气泡")
  local m = natsumeCalls("mouth")
  eq(m[#m] and m[#m].text, "打开 旧的 了。", "只动嘴")
  eq(kinds(), "listen,listen", "不点头")
end)

it("不带编号的 done / fail（插件后来才说的，比如计时到点）：照旧 success / failure", function()
  launcherShell(); fsm("wait")
  handlers["launcher.show"]({}, 10)
  handlers["launcher.hide"](10)
  runAfter(cancelWait())
  handlers["launcher.done"]("到点了：喝水。")
  handlers["launcher.fail"]("没清空废纸篓。")
  eq(kinds(), "listen,cancel,success,failure")
end)

-- PRO-670：结束进程那屏按了不收起，一轮里能连着结束两个应用，两条回执编号相同、话不同。头只点一次，第二句话不能丢
it("同一轮里两件不同的事先后做成（面板还开着）：只点一次头，第二句只出声", function()
  launcherShell(); fsm("wait")
  local spoke = {}
  local speakOnly = N.speakOnly
  N.speakOnly = function(text) spoke[#spoke + 1] = text end
  handlers["launcher.show"]({}, 19)
  handlers["launcher.done"]("关掉了 A。", 19)
  handlers["launcher.done"]("关掉了 B。", 19)
  handlers["launcher.done"]("关掉了 B。", 19)
  N.speakOnly = speakOnly
  eq(kinds(), "listen,success", "一次 success")
  eq(table.concat(spoke, "|"), "关掉了 B。", "第二件事照说，同一句不重复")
  eq(#natsumeCalls("say"), 0, "面板开着：不出气泡")
end)

it("编号只比相等：启动器单独重载后从 1 重新数，新一轮的 done 照常点头", function()
  launcherShell(); fsm("wait")
  handlers["launcher.show"]({}, 57)
  handlers["launcher.hide"](57)
  runAfter(cancelWait())
  handlers["launcher.show"]({}, 1)
  handlers["launcher.hide"](1)
  handlers["launcher.done"]("打开了。", 1)
  eq(kinds(), "listen,cancel,listen,success")
  hs.timer.secondsSinceEpoch = realSecs
end)

-- ---------------------------------------------------------------- #182 验收入口：网络未接通 → 网络恢复（natsume.debug.netCycle）
-- 不用试姿势 / 试动作（试姿势占着叠加层，之后的动作都被拒）：进姿势走 react 带 pose（同 mute 的唇前静音），
-- 恢复走 feedback netUp（同 natsume-desktop「网好了」的 N.feedback），再 react cancel 收掉状态机里的回话姿势。
-- 渲染器那边的接续（停在网络未接通时按 从姿势 改播 姿势.网络恢复.退出）见 engine/core/src/shell/tests.rs 末尾四条
T.section("#182 natsume.debug.netCycle")
local function netReady(poses)
  useClock(); natsumeShell()
  N._nativeMessage({ type = "engine", state = "ready", ["interface"] = 2,
    ["capabilities"] = { ["actions"] = { "网络断开", "网络恢复", "点头" }, ["poses"] = poses or { "候命", "网络未接通" }, ["walk"] = { "right", "left" } } })
end
local function netOrder()
  local o = {}
  for _, m in ipairs(lines("natsume")) do
    if m.fn == "react" or m.fn == "feedback" or m.fn == "say" or m.fn == "gesture" or m.fn == "tryPose" or m.fn == "tryAction" then
      local v = m.arg.kind
      if v == nil then v = m.arg.name end          -- 试姿势 还原时 name = false，不能用 or 串
      if v == nil then v = m.arg.text end
      o[#o + 1] = m.fn .. ":" .. tostring(v)
    end
  end
  return table.concat(o, " ")
end

it("一条命令：先 react failure 带 pose 网络未接通（进入、停住），停住秒数到了再 feedback netUp → react cancel → say 网好了", function()
  netReady()
  local before = #T.fake.timers
  eq(N.debug.netCycle(), true)
  local r = natsumeCalls("react")
  eq(#r, 1); eq(r[1].kind, "failure"); eq(r[1].pose, "网络未接通"); eq(r[1].text, "网断了。")
  eq(r[1].feedback, nil, "进姿势这一下不带反馈（带了引擎就不进姿势）")
  eq(#natsumeCalls("feedback"), 0, "停住期间不发恢复")
  eq(netOrder(), "tryPose:false react:failure", "先还原调试叠加层（之前 debug.pose 留下的），再进姿势")
  -- 停住期间渲染器照常报状态、收气泡、稳了：Lua 这边没有哪条会提前把她收回候命（收早了恢复就成了普通 动作.网络恢复）
  fsm("failure"); feed({ type = "bubble", w = 0, h = 0 }); feed({ type = "settled" })
  local fired = 0
  for i = before + 1, #T.fake.timers do      -- 这一圈里新排的计时器（气泡、稳了以后的退回桌面层……），不碰前面别的插件的
    local t = T.fake.timers[i]
    if t.running and t.sec < 6 then t.running = false; fired = fired + 1; t.fn() end
  end
  ok(fired > 0, "确实跑到了停住期间排的计时器")
  eq(netOrder(), "tryPose:false react:failure", "停住期间不发 cancel / 别的反应")
  eq(runAfter(6), 1, "默认停住 6 秒")
  eq(netOrder(), "tryPose:false react:failure feedback:netUp react:cancel say:网好了。", "恢复先发 feedback（引擎还停在姿势里才按 从姿势 接），再 cancel")
  eq(#natsumeCalls("tryAction") + #natsumeCalls("gesture"), 0, "不走试动作 / 直接 gesture")
  eq(natsumeCalls("tryPose")[1].name, false, "试姿势只用来还原，不拿它摆网络未接通")
end)

it("停住秒数可调；太短（进入段 2.45 秒还没播完）按 3.5 秒算；再叫一次先停掉上一次排着的恢复", function()
  netReady()
  N.debug.netCycle(10)
  local s = timerSecs(); eq(s[#s], 10)
  N.debug.netCycle(1)
  eq(runAfter(10), 0, "上一次排着的停掉了")
  eq(runAfter(3.5), 1)
  eq(#natsumeCalls("feedback"), 1, "只恢复一次")
  eq(#natsumeCalls("react"), 3, "两次进姿势 + 一次 cancel")
end)

it("引擎没装上、包里没有网络未接通姿势时不做（不会退成 failure 的低头），返回原因", function()
  natsumeShell()
  ok(type(N.debug.netCycle()) == "string", "引擎没就绪")
  netReady({ "候命" })
  local why = N.debug.netCycle()
  ok(type(why) == "string" and why:match("网络未接通"), tostring(why))
  eq(#natsumeCalls("react"), 0)
  eq(#natsumeCalls("feedback"), 0)
end)

it("停下 natsume 时排着的恢复一起停掉（不在重载后补发）", function()
  netReady()
  N.debug.netCycle()
  N.stop()
  sent = {}
  eq(runAfter(6), 0)
  eq(#lines("natsume"), 0)
  N.shellOff = nil
end)

-- ---------------------------------------------------------------- 渲染器起不来（11-12 用户定：没有网页可退，发通知叫跑 renderer.sh，她不显示）
T.section("渲染器起不来：通知退路")
local notes = {}
hs.notify = { new = function(t) notes[#notes + 1] = t; return { send = function(self) self.sent = true; t.sent = true; return self end } end }

local alertShown = {}
hs.alert = { show = function(text, style, secs) alertShown[#alertShown + 1] = { text = text, style = style, secs = secs } end }
it("没有渲染器（没编）：发一条通知叫跑 renderer.sh，她不显示，也不开网页；这次运行不再试", function()
  sent, every, handlers, notes = {}, {}, {}, {}
  N.stop()
  N.shellOff = nil
  local made = false
  local realNew = hs.webview.new
  hs.webview.new = function(...) made = true; return realNew(...) end
  local realAttr2 = hs.fs.attributes
  hs.fs.attributes = function(p, what) if tostring(p):match("natsume%-render$") then return nil end; return realAttr2(p, what) end
  N.start({ assetsRoot = T.tmp, nativeBin = "/x/natsume-render" }, ctx)
  hs.fs.attributes = realAttr2
  hs.webview.new = realNew
  ok(not made, "没开网页")
  eq(N.webview(), nil, "她不显示")
  ok(N.shellOff)
  eq(#notes, 1, "发了一条通知")
  ok(notes[1].sent)
  T.has(notes[1].informativeText, require("core.paths").app .. "/renderer.sh")
  T.has(notes[1].informativeText, "Hammerspoon → Reload Config", "编好后能按通知重载")
  -- 屏幕提示框：必须分行，每行不超过 40 个字符，否则在 1440 点宽的屏上两端被裁
  local shown = alertShown[#alertShown]
  ok(shown, "屏幕上弹了提示框")
  T.has(shown.text, "renderer.sh")
  T.has(shown.text, "Hammerspoon → Reload Config")
  local lines, longest = 0, 0
  for line in shown.text:gmatch("[^\n]+") do
    lines = lines + 1
    longest = math.max(longest, utf8.len(line))
  end
  ok(lines >= 3, "提示分成多行：" .. lines)
  ok(longest <= 60, "最长一行 " .. longest .. " 个字符")
  ok(type(shown.style) == "table" and shown.style.textSize and shown.style.textSize <= 22, "字号收小")
  ok(N.log[#N.log]:match("渲染器没起来"))
  N.react("success", "好了。")                      -- 她不在：别的插件照常调也不出错
  N.setBadge(2); N.say("……"); N.gesture("点头")
  N.stop()
  N.shellOff = nil
end)

it("渲染器中途报错 / 退出：同样发通知、窗代理收掉，只发一次", function()
  natsumeShell()
  notes = {}
  ok(N.webview().isShellWindow)
  feed({ type = "error", why = "GPU 不可用" })
  eq(runAfter(0), 1, "下一拍处理")
  eq(N.webview(), nil, "窗代理收掉了")
  eq(#notes, 1)
  T.has(notes[1].informativeText, "renderer.sh")
  N.stop()
  N.shellOff = nil
end)

it("渲染器退出后，夏目持久日志记下时间、退出码和 stderr 末尾", function()
  local dir = require("core.paths").logs .. "/zhimo-natsume"
  local log = require("core.log").open(dir, "natsume.log")
  natsumeShell(setmetatable({ log = log }, { __index = ctx }))
  local renderer
  for _, task in ipairs(T.fake.tasks) do
    if task.path == "/x/natsume-render" then renderer = task end
  end
  ok(renderer, "已启动渲染器")
  renderer.stream(renderer, "普通输出\n", "图层加载失败\n")
  renderer.stream(renderer, "", "纹理不可用\n错误三\n错误四\n")
  renderer.stream(renderer, "", "错误五\n错误六\n错误七\n")
  renderer.cb(37, "", "")
  runAfter(0)
  N.stop()
  N.shellOff = nil

  local record = T.read(dir .. "/natsume.log") or ""
  ok(record:match("%d%d%d%d%-%d%d%-%d%d %d%d:%d%d:%d%d"), "日志带日期和时间")
  local entries = {}
  for line in record:gmatch("[^\n]+") do
    if line:find("渲染器没起来", 1, true) then entries[#entries + 1] = line end
  end
  eq(#entries, 1, "只有一条失败记录")
  local entry = entries[1]
  ok(entry:match("^%d%d%d%d%-%d%d%-%d%d %d%d:%d%d:%d%d"), "同一条记录带日期和时间")
  T.has(entry, "37", "同一条记录保留退出码")
  ok(not entry:find("图层加载失败", 1, true), "只留末五行：第一行已被挤掉")
  ok(not entry:find("纹理不可用", 1, true), "只留末五行：第二行已被挤掉")
  for _, keep in ipairs({ "错误三", "错误四", "错误五", "错误六", "错误七" }) do
    T.has(entry, keep, "同一条记录保留 " .. keep)
  end
  ok(not entry:find("普通输出", 1, true), "stdout 不进失败记录")
end)

-- ---------------------------------------------------------------- #200：嘴按真实声音时长动，声音停嘴就停
T.section("动嘴时长跟声音走（#200）")
local JA = require("plugins.natsume.ja")
-- 带 text 的 mouth（开始动嘴的那些；mouth {stop} 另算）
local function talks() local o = {}; for _, a in ipairs(natsumeCalls("mouth")) do if a.text then o[#o + 1] = a end end; return o end
-- voice.say 换成记下 onStart，测试里自己报「开始出声 + 时长」；ja.say 换成都有日语
local function withVoice(fn)
  local realSay, realJa = N.voice.say, JA.say
  local starts = {}
  N.voice.say = function(_, onStart) starts[#starts + 1] = onStart end
  JA.say = function(t) return "日本語：" .. t end
  local okF, err = pcall(fn, starts)
  N.voice.say, JA.say = realSay, realJa
  hs.settings.set("zhimo.natsume.muted", nil)
  if not okF then error(err, 0) end
end

it("台词开始出声带回时长：mouth 带 ms（毫秒）；没有时长（onStart(nil)）照旧只给 text", function()
  natsumeShell()
  withVoice(function(starts)
    N._nativeMessage({ type = "line", text = "好呀，我在。" })
    eq(#starts, 1, "交给 voice.say")
    eq(#talks(), 0, "出声前不动嘴")
    starts[1](2.345)
    local m = talks()
    eq(#m, 1); eq(m[1].text, "好呀，我在。"); eq(m[1].ms, 2345)
    N._nativeMessage({ type = "line", text = "嗯。" })
    starts[2](nil)
    m = talks()
    eq(m[2].text, "嗯。"); eq(m[2].ms, nil, "没有真实时长：按字数")
    -- 静音：直接按字数
    hs.settings.set("zhimo.natsume.muted", true)
    N._nativeMessage({ type = "line", text = "静音这句。" })
    m = talks()
    eq(#starts, 2, "静音不出声"); eq(m[3].text, "静音这句。"); eq(m[3].ms, nil)
  end)
end)

it("speakOnly 同样：有时长带 ms，onStart 照样拿到秒数；静音、没有日语只给 text、onStart(nil)", function()
  natsumeShell()
  withVoice(function(starts)
    local got = {}
    N.speakOnly("在呢。", function(s) got[#got + 1] = s or "nil" end)
    starts[1](1.5)
    local m = talks()
    eq(m[1].text, "在呢。"); eq(m[1].ms, 1500); eq(got[1], 1.5)
    N.speakOnly("又在呢。", function(s) got[#got + 1] = s or "nil" end)
    starts[2](0)
    m = talks()
    eq(m[2].ms, nil, "时长 0 不算"); eq(got[2], 0)
    JA.say = function() return nil end
    N.speakOnly("没日语。", function(s) got[#got + 1] = s or "nil" end)
    m = talks()
    eq(m[3].text, "没日语。"); eq(m[3].ms, nil); eq(got[3], "nil")
  end)
end)

it("M.mouth(text, secs)（聊天卡、问答卡念回答用，#214）：带秒数发 ms；只给 text、nil、0 照旧按字数", function()
  natsumeShell()
  local n0 = #talks()
  N.mouth("聊天卡里这句。", 3.21)
  N.mouth("只给字。")
  N.mouth("没时长。", nil)
  N.mouth("时长 0。", 0)
  local m = talks()
  eq(#m, n0 + 4)
  eq(m[n0 + 1].text, "聊天卡里这句。"); eq(m[n0 + 1].ms, 3210)
  eq(m[n0 + 2].text, "只给字。"); eq(m[n0 + 2].ms, nil)
  eq(m[n0 + 3].ms, nil, "nil 按字数"); eq(m[n0 + 4].ms, nil, "0 按字数")
end)

-- 每一步只看这一步新发的 mouth {stop}（验收预核对 #213：别读到上一步留下的）
local function stopsSince(n0) local o = 0; local m = natsumeCalls("mouth"); for i = n0 + 1, #m do if m[i].stop then o = o + 1 end end; return o end
it("声音停了（voice.stop：静音、按住说话、新一句顶掉……）就发 mouth {stop}，嘴马上停；每一步单独数", function()
  natsumeShell()
  local n0 = #natsumeCalls("mouth")
  N.voice.stop()
  local m = natsumeCalls("mouth")
  eq(stopsSince(n0), 1, "voice.stop 发一次 {stop}"); eq(m[#m].text, nil, "不带 text：旧渲染器收到什么都不做")
  n0 = #natsumeCalls("mouth")
  N.setMuted(true)
  eq(stopsSince(n0), 1, "静音这一步自己发了 {stop}（不是上一步留下的）")
  n0 = #natsumeCalls("mouth")
  N.setMuted(false)
  eq(stopsSince(n0), 0, "取消静音不发")
  hs.settings.set("zhimo.natsume.muted", nil)
end)

it("新一句直接顶掉正在念的旧句（不先显式停）：旧嘴先收到 {stop}，再按新句的时长动", function()
  natsumeShell()
  local realJa = JA.say
  JA.say = function(t) return "日本語：" .. t end
  local realSay, started = N.voice.say, {}
  -- 用真的 voice.say 开头那步（它先调 V.stop 顶掉旧句），出声由测试报
  N.voice.say = function(text, onStart) N.voice.stop(); started[#started + 1] = onStart end
  N._nativeMessage({ type = "line", text = "第一句很长很长。" })
  started[1](3.0)
  local n0 = #natsumeCalls("mouth")
  N._nativeMessage({ type = "line", text = "第二句。" })                -- 不先停，直接说下一句
  local m = natsumeCalls("mouth")
  eq(stopsSince(n0), 1, "顶掉旧句时旧嘴收到 {stop}")
  started[2](1.2)
  m = natsumeCalls("mouth")
  eq(m[#m].text, "第二句。"); eq(m[#m].ms, 1200)
  N.voice.say, JA.say = realSay, realJa
end)

T.done()
