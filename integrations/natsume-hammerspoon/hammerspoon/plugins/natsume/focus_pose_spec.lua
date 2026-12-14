-- #171 第 4 组 专注陪伴姿势：natsume-desktop 的 watch/study.lua（开始、续时、提前结束、到点、重载接着走）
-- 和 natsume.lua 的 M.study（坐着、躲边、拎着、在忙时先不进，回到候命再进；点她、叫她以后再进；旧渲染器不认 study）。
-- 前面几节的假渲染器报的是旧包能力（只有捧沙漏，#250 v1：开始带翻沙漏）；末尾「#236 切包 0.3.17」一节报专注陪伴和三个专注动作
-- （进入段自己翻沙漏、专注里隔一阵翻页 / 换重心、到点先专注完成再收）。
-- 渲染器那边（外壳 study 状态一直停住、cancel / 别的反应收掉、settled）见 engine/core/src/shell/tests.rs 末尾 #171 那几条。
-- 假渲染器同 shell_spec.lua；桌面互动换成只有标志的假 desktop 服务。注意：这份会改全局 hs.*，只能在系统 lua + 假 hs 里跑（test/run.sh）。
local T = dofile((debug.getinfo(1, "S").source:match("^@(.*/)") or "./") .. "../../test/framework.lua")
local it, eq, ok, same = T.it, T.eq, T.ok, T.same
local L = require("plugins.natsume-desktop.lines")

-- ---------------------------------------------------------------- watch/study.lua（同 natsume-desktop/calendar_study_spec.lua 的小架子，夏目核心换成记账的假的）
local function rig(initial, natsume)
  local t, timers, spoken = 1000, {}, {}
  local C = {
    state = function(_, ...) if select("#", ...) > 0 then initial = (...) end; return initial end,
    keep = function() end, drop = function() end, on = function() end,
    use = function(s) if s == "natsume" then return natsume end end,
    after = function(sec, fn)
      local timer = { at = t + sec, fn = fn }
      function timer:stop() self.stopped = true end
      timers[#timers + 1] = timer
      return timer
    end,
  }
  local D = { ctx = C, flags = {}, cfg = { eventLead = 10 }, L = L, on = function() end,
    now = function() return t end, emit = function() end, log = function() end, backlog = {},
    say = function(k, pose, text, opts) spoken[#spoken + 1] = { kind = k, pose = pose, text = text, opts = opts } end }
  local function advance(to)
    t = to
    for _, timer in ipairs(timers) do
      if timer.at <= t and not timer.stopped then timer:stop(); timer.fn() end
    end
  end
  return D, spoken, advance
end
-- 假夏目核心：记下每次 study(开 / 关, opts) 和那一刻的专注标志
local function start(initial)
  local N = { calls = {} }
  local D, spoken, advance = rig(initial, N)
  function N.study(on, opts) N.calls[#N.calls + 1] = { on = on, flip = not (opts and opts.flip == false), done = opts and opts.done or nil, studying = D.flags.studying } end
  local S = require("plugins.natsume-desktop.watch.study").start(D)
  S.file = T.tmp .. "/focus.json"
  return S, N, D, spoken, advance
end

T.section("watch/study.lua：开始、续时、提前结束、到点")

it("开始专注：叫夏目核心翻沙漏进姿势一次；那句话不带动作（不再顶上托腮）", function()
  local S, N, _, spoken = start(nil)
  S.begin(25)
  eq(#N.calls, 1); eq(N.calls[1].on, true); eq(N.calls[1].flip, true)
  eq(N.calls[1].studying, true, "先立起专注标志再叫姿势")
  eq(#spoken, 1); eq(spoken[1].kind, "studyStart"); eq(spoken[1].pose, nil, "不带 hourglass（say 会换成托腮冲掉姿势）")
end)

it("续时：专注中又开一次不再翻沙漏，只换到点时间、说「再陪你 N 分钟」（不再说「开始了」，#250 第 8 步）", function()
  local S, N, D, spoken = start(nil)
  S.begin(25)
  S.begin(50)
  eq(#N.calls, 1, "只在第一次叫夏目核心")
  eq(#spoken, 2); eq(spoken[2].pose, nil, "续时那句不带 hourglass")
  eq(spoken[2].kind, "studyMore", "续时不是开场那句")
  eq(spoken[2].text, "嗯。再陪你 50 分钟。")
  eq(D.ctx.state("study").min, 50)
  ok(S.active())
end)

it("提前结束：先放下专注标志再收姿势；只说「嗯。」，过了原来的点也不说完成那句", function()
  local S, N, _, spoken, advance = start(nil)
  S.begin(25)
  S.stop()
  eq(#N.calls, 2); eq(N.calls[2].on, false); eq(N.calls[2].studying, false, "收姿势时已经不在专注（回到候命不会再进）")
  eq(N.calls[2].done, nil, "提前结束不播专注完成")
  advance(1000 + 26 * 60)
  eq(#spoken, 2); eq(spoken[2].kind, "studyStop")
  for _, s in ipairs(spoken) do ok(s.kind ~= "studyDone", "提前结束不播完成那句") end
end)

it("自然到点：说完成那句；点「完成」后先放下标志、再收姿势，收的时候带 done 先播专注完成（#180 问着的时候这一轮还开着；#236）", function()
  local S, N, _, spoken, advance = start(nil)
  S.begin(1)
  advance(1000 + 61)
  eq(spoken[#spoken].kind, "studyDone")
  eq(spoken[#spoken].pose, nil, "到点那句只出气泡、不带 watch（会换成 react success，原生退出专注陪伴；#258 Mac Studio 7324615352）")
  eq(#N.calls, 1, "问着的时候不收")
  spoken[#spoken].opts.onChoice("done")
  eq(#N.calls, 2); eq(N.calls[2].on, false); eq(N.calls[2].studying, false)
  eq(N.calls[2].done, true, "#236：点「完成」收姿势时告诉夏目核心是自然到点")
  ok(not S.active())
end)

it("重载时还在专注：接着停在捧沙漏，不再翻沙漏", function()
  local _, N = start({ at = 2000, min = 25 })
  eq(#N.calls, 1); eq(N.calls[1].on, true); eq(N.calls[1].flip, false)
end)

it("旧夏目核心（没有 study）：照旧走 say 的 hourglass（守护）", function()
  local D, spoken = rig(nil, {})
  local S = require("plugins.natsume-desktop.watch.study").start(D)
  S.begin(25)
  eq(spoken[1].pose, "hourglass")
end)

-- ---------------------------------------------------------------- natsume.lua M.study（假渲染器）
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
local SCR = { getUUID = function() return "S1" end, frame = function() return { x = 0, y = 34, w = 1512, h = 948 } end, name = function() return "屏" end }
hs.canvas = { windowLevels = { desktopIcon = 2, floating = 3, overlay = 102, popUpMenu = 101 }, new = function() return stub() end }
hs.screen = { find = function() return SCR end, primaryScreen = function() return SCR end, allScreens = function() return { SCR } end,
  watcher = { new = function() return stub() end } }
hs.distributednotifications = { new = function() return stub() end }
hs.host = { interfaceStyle = function() return "Dark" end, idleTime = function() return 5 end }
hs.mouse = { absolutePosition = function() return { x = 0, y = 0 } end, getCurrentScreen = function() return SCR end }
hs.window = { focusedWindow = function() return nil end, list = function() return {} end, get = function() return nil end }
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
-- 新渲染器：收到 react study 后报 study（先反应半拍，再稳在 study）
local function enterStudy() fsm("wait", "study", "反应半拍"); fsm("study") end

T.section("natsume.lua M.study：进、停、再进、收")

it("开始专注、她在候命：发一条 react study 带翻沙漏；不浮、不托腮", function()
  boot()
  F.studying = true
  eq(N.study(true), true)
  local s = studies()
  eq(#s, 1); eq(s[1].feedback, "hourglass")
  eq(#calls("react"), 1, "只有这一条")
  enterStudy()
  eq(runAfter(0.4), 0, "已经在专注姿势：不再排")
  eq(#studies(), 1)
end)

it("点她（touch）、叫她（listen → speak → wait）以后专注还在：回到候命 0.4 秒后再进，不再翻沙漏", function()
  boot()
  F.studying = true
  N.study(true)
  enterStudy()
  fsm("wait", "touch", "反应半拍"); fsm("touch")
  runAfter(0.4)
  eq(#studies(), 1, "在别的状态里不进")
  fsm("wait")
  eq(runAfter(0.4), 1)
  local s = studies()
  eq(#s, 2); eq(s[2].feedback, nil, "再进不带翻沙漏")
  enterStudy()
  fsm("listen"); fsm("speak"); runAfter(0.4)
  eq(#studies(), 2)
  fsm("wait"); runAfter(0.4)
  eq(#studies(), 3)
end)

it("开始时在语音会话里（口令「专注半小时」）：先不进不翻；回到候命再进，这次带翻沙漏", function()
  boot()
  fsm("speak")
  F.studying = true
  local r, why = N.study(true)
  eq(r, false); eq(why, "被叫或在语音会话里")
  eq(#studies(), 0)
  fsm("wait"); runAfter(0.4)
  eq(#studies(), 1); eq(studies()[1].feedback, "hourglass")
end)

it("开始时躲在屏幕边：不进、不翻、不报错；躲边出来（edge out）以后再进，带翻沙漏", function()
  boot()
  local okE, whyE = N.hideEdge("left")
  ok(okE, "躲边：" .. tostring(whyE))
  F.studying = true
  local r, why = N.study(true)
  eq(r, false); eq(why, "躲在屏幕边")
  eq(#studies(), 0)
  N._nativeMessage({ type = "edge", state = "out" })
  eq(runAfter(0.4), 1)
  eq(#studies(), 1); eq(studies()[1].feedback, "hourglass")
end)

it("开始时被拎着：不进、不报错；放下以后渲染器回报时再进", function()
  boot()
  local f = N.webview():frame()
  N.lift(f.x + 50, f.y + f.h - 40)
  F.studying = true
  local r, why = N.study(true)
  eq(r, false); eq(why, "拎着或在空中")
  N.config.stand = false                  -- 松手直接落回 Dock 上沿（不找窗口站）
  N.drop(f.x + 50, f.y + f.h - 40)
  N.config.stand = true
  ok(not N.lifted())
  eq(#studies(), 0, "松手那一下还没进")
  fsm("wait")
  eq(runAfter(0.4), 1)
  eq(#studies(), 1); eq(studies()[1].feedback, "hourglass")
end)

it("开始时坐在窗口边上：不进；站起来（sit out）以后再进", function()
  boot()
  local win = { id = function() return 7 end, frame = function() return { x = 300, y = 600, w = 700, h = 300 } end,
    application = function() return { bundleID = function() return "com.example.x" end } end,
    isFullScreen = function() return false end, isMinimized = function() return false end, isStandard = function() return true end }
  local okS, whyS = N.standOn(win, 500)
  ok(okS, "站上窗口：" .. tostring(whyS))
  local okD, whyD = N.sitDown()
  ok(okD, "坐下：" .. tostring(whyD))
  F.studying = true
  local r, why = N.study(true)
  eq(r, false); eq(why, "坐在窗口边上")
  N._nativeMessage({ type = "sit", state = "out" })
  eq(runAfter(0.4), 1)
  eq(#studies(), 1)
end)

it("结束：在专注姿势里发 react cancel；之后回到候命不再进", function()
  boot()
  F.studying = true
  N.study(true)
  enterStudy()
  F.studying = nil
  N.study(false)
  eq(cancels(), 1)
  fsm("wait"); runAfter(0.4)
  eq(#studies(), 1, "不在专注了：不再进")
end)

it("开始后马上结束：排着的再进作废（票据）", function()
  boot()
  fsm("speak")
  F.studying = true
  N.study(true)
  fsm("wait")
  F.studying = nil
  N.study(false)
  F.studying = true                        -- 就算标志又被别人立起来，旧的那张票也作废
  eq(runAfter(0.4), 0, "结束时排着的那一下停掉了")
  eq(#studies(), 0)
end)

it("旧渲染器不认 study（一直报 wait）：只发一次（翻沙漏照播），之后点她回候命不再发；结束时发一次 cancel（候命里收一下，看不出来）", function()
  boot()
  F.studying = true
  N.study(true)
  fsm("wait")
  fsm("wait", "touch", "反应半拍"); fsm("touch"); fsm("wait")
  for _ = 1, 3 do runAfter(0.4) end
  eq(#studies(), 1)
  eq(N.studyWhyNot(), "渲染器不认 study（旧渲染器）")
  F.studying = nil
  N.study(false)
  eq(cancels(), 1, "分不清是旧渲染器还是回报没到，按发过 study 收一次")
end)

it("专注中闲时计时器到点：不托腮、不做日常小动作（PR #244 的闸门，守护）", function()
  boot()
  F.studying = true
  sent = {}
  eq(runAfter(77), 1)
  runAfter(1.5)
  eq(#calls("react"), 0)
  eq(#calls("gesture"), 0)
end)

it("从启动器开始（打「专注 25」回车）：收起后等 cancelDelay 的那次 cancel 收完再进，带翻沙漏；进了以后不再被收掉", function()
  boot()
  handlers["launcher.show"]({})              -- 没开正式提裙礼：react listen
  fsm("wait", "listen", "反应半拍"); fsm("listen")
  handlers["launcher.hide"]()                 -- study.js 的消息先 Lc.hide(false)，再 St.begin
  F.studying = true
  local r, why = N.study(true)
  eq(r, false); ok(why == "启动器刚收起" or tostring(why):find("在忙", 1, true), tostring(why))
  eq(#studies(), 0)
  runAfter(N.config.cancelDelay)
  eq(cancels(), 1, "收起后没做成：react cancel")
  fsm("wait", "wait", "姿势过渡"); fsm("wait")
  eq(runAfter(0.4), 1)
  eq(#studies(), 1); eq(studies()[1].feedback, "hourglass")
  enterStudy()
  for _ = 1, 3 do runAfter(N.config.cancelDelay); runAfter(0.4) end
  eq(cancels(), 1, "进了专注姿势以后没有再被启动器的 cancel 收掉")
end)

it("启动器收起时她已经稳在候命：也等那次 cancel 收完再进", function()
  boot()
  handlers["launcher.show"]({})
  fsm("wait", "listen", "反应半拍"); fsm("listen"); fsm("wait")
  handlers["launcher.hide"]()
  F.studying = true
  local r, why = N.study(true)
  eq(r, false); eq(why, "启动器刚收起")
  runAfter(N.config.cancelDelay)
  fsm("wait", "wait", "姿势过渡"); fsm("wait")
  eq(runAfter(0.4), 1)
  eq(#studies(), 1)
end)

it("专注姿势里不躲屏幕边（走动的躲边不看勿扰）", function()
  boot()
  F.studying = true
  N.study(true)
  enterStudy()
  local r, why = N.hideEdge("left")
  eq(r, false); eq(why, "专注陪伴中")
end)

T.section("#250 验收预核对")

it("发出 react study、渲染器回报还没到就结束专注：照样发 cancel（不然进了 study 就一直捧着沙漏）", function()
  boot()
  F.studying = true
  N.study(true)
  eq(#studies(), 1)
  F.studying = nil
  N.study(false)                              -- 这时渲染器还没报 study
  eq(cancels(), 1)
  enterStudy(); fsm("wait")                   -- 回报晚到：先进了 study，cancel 再把她收回候命
  runAfter(0.4)
  eq(#studies(), 1, "不在专注了：不再进")
end)

it("被叫后（目标 listen、状态还是 study）专注到点：不发 cancel 掐断这一轮；这一轮过去回到候命也不用再收", function()
  boot()
  F.studying = true
  N.study(true)
  enterStudy()
  N.react("listen")                           -- 叫她：发 react listen（这一条不算 cancel）
  fsm("study", "listen", "反应半拍")
  F.studying = nil
  N.study(false)
  eq(cancels(), 0, "正在被叫：不发 cancel")
  fsm("listen"); fsm("speak"); fsm("wait")
  eq(cancels(), 0, "这一轮过去她已经在候命：不用再收")
  runAfter(0.4)
  eq(#studies(), 1)
end)

it("唤醒词后结束专注、这一轮过去时她还停在 study（倾听没接上）：那时再收", function()
  boot()
  local clock, real = 5000, hs.timer.secondsSinceEpoch
  hs.timer.secondsSinceEpoch = function() return clock end
  F.studying = true
  N.study(true)
  enterStudy()
  N.turn("listen_start")                      -- 唤醒词：turnWait 等新轮次的回报
  F.studying = nil
  N.study(false)
  eq(cancels(), 0, "刚被叫：先不收")
  clock = clock + 5
  fsm("study")                                -- 会话轮次没变大：turnWait 还在
  eq(cancels(), 0, "turnWait 还在：先不收")
  N._nativeMessage({ type = "state", ["state"] = "study", ["target"] = "study", ["stage"] = "稳态", ["sessionTurn"] = 9 })
  hs.timer.secondsSinceEpoch = real
  eq(cancels(), 1, "这一轮过去了还停在捧沙漏：收掉")
end)

it("点她后回到候命、0.4 秒返场之前又被叫：返场不放行，不把刚接受的倾听换成 study", function()
  boot()
  F.studying = true
  N.study(true)
  enterStudy()
  fsm("wait", "touch", "反应半拍"); fsm("touch"); fsm("wait")   -- 排上 0.4 秒返场
  N.react("listen")                           -- 倾听的回报还没到
  eq(runAfter(0.4), 1)
  eq(#studies(), 1, "被叫：不返场")
  eq(N.studyWhyNot(), "被叫或在语音会话里")
end)

it("唤醒词（turn listen_start）后同样挡返场", function()
  boot()
  F.studying = true
  N.study(true)
  enterStudy()
  fsm("wait", "touch", "反应半拍"); fsm("touch"); fsm("wait")
  N.turn("listen_start")
  runAfter(0.4)
  eq(#studies(), 1)
end)

T.section("#259 专注中右 ⌥ 问、交给聊天、关卡后回捧沙漏")

-- 假口令服务：turnEvent 记下再原样转给夏目（同 turn.lua 的 L.turnEvent）
local function fakeListen()
  local Ls = { events = {}, down = false }
  function Ls.turnEvent(ev, payload, from) Ls.events[#Ls.events + 1] = { ev = ev, from = from }; return N.turn(ev, payload) end
  function Ls.busy() return Ls.down end
  svcs.listen = Ls
  return Ls
end
local function turns(ev) local n = 0; for _, a in ipairs(calls("turn")) do if a.event == ev then n = n + 1 end end; return n end
local function shell(st, target, round) N._nativeMessage({ type = "state", ["state"] = st, ["target"] = target or st, ["stage"] = "稳态", ["sessionTurn"] = round or 2 }) end
-- 同 chat.lua 的 C.close：先放下 shown（visible 变 false）、发 chat.closed，再 N.hold(false)
local function closeChat() if handlers["chat.closed"] then handlers["chat.closed"]() end; N.hold(false) end
-- 专注里稳在捧沙漏后，按右 ⌥ 问一句、DeepSeek 判成闲聊交给聊天卡：外壳停在 process（hear.lua：task_started 后 chat.open，没人收尾）
local function askIntoChat(Ls)
  F.studying = true
  N.study(true)
  enterStudy()
  Ls.turnEvent("listen_start", nil, "右 ⌥")
  shell("listen")                             -- 倾听的回报：会话轮次变大
  Ls.turnEvent("listen_end"); shell("think")
  Ls.turnEvent("task_started"); shell("process")
  svcs.chat = { open = true, visible = function() return svcs.chat.open end }
  N.hold(true, { voice = true })              -- 同 chat.lua 的 C.open(话, "voice")：口令交给卡时带 voice（记下交给卡的那一轮）
end

it("回复完、关卡后：经口令服务收掉这一轮（cancel），回到候命 0.4 秒后返场捧沙漏，不再翻沙漏", function()
  boot()
  local Ls = fakeListen()
  askIntoChat(Ls)
  eq(N.studyWhyNot(), "被叫或在语音会话里", "卡开着、停在 process：先不返场")
  sent = {}
  svcs.chat.open = false
  closeChat()
  eq(Ls.events[#Ls.events].ev, "cancel", "关卡后经口令服务的 turnEvent 收这一轮（它记的这一轮一起收，60 秒后不再多发 cancel）")
  eq(turns("cancel"), 1, "外壳收到 cancel")
  shell("wait")
  eq(runAfter(0.4), 1)
  local s = studies()
  eq(#s, 1, "返场捧沙漏"); eq(s[1].feedback, nil, "不再翻沙漏")
end)

it("没装口令服务：直接发 turn cancel，同样返场", function()
  boot()
  local Ls = fakeListen()
  askIntoChat(Ls)
  svcs.listen = nil
  sent = {}
  svcs.chat.open = false
  closeChat()
  eq(turns("cancel"), 1)
  shell("wait"); runAfter(0.4)
  eq(#studies(), 1)
end)

it("不在专注时关卡：不动（不在专注的旧问题另开 issue，这里不改）", function()
  boot()
  local Ls = fakeListen()
  Ls.turnEvent("listen_start"); shell("listen"); Ls.turnEvent("task_started"); shell("process")
  svcs.chat = { visible = function() return false end }
  sent = {}
  closeChat()
  eq(turns("cancel"), 0)
end)

it("关卡时在说话 / 等确认 / 又被叫 / 按着右 ⌥ / 卡又开着：不收", function()
  for _, case in ipairs({ "speak", "confirm", "called", "down", "open" }) do
    boot()
    local Ls = fakeListen()
    askIntoChat(Ls)
    svcs.chat.open = false
    if case == "speak" or case == "confirm" then shell(case)
    elseif case == "called" then N.react("listen")
    elseif case == "down" then Ls.down = true
    else svcs.chat.open = true end
    sent = {}
    closeChat()
    eq(turns("cancel"), 0, case)
  end
end)

T.section("#250 第 8 步：续时、启动器呼出都不打断捧沙漏")

-- 新的 MacBook Pro M1 在 e4b21eda 上：先开 25 分钟、捧沙漏稳了，再经启动器续成 50 分钟，4 秒后不在捧沙漏稳态。
-- 续时那边 watch/study.lua 本来就不叫夏目核心；把她拽出姿势的是启动器呼出本身：行礼那一路先 react cancel，倾听那一路换到 listen，
-- 收起后还要等那次 cancel、0.4 秒再进（点她回来实测要 4.6–4.8 秒）
local function launcherRenew()                -- ⌘空格、打「专注 50」回车：study.js 的消息先 Lc.hide(false)，再 St.begin（续时不叫夏目核心）
  handlers["launcher.show"]({})
  handlers["launcher.hide"]()
end
local function drain() for _ = 1, 3 do runAfter(N.config.cancelDelay); runAfter(0.4) end end

it("捧着沙漏时从启动器续时（包里没有正式提裙礼）：不换倾听、不发 cancel，收起后也不收；不再发 react study", function()
  boot()
  F.studying = true
  N.study(true)
  enterStudy()
  sent = {}
  launcherRenew()
  drain()
  eq(#calls("react"), 0, "listen / cancel / study 都没有")
  eq(#calls("gesture"), 0)
  eq(N.studyWhyNot(), "已经在专注姿势")
end)

it("同上，包里有正式提裙礼（示意）：也不行礼、不先 cancel、不出「……嗯，你说。」", function()
  boot()
  N._nativeMessage({ type = "engine", state = "ready", ["interface"] = 2, ["capabilities"] = { ["actions"] = { "点头", "捧沙漏计时", "示意" }, ["poses"] = { "候命", "捧沙漏" }, ["walk"] = { "right", "left" } } })
  F.studying = true
  N.study(true)
  enterStudy()
  sent = {}
  launcherRenew()
  drain()
  eq(cancels(), 0)
  eq(#calls("gesture"), 0)
  eq(#calls("say"), 0)
end)

it("捧着沙漏时从启动器结束专注：不行礼；M.study(false) 马上收一次（没当成刚被叫），收起后不再多发 cancel，之后不再进", function()
  boot()
  F.studying = true
  N.study(true)
  enterStudy()
  sent = {}
  launcherRenew()
  F.studying = nil
  N.study(false)
  eq(cancels(), 1)
  runAfter(N.config.cancelDelay)
  eq(cancels(), 1, "启动器收起不再多发一次")
  eq(#calls("react"), 1)
  fsm("wait"); runAfter(0.4)
  eq(#studies(), 0)
end)

it("捧着沙漏时从启动器开了个应用（launcher.done）：照常点头；回到候命 0.4 秒后返场捧沙漏，不翻沙漏", function()
  boot()
  F.studying = true
  N.study(true)
  enterStudy()
  sent = {}
  launcherRenew()
  handlers["launcher.done"]("打开了")
  local r = calls("react")
  eq(#r, 1, "只有点头那一下"); eq(r[1].kind, "success")
  fsm("study", "success", "反应半拍"); fsm("success"); fsm("wait")
  eq(runAfter(0.4), 1)
  local s = studies()
  eq(#s, 1); eq(s[1].feedback, nil)
end)

it("在专注姿势里又收到 M.study(true)：不重发；之后点她回候命返场也不翻沙漏", function()
  boot()
  F.studying = true
  N.study(true)
  enterStudy()
  local r, why = N.study(true)
  eq(r, false); eq(why, "已经在专注姿势")
  eq(#studies(), 1)
  fsm("wait", "touch", "反应半拍"); fsm("touch"); fsm("wait")
  eq(runAfter(0.4), 1)
  local s = studies()
  eq(#s, 2); eq(s[2].feedback, nil, "以前第二次 on 把翻沙漏重新立起来，这里会再翻")
end)

it("发出 react study、回报还没到时又收到 M.study(true)：不发第二条（不会翻两次）", function()
  boot()
  F.studying = true
  N.study(true)
  eq(#studies(), 1)
  N.study(true)
  eq(#studies(), 1)
  enterStudy()
  runAfter(0.4)
  eq(#studies(), 1)
end)

it("结束以后再开：是新的一轮，照常翻沙漏（守护）", function()
  boot()
  F.studying = true
  N.study(true)
  enterStudy()
  F.studying = nil
  N.study(false)
  fsm("wait")
  F.studying = true
  N.study(true)
  local s = studies()
  eq(#s, 2); eq(s[2].feedback, "hourglass")
end)

it("专注标志没经 M.study(false) 就没了（桌面互动单独重载）：下次开始不当成续时，照常翻沙漏（守护）", function()
  boot()
  F.studying = true
  N.study(true)
  enterStudy()
  F.studying = nil
  fsm("wait")                                 -- 下一条回报时看到专注标志没了
  F.studying = true
  N.study(true)
  local s = studies()
  eq(#s, 2); eq(s[2].feedback, "hourglass")
end)

T.section("#236 切包 0.3.17：专注陪伴、专注里翻页 / 换重心、到点专注完成")

-- 0.3.17 包的能力（引擎 engine ready 报的）：专注陪伴姿势、三个专注动作（enabled.json 里启用了）
local CAPS17 = { ["actions"] = { "点头", "捧沙漏计时", "专注翻页", "专注换重心", "专注完成" }, ["poses"] = { "候命", "捧沙漏", "专注陪伴" }, ["walk"] = { "right", "left" } }
local function boot17()
  boot(CAPS17)
  N.config.studyMove = { 311, 311 }          -- 固定间隔好数（默认 4–8 分钟随机）
end
local function gestures() local o = {}; for _, a in ipairs(calls("gesture")) do o[#o + 1] = a.kind end; return o end
-- sent 里第一条 natsume.<fn>(arg) 满足 pred 的下标
local function at(fn, pred) for i, m in ipairs(sent) do if m.type == "natsume" and m.fn == fn and pred(m.arg or {}) then return i end end end

it("包里有专注陪伴：开始专注发 react study 不带翻沙漏（进入段自己翻，带了会先播捧沙漏计时、翻两次）", function()
  boot17()
  F.studying = true
  eq(N.study(true), true)
  local s = studies()
  eq(#s, 1); eq(s[1].feedback, nil)
end)

it("三个专注动作不进 M.gestures()：快捷轮盘、M.gesture 挑不到（从候命播会一帧冒出沙漏）", function()
  boot17()
  local g = N.gestures()
  eq(g["专注翻页"], nil); eq(g["专注换重心"], nil); eq(g["专注完成"], nil)
  eq(g["点头"], true, "别的照旧")
  eq(N.gesture("专注完成"), false)
end)

it("稳在专注陪伴里：隔 studyMove 秒发一次 gesture，翻页、换重心轮着来；直接发（不浮、不等 0.35 秒）", function()
  boot17()
  F.studying = true
  N.study(true)
  enterStudy()
  eq(N.studyMoveWhyNot(), nil)
  eq(runAfter(311), 1)
  same(gestures(), { "专注翻页" })
  eq(runAfter(0.35), 0, "不走 M.gesture 那 0.35 秒")
  eq(runAfter(311), 1)
  same(gestures(), { "专注翻页", "专注换重心" })
  runAfter(311)
  same(gestures(), { "专注翻页", "专注换重心", "专注翻页" })
end)

it("还没稳在专注里（反应半拍）、旧包（没有翻页 / 换重心）：不排", function()
  boot17()
  F.studying = true
  N.study(true)
  fsm("wait", "study", "反应半拍")
  eq(runAfter(311), 0)
  eq(N.studyMoveWhyNot(), "没稳在专注姿势里")
  boot()
  F.studying = true
  N.study(true)
  enterStudy()
  runAfter(311)
  eq(#calls("gesture"), 0, "旧包")
end)

it("开会、游戏、被叫时到点不做、不补；还稳在专注里就排下一下", function()
  for _, case in ipairs({ "meeting", "game", "called" }) do
    boot17()
    F.studying = true
    N.study(true)
    enterStudy()
    if case == "called" then N.react("listen") else F[case] = true end
    eq(runAfter(311), 1, case)
    eq(#calls("gesture"), 0, case)
    if case ~= "called" then
      F[case] = nil
      eq(runAfter(311), 1, case .. "：排了下一下")
      same(gestures(), { "专注翻页" }, case)
    end
  end
end)

it("新一轮专注从翻页开始；同一轮里重复开（续时那类）、点她后返场都接着轮，不重置", function()
  boot17()
  F.studying = true
  N.study(true)
  enterStudy()
  runAfter(311)
  same(gestures(), { "专注翻页" })
  eq(N.study(true), false, "同一轮重复开：保持现状")
  runAfter(311)
  same(gestures(), { "专注翻页", "专注换重心" }, "重复开不重置")
  fsm("wait", "touch", "反应半拍"); fsm("touch"); fsm("wait")
  eq(runAfter(0.4), 1, "点她后返场")
  enterStudy()
  runAfter(311)
  same(gestures(), { "专注翻页", "专注换重心", "专注翻页" }, "返场不重置")
  F.studying = nil
  N.study(false)
  fsm("wait")
  sent = {}
  F.studying = true
  N.study(true)
  enterStudy()
  runAfter(311)
  same(gestures(), { "专注翻页" }, "上一轮停在换重心之前，新一轮照样从翻页开始")
end)

it("结束专注：排着的那一下停掉，之后不再发翻页", function()
  boot17()
  F.studying = true
  N.study(true)
  enterStudy()
  F.studying = nil
  N.study(false)
  eq(runAfter(311), 0)
  eq(#calls("gesture"), 0)
end)

it("自然到点（done）、稳在专注里：先发 gesture 专注完成，紧跟 react cancel", function()
  boot17()
  F.studying = true
  N.study(true)
  enterStudy()
  sent = {}
  F.studying = nil
  N.study(false, { done = true })
  local g = at("gesture", function(a) return a.kind == "专注完成" end)
  local c = at("react", function(a) return a.kind == "cancel" end)
  ok(g and c and g < c, "先专注完成再 cancel")
  eq(cancels(), 1); same(gestures(), { "专注完成" })
  fsm("wait"); runAfter(0.4)
  eq(#studies(), 0, "不在专注了：不再进")
end)

it("到点问着（#258）：那句只出气泡、不发反应，卡开着时仍在专注陪伴；之后点「完成」收姿势照样先发专注完成（Mac Studio 7324615352）", function()
  boot17()
  F.studying = true
  N.study(true)
  enterStudy()
  sent = {}
  local Say = require("plugins.natsume-desktop.say")
  Say.out(N, "studyDone", nil, "1 分钟到了。推进了多少？", false)   -- watch/study.lua 到点那句（夏目核心管着专注姿势时不带动作）
  eq(#calls("react"), 0, "只出气泡：不发 react（success 会让原生退出专注陪伴）")
  F.studying = nil
  N.study(false, { done = true })                    -- 点「完成」/「休息」：finish 带 done
  same(gestures(), { "专注完成" }); eq(cancels(), 1)
end)

it("翻页中到点（状态机还在 study）：同样先发专注完成再 cancel（引擎排到翻页播完、从专注停住接）", function()
  boot17()
  F.studying = true
  N.study(true)
  enterStudy()
  runAfter(311)
  fsm("study", "study", "稳态")
  sent = {}
  F.studying = nil
  N.study(false, { done = true })
  same(gestures(), { "专注完成" }); eq(cancels(), 1)
end)

it("提前结束：只发 react cancel（播专注退出收好沙漏），不播专注完成", function()
  boot17()
  F.studying = true
  N.study(true)
  enterStudy()
  sent = {}
  F.studying = nil
  N.study(false)
  eq(cancels(), 1); eq(#calls("gesture"), 0)
end)

it("到点时还在反应半拍（状态 wait、目标 study）或被叫后回到候命：不发专注完成（从候命播会冒出道具），只收", function()
  boot17()
  F.studying = true
  N.study(true)
  fsm("wait", "study", "反应半拍")
  F.studying = nil
  N.study(false, { done = true })
  eq(#calls("gesture"), 0); eq(cancels(), 1)
  boot17()
  F.studying = true
  N.study(true)
  enterStudy()
  fsm("wait", "touch", "反应半拍"); fsm("touch"); fsm("wait")   -- 点她以后回到候命、还没返场
  sent = {}
  F.studying = nil
  N.study(false, { done = true })
  eq(#calls("gesture"), 0, "不在专注姿势里")
end)

it("旧包（没有专注完成）到点：照旧只 cancel", function()
  boot()
  F.studying = true
  N.study(true)
  enterStudy()
  sent = {}
  F.studying = nil
  N.study(false, { done = true })
  eq(#calls("gesture"), 0); eq(cancels(), 1)
end)

-- Mac 缩短翻页间隔用 natsume.config.studyMove = {8, 10}（#310 第 13 轮新标准），靠的是「排计时器时现读 config」：守住这一点
it("默认 studyMove 是 {240, 480}，排专注小动作的计时器按这个区间取随机", function()
  same(MOVE0, { 240, 480 })
  boot17()
  N.config.studyMove = { MOVE0[1], MOVE0[2] }
  local realRandom, asked = math.random, {}
  math.random = function(a, b)
    if a == nil then return 0.5 end
    asked[#asked + 1] = { a, b }
    return a
  end
  local okRun, err = pcall(function()
    F.studying = true
    N.study(true)
    enterStudy()
  end)
  math.random = realRandom
  N.config.studyMove = { 311, 311 }
  ok(okRun, tostring(err))
  local hit = false
  for _, r in ipairs(asked) do if r[1] == 240 and r[2] == 480 then hit = true end end
  local seen = {}
  for _, r in ipairs(asked) do seen[#seen + 1] = tostring(r[1]) .. "-" .. tostring(r[2]) end
  ok(hit, "排计时器时按 [240, 480] 取随机：" .. table.concat(seen, ","))
  eq(runAfter(240), 1, "按取到的秒数排")
  same(gestures(), { "专注翻页" })
end)

it("改 studyMove 只影响下一次排：已排的那一下照旧，到点做完再按新值排", function()
  boot17()
  F.studying = true
  N.study(true)
  enterStudy()                                -- 按 {311, 311} 排上了
  N.config.studyMove = { 9, 9 }
  eq(runAfter(9), 0, "已排的那一下不跟着改")
  eq(runAfter(311), 1)
  same(gestures(), { "专注翻页" })
  eq(runAfter(9), 1, "下一下用新值")
  same(gestures(), { "专注翻页", "专注换重心" })
  N.config.studyMove = { 311, 311 }
end)

T.section("#250 验收：聊天卡开着不返场捧沙漏，关卡后再返场")

-- PR #284（#268）以后语音交给聊天卡时外壳就回候命；点她开卡本来就是 touch → 候命。以前候命 0.4 秒后就回捧沙漏，跟她聊着时她低头捧沙漏、像没在听
it("（注入状态）点她的头 touch 回到候命后、聊天卡开着：不返场；关卡后 0.4 秒返场，不翻沙漏。真实点身体开卡的入口见下面「点身体」那条", function()
  boot()
  F.studying = true
  N.study(true)
  enterStudy()
  fsm("wait", "touch", "反应半拍"); fsm("touch")
  svcs.chat = { open = true, visible = function() return svcs.chat.open end }   -- 点她开的卡
  fsm("wait")
  runAfter(0.4)
  eq(#studies(), 1, "卡开着：不返场")
  eq(N.studyWhyNot(), "聊天卡开着")
  svcs.chat.open = false
  closeChat()
  eq(runAfter(0.4), 1, "关卡后自己排一次（外壳已在候命，不会再报新状态）")
  local s = studies()
  eq(#s, 2); eq(s[2].feedback, nil, "不翻沙漏")
end)

it("专注中右 ⌥ 问、交给聊天卡后外壳回候命（#284）：卡开着不返场；关卡后不用收这一轮，0.4 秒返场，不翻沙漏", function()
  boot()
  local Ls = fakeListen()
  askIntoChat(Ls)
  shell("wait")                               -- #284：交给卡时就回候命
  runAfter(0.4)
  eq(#studies(), 1, "卡开着：不返场")
  eq(N.studyWhyNot(), "聊天卡开着")
  sent = {}
  svcs.chat.open = false
  closeChat()
  eq(turns("cancel"), 0, "外壳已在候命：不经口令收")
  eq(runAfter(0.4), 1)
  local s = studies()
  eq(#s, 1); eq(s[1].feedback, nil)
end)

T.section("#250 验收：点她身体开聊天卡算叫她；关卡收尾只收交给这张卡的那一轮")

-- 假聊天插件：toggle / visible 同 chat.lua（C.toggle → C.open() 不带来源：开卡调 N.hold(true) 不带 voice；关卡先放下 shown、发 chat.closed、再 N.hold(false)）
-- o.card = true：再照 chat.lua 报卡片位置（开卡 report(frame) → natsume.card，她坐到卡片上沿；关卡 report(nil)，她从卡上掉下去）。
-- 关卡同 C.close：shown 放下 → chat.closed → report(nil) → N.hold(false)。Esc（chat.html 发 {type:'close'}）、⌘W、再点身体（C.toggle）都走 C.close
local CARD = { x = 600, y = 400, w = 400, h = 300 }
local function fakeChat(o)
  o = o or {}
  local c = { open = false }
  function c.visible() return c.open end
  function c.close()
    if not c.open then return end
    c.open = false
    if handlers["chat.closed"] then handlers["chat.closed"]() end
    if o.card and handlers["natsume.card"] then handlers["natsume.card"]("chat", nil) end
    N.hold(false)
  end
  function c.toggle()
    if c.open then return c.close() end
    c.open = true
    N.hold(true)
    if o.card and handlers["natsume.card"] then handlers["natsume.card"]("chat", CARD, {}) end
  end
  svcs.chat = c
  return c
end
-- 从卡上掉下去的物理（M.simulate 的 1/60 秒计时器）跑到落地：拨假时钟、只跑最新那个 doEvery
local function landNow()
  local tm = every[#every]
  for _ = 1, 600 do
    if N.ground().kind ~= "air" then return end
    T.fake.advance(17); tm.fn()
  end
end
-- 点在头以下（headRatio 0.42）：开 / 关聊天卡。假 hs 的 secondsSinceEpoch 是 os.time()（整秒），前面「开始时被拎着」那条松手时记了 dragEnd，
-- 同一秒里的单击会被当成「拖完松手那一下」丢掉（natsume.lua 拖完 0.8 秒内的 tap 不算）：点的这一下把钟往后拨 5 秒
local function tapBody()
  local real = hs.timer.secondsSinceEpoch
  hs.timer.secondsSinceEpoch = function() return real() + 5 end
  local okT, err = pcall(N._nativeMessage, { type = "tap", y = 0.8 })
  hs.timer.secondsSinceEpoch = real
  if not okT then error(err, 0) end
end

it("点身体（真实入口：tap → chat.toggle）专注中开聊天卡：收沙漏回候命（一次 cancel，不翻、不说话）；卡开着不返场；再点身体关卡后 0.4 秒返场，不翻沙漏", function()
  boot()
  local c = fakeChat()
  F.studying = true
  N.study(true)
  enterStudy()
  sent = {}
  tapBody()
  ok(c.open, "开了卡")
  eq(cancels(), 1, "离开捧沙漏")
  eq(#calls("react"), 1, "只有这一条 cancel（不 touch、不 listen）")
  eq(#calls("say"), 0)
  fsm("study", "wait", "姿势过渡"); fsm("wait")
  runAfter(0.4)
  eq(#studies(), 0, "卡开着：不返场")
  eq(N.studyWhyNot(), "聊天卡开着")
  tapBody()
  ok(not c.open, "关了卡")
  eq(runAfter(0.4), 1)
  local s = studies()
  eq(#s, 1); eq(s[1].feedback, nil, "不翻沙漏")
  eq(cancels(), 1, "关卡不再多发 cancel")
end)

it("从别处开聊天卡（不点她）：照旧捧着沙漏，不发 cancel（守护）", function()
  boot()
  local c = fakeChat()
  F.studying = true
  N.study(true)
  enterStudy()
  sent = {}
  c.toggle()
  ok(c.open)
  eq(cancels(), 0)
  eq(N.studyWhyNot(), "已经在专注姿势")
end)

it("关旧卡时另一轮命令正停在 process（不是交给这张卡的那一轮）：不收", function()
  boot()
  local Ls = fakeListen()
  askIntoChat(Ls)                             -- 第 2 轮交给了聊天卡
  Ls.turnEvent("listen_start", nil, "右 ⌥")   -- 卡开着时又问一句命令：第 3 轮
  shell("listen", nil, 3)
  Ls.turnEvent("listen_end"); shell("think", nil, 3)
  Ls.turnEvent("task_started"); shell("process", nil, 3)
  sent = {}
  svcs.chat.open = false
  closeChat()
  eq(turns("cancel"), 0, "第 3 轮还在做：不碰")
  eq(#Ls.events > 0 and Ls.events[#Ls.events].ev or nil, "task_started", "没经口令服务发 cancel")
end)

it("专注中一轮无关命令先停在 process、再手动开卡关卡（新 MBP 审查 1180784b 的复现）：卡不认领这一轮，不 cancel", function()
  boot()
  local Ls = fakeListen()
  local c = fakeChat()
  F.studying = true
  N.study(true)
  enterStudy()
  Ls.turnEvent("listen_start", nil, "右 ⌥")
  shell("listen")
  Ls.turnEvent("listen_end"); shell("think")
  Ls.turnEvent("task_started"); shell("process")   -- 一条命令在做，没交给聊天卡
  c.toggle()                                  -- 手动开卡（快捷键、菜单）：N.hold(true) 不带 voice
  ok(c.open)
  sent = {}
  c.toggle()                                  -- 关卡：同一轮还停在 process、没在录音、早过了被叫的 2 秒
  eq(turns("cancel"), 0, "没有交给聊天卡的命令不应该收到 cancel")
  eq(Ls.events[#Ls.events].ev, "task_started")
end)

T.section("#250 第 7c 步实机：关聊天卡后她从卡上掉下去，落地后返场捧沙漏")

-- 新 MBP（d7fa374e）：点身体开卡、收沙漏回候命，Esc 关卡后 8 秒以上还是 wait/wait。开卡时她坐到卡片上沿，关卡时从卡上掉下去：
-- 关卡那一下排的 0.4 秒返场正赶上在空中（「拎着或在空中」）被挡掉；落地是 Lua 这边的物理，渲染器不报新状态，没人再排
local function tapOpenOnCard()
  local c = fakeChat({ card = true })
  F.studying = true
  N.study(true)
  enterStudy()
  sent = {}
  tapBody()
  ok(c.open, "开了卡")
  eq(N.ground().kind, "card", "她坐到卡片上沿（前提）")
  eq(cancels(), 1, "离开捧沙漏")
  fsm("study", "wait", "姿势过渡"); fsm("wait")
  runAfter(0.4)
  eq(#studies(), 0, "卡开着：不返场")
  return c
end

it("点身体开卡 → Esc 关卡（C.close）：从卡上掉下去，空中不进；落地后 0.4 秒返场捧沙漏，不翻沙漏、不多发 cancel", function()
  boot()
  local c = tapOpenOnCard()
  c.close()                                   -- Esc：chat.html 发 {type:'close'} → C.close()
  ok(not c.open)
  eq(N.ground().kind, "air", "从卡上掉下去")
  runAfter(0.4)
  eq(#studies(), 0, "在空中：不进")
  landNow()
  eq(N.ground().kind, "dock", "落到 Dock 上沿")
  eq(runAfter(0.4), 1, "落地后排了一次")
  local s = studies()
  eq(#s, 1); eq(s[1].feedback, nil, "不翻沙漏")
  eq(cancels(), 1)
end)

it("点身体开卡 → 再点身体关卡（C.toggle）：同样落地后返场，不翻沙漏", function()
  boot()
  local c = tapOpenOnCard()
  tapBody()                                   -- 她坐在卡上，再点身体：C.toggle → C.close
  ok(not c.open, "关了卡")
  eq(N.ground().kind, "air", "从卡上掉下去")
  runAfter(0.4)
  landNow()
  eq(N.ground().kind, "dock")
  runAfter(0.4)
  local s = studies()
  eq(#s, 1); eq(s[1].feedback, nil)
end)

it("语音交给聊天卡（坐在卡上）→ 关卡：收这一轮，落地后返场捧沙漏，不翻沙漏", function()
  boot()
  local Ls = fakeListen()
  F.studying = true
  N.study(true)
  enterStudy()
  Ls.turnEvent("listen_start", nil, "右 ⌥")
  shell("listen")
  Ls.turnEvent("listen_end"); shell("think")
  Ls.turnEvent("task_started"); shell("process")
  local c = fakeChat({ card = true })
  c.open = true                               -- 同 C.open(话, "voice")
  N.hold(true, { voice = true })
  handlers["natsume.card"]("chat", CARD, {})
  eq(N.ground().kind, "card", "前提")
  sent = {}
  c.close()
  eq(turns("cancel"), 1, "收交给卡的这一轮")
  shell("wait")
  runAfter(0.4)
  landNow()
  eq(N.ground().kind, "dock")
  runAfter(0.4)
  local s = studies()
  eq(#s, 1); eq(s[1].feedback, nil)
end)

T.section("#280 美术 0.3.18：返场走返场段，不再重翻沙漏")

-- 第一次进不带 again（外壳走进入段，翻沙漏）；被叫、被点、聊天卡收了后回来、重载后接着专注、渲染器重开后接着专注带 again
-- （外壳走外壳.json「返场段」）；续时不叫姿势；旧包（没有专注陪伴）不带，消息同以前。
-- 在旧头 228f3006 上：期望带 again 的 3 条（点她叫她后返场、重载后接着专注、渲染器重开后接着专注）失败（旧代码返场不带 again），其余 4 条守护照过
local function again(i) local s = studies(); return s[i] and s[i].again end

it("这一轮第一次进：react study 不带 again（走进入段翻沙漏）", function()
  boot17()
  F.studying = true
  eq(N.study(true), true)
  eq(#studies(), 1); eq(again(1), nil); eq(studies()[1].feedback, nil)
end)

it("点她（touch）、叫她（listen → speak）回到候命 0.4 秒后返场：带 again，不带翻沙漏", function()
  boot17()
  F.studying = true
  N.study(true)
  enterStudy()
  fsm("wait", "touch", "反应半拍"); fsm("touch"); fsm("wait")
  eq(runAfter(0.4), 1)
  eq(#studies(), 2); eq(again(2), true, "点她后返场"); eq(studies()[2].feedback, nil)
  enterStudy()
  fsm("listen"); fsm("speak"); fsm("wait")
  eq(runAfter(0.4), 1)
  eq(#studies(), 3); eq(again(3), true, "叫她后返场")
end)

it("重载后接着专注（study.lua 传 flip = false）：第一下就带 again", function()
  boot17()
  F.studying = true
  eq(N.study(true, { flip = false }), true)
  eq(#studies(), 1); eq(again(1), true); eq(studies()[1].feedback, nil)
end)

it("渲染器重开（ready）后接着专注：返场带 again", function()
  boot17()
  F.studying = true
  N.study(true)
  enterStudy()
  N._nativeMessage({ type = "ready", box = { w = 118, h = 141 }, gap = 8 })
  N._nativeMessage({ type = "engine", state = "ready", ["interface"] = 2, ["capabilities"] = CAPS17 })
  fsm("wait")
  runAfter(0.4)
  local s = studies()
  eq(#s, 2); eq(again(2), true)
end)

it("开始时进不了（语音会话里）、回到候命才第一次进：不带 again（这一轮还没翻过）", function()
  boot17()
  fsm("speak")
  F.studying = true
  eq(N.study(true), false)
  fsm("wait")
  eq(runAfter(0.4), 1)
  eq(#studies(), 1); eq(again(1), nil)
end)

it("续时（同一轮又开一次）：不叫姿势（发出后回报没到、已在姿势里都一样）", function()
  boot17()
  F.studying = true
  N.study(true)
  eq(N.study(true), false, "发出后回报没到")
  enterStudy()
  eq(N.study(true), false, "已在姿势里")
  eq(#studies(), 1)
end)

it("旧包（没有专注陪伴）：返场不带 again，消息同以前", function()
  boot()
  F.studying = true
  N.study(true)
  enterStudy()
  fsm("wait", "touch", "反应半拍"); fsm("touch"); fsm("wait")
  runAfter(0.4)
  eq(#studies(), 2); eq(again(1), nil); eq(again(2), nil)
end)

T.section("natsume.lua M.turn：按住说话真开始收音带 ear（PRO-564，侧耳听 → 松手等字）")

local function listenStarts() local o = {}; for _, a in ipairs(calls("turn")) do if a.event == "listen_start" then o[#o + 1] = a end end; return o end

it("turn listen_start 带 ear：原样交给渲染器；不带的（叫夏目、启动器）不带", function()
  boot()
  N.turn("listen_start", { ear = true })
  eq(#listenStarts(), 1); eq(listenStarts()[1].payload.ear, true)
  N.turn("cancel")
  sent = {}
  N.turn("listen_start")
  eq(#listenStarts(), 1); eq(listenStarts()[1].payload.ear, nil)
end)

it("坐在窗口边上开麦：ear 不往下传（沿用坐姿现有处理）", function()
  boot()
  local win = { id = function() return 7 end, frame = function() return { x = 300, y = 600, w = 700, h = 300 } end,
    application = function() return { bundleID = function() return "com.example.x" end } end,
    isFullScreen = function() return false end, isMinimized = function() return false end, isStandard = function() return true end }
  ok(N.standOn(win, 500)); ok(N.sitDown())
  N.turn("listen_start", { ear = true })
  eq(#listenStarts(), 1); eq(listenStarts()[1].payload.ear, nil)
end)


T.section("natsume.lua M.tea：一起喝茶（PRO-635，美术 0.3.23 递茶和碰杯）")

-- 0.3.23 包的能力：递茶姿势、碰杯动作（enabled.json 里启用了）；专注陪伴和三个专注动作还在（专注中发起要用）
local CAPS23 = { ["actions"] = { "点头", "专注翻页", "专注换重心", "专注完成", "碰杯" }, ["poses"] = { "候命", "专注陪伴", "递茶" }, ["walk"] = { "right", "left" } }
local function boot23() boot(CAPS23) end
local function teas() local o = {}; for _, r in ipairs(calls("react")) do if r.kind == "tea" then o[#o + 1] = r end end; return o end
-- 新渲染器：收到 react tea 后报 tea（先反应半拍，再稳在 tea）
local function enterTea() fsm("wait", "tea", "反应半拍"); fsm("tea") end

it("候命稳态：M.tea(true) 发一条 react tea，只出现一只杯；碰杯不进 M.gestures()（从候命播会一帧冒出杯子）", function()
  boot23()
  eq(N.gestures()["碰杯"], nil); eq(N.gesture("碰杯"), false)
  eq(N.teaWhyNot(), nil)
  eq(N.tea(true), true)
  eq(#teas(), 1); eq(cancels(), 0)
  ok(N.teaActive())
  enterTea()
  local r, why = N.tea(true)
  eq(r, false); eq(why, "已经在递茶"); eq(#teas(), 1)
end)

it("点碰杯：先发 gesture 碰杯，再 react cancel（同专注完成）；自己收的不回调 onEnd，再收一次什么都不做", function()
  boot23()
  local ended
  N.tea(true, { onEnd = function(w) ended = w end })
  enterTea()
  eq(N.tea(false, { toast = true }), true)
  same(gestures(), { "碰杯" }); eq(cancels(), 1)
  local g, c = at("gesture", function(a) return a.kind == "碰杯" end), at("react", function(a) return a.kind == "cancel" end)
  ok(g and c and g < c, "先碰杯再 cancel")
  ok(not N.teaActive()); eq(ended, nil)
  eq(N.tea(false), false); eq(cancels(), 1)
end)

it("没点（收起、过期）：只发 react cancel（播递茶退出），不发碰杯", function()
  boot23()
  N.tea(true)
  enterTea()
  eq(N.tea(false), true)
  same(gestures(), {}); eq(cancels(), 1)
  ok(not N.teaActive())
end)

it("递出去、外壳还没报 tea 就收了：照样发 cancel（不然状态机之后进 tea，她一直端着）", function()
  boot23()
  N.tea(true)
  eq(N.tea(false, { toast = true }), true)
  same(gestures(), {}, "状态机还不在 tea：不发碰杯（从候命播会冒出杯子）"); eq(cancels(), 1)
end)

it("被叫（外壳状态离开 tea）：回调 onEnd「被换掉」，不发 cancel（会掐断刚开始的一轮语音）", function()
  boot23()
  local ended = {}
  N.tea(true, { onEnd = function(w) ended[#ended + 1] = w end })
  enterTea()
  fsm("listen", "listen")
  same(ended, { "被换掉" }); eq(cancels(), 0)
  ok(not N.teaActive())
  fsm("wait")
  same(ended, { "被换掉" }, "只回调一次")
end)

it("被拖：拎起覆盖（lead）已发出之后收状态机（cancel），回调 onEnd「被拖」", function()
  boot23()
  local ended
  N.tea(true, { onEnd = function(w) ended = w end })
  enterTea()
  local f = N.webview():frame()
  N.lift(f.x + 50, f.y + f.h - 40)
  eq(ended, "被拖"); eq(cancels(), 1); same(gestures(), {})
  local lead, c = at("lead", function(a) return a.on end), at("react", function(a) return a.kind == "cancel" end)
  ok(lead and c and lead < c, "先 lead 再 cancel：引擎已在拎起覆盖里，状态变化不抢")
  ok(not N.teaActive())
end)

it("包里没有递茶、没启用、坐在窗沿、拎着、被叫着：不发起，回 false 和原因，不发 react", function()
  boot()                                                     -- 旧包：没有递茶和碰杯
  local r, why = N.tea(true)
  eq(r, false); eq(why, "包里没有递茶或碰杯"); eq(#teas(), 0)
  boot23()
  local win = { id = function() return 7 end, frame = function() return { x = 300, y = 600, w = 700, h = 300 } end,
    application = function() return { bundleID = function() return "com.example.x" end } end,
    isFullScreen = function() return false end, isMinimized = function() return false end, isStandard = function() return true end }
  ok(N.standOn(win, 500)); ok(N.sitDown())
  r, why = N.tea(true)
  eq(r, false); eq(why, "坐在窗口边上"); eq(#teas(), 0)
  boot23()
  local f = N.webview():frame()
  N.lift(f.x + 50, f.y + f.h - 40)
  r, why = N.tea(true)
  eq(r, false); eq(why, "拎着或在空中")
  boot23()
  fsm("listen", "listen")
  r, why = N.tea(true)
  eq(r, false); ok(why:find("语音") or why:find("忙"), why); eq(#teas(), 0)
end)

it("递茶期间：不托腮、不做日常小动作；专注也不在这时返场", function()
  boot23()
  N.tea(true)
  enterTea()
  eq(N.dailyWhyNot(true), "递茶中")
  sent = {}
  N.react("idle")
  eq(#calls("react"), 0, "托腮没发")
end)

it("专注中发起：先 react cancel 收专注姿势，回到候命稳态再 react tea；递完回候命后专注照常返场（不翻沙漏），专注标志一直立着", function()
  boot23()
  N.config.studyMove = { 311, 311 }
  F.studying = true
  eq(N.study(true), true)
  enterStudy()
  eq(#studies(), 1)
  eq(N.teaWhyNot(), nil)
  eq(N.tea(true), true)
  eq(cancels(), 1, "先收专注姿势"); eq(#teas(), 0, "候命还没回来，先不递")
  eq(N.studyWhyNot(), "已经在专注姿势", "状态机还在 study")
  fsm("wait")                                                 -- 专注收回候命
  eq(#teas(), 1, "回到候命稳态才递")
  eq(N.studyWhyNot(), "递茶中")
  enterTea()
  eq(runAfter(0.4), 1)                                        -- studyLater 的那一下到点：递茶期间不返场
  eq(#studies(), 1)
  ok(F.studying, "专注标志、计时不动")
  eq(N.tea(false), true)
  eq(cancels(), 2)
  fsm("wait")
  eq(runAfter(0.4), 1)
  eq(#studies(), 2); eq(again(2), true, "返场：不再翻沙漏")
  ok(F.studying)
end)

it("兜底：专注里收了姿势却一直没回到候命、递出去了外壳一直不报 tea：6 秒后放弃、回调 onEnd", function()
  boot23()
  F.studying = true
  N.study(true)
  enterStudy()
  local ended
  N.tea(true, { onEnd = function(w) ended = w end })
  eq(runAfter(6), 1)
  eq(ended, "没等到候命"); ok(not N.teaActive())
  eq(#teas(), 0)
  fsm("wait")
  boot23()
  ended = nil
  N.tea(true, { onEnd = function(w) ended = w end })
  eq(runAfter(6), 1)
  eq(ended, "没进成"); eq(cancels(), 1, "递出去了：收掉")
  boot23()
  N.tea(true)
  enterTea()
  eq(runAfter(6), 0, "报了 tea 就不兜底")
end)

it("渲染器重开：递茶放弃、回调 onEnd，不发 cancel", function()
  boot23()
  local ended
  N.tea(true, { onEnd = function(w) ended = w end })
  enterTea()
  sent = {}
  N._nativeMessage({ type = "ready", box = { w = 118, h = 141 }, gap = 8 })
  eq(ended, "渲染器重开"); eq(cancels(), 0); ok(not N.teaActive())
end)


-- PRO-695：递茶时的几处小问题
local function feedbacks() return calls("feedback") end
local function reacts(k) local o = {}; for _, r in ipairs(calls("react")) do if r.kind == k then o[#o + 1] = r end end; return o end

it("PRO-695 递茶中：复制、粘贴这类系统事件反馈不发动作、回 false；茶一直端着，点碰杯从递茶姿势起播；收了以后反馈照常", function()
  boot23()
  eq(N.tea(true), true)
  enterTea()
  sent = {}
  eq(N.feedback("copied"), false, "递茶中不做反馈（不然收茶，杯子凭空出现）")
  eq(N.feedback("pasted"), false)
  eq(#feedbacks(), 0); eq(cancels(), 0)
  ok(N.teaActive())
  eq(N.tea(false, { toast = true }), true)
  same(gestures(), { "碰杯" }, "从递茶姿势起播碰杯")
  eq(cancels(), 1)
  sent = {}
  eq(N.feedback("copied"), true, "收了以后照常")
  eq(#feedbacks(), 1)
end)

it("PRO-695 递茶中被点、被带字反应换掉：先收递茶回调 onEnd，不再补发 react cancel（会掐掉刚起的反应）", function()
  boot23()
  local ended = {}
  N.tea(true, { onEnd = function(w) ended[#ended + 1] = w end })
  enterTea()
  sent = {}
  N.react("touch", "大了")
  eq(#reacts("touch"), 1, "反应发了一次")
  eq(cancels(), 0, "没有 react cancel")
  eq(#ended, 1); ok(not N.teaActive())
  fsm("wait", "touch", "反应半拍")                              -- 外壳随后离开 tea：递茶已经收了，不再回调
  eq(#ended, 1); eq(cancels(), 0)
end)


N.stop()
T.done()
