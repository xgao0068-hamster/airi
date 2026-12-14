-- #171 共用验收「游戏、开会、专注时只做安静的动作；恢复时不补播已过时的动作」：companion.lua（纯逻辑）和 natsume.lua 里的两处钩子
-- （闲时计时器 scheduleIdle、日常小动作 dailyWhyNot）、日常小动作排着的那一下（票据）。顺手：debug.pose 传包里没有的姿势返回 false（#182 发现）。
-- 假渲染器同 shell_spec.lua（假 hs.task + 假 hs.socket，记下写给它的每一行）；桌面互动换成一个只有标志的假 desktop 服务。
-- 注意：这份会改全局 hs.*，只能在系统 lua + 假 hs 里跑（test/run.sh）。
local T = dofile((debug.getinfo(1, "S").source:match("^@(.*/)") or "./") .. "../../test/framework.lua")
local it, eq, ok = T.it, T.eq, T.ok

local Q = require("plugins.natsume.companion")

-- ---------------------------------------------------------------- 假 desktop 服务：标志同 natsume-desktop 的 flags，quiet() 同它的算法
local function fakeDesktop(flags)
  local F = flags or {}
  return {
    quiet = function() return F.focus or F.meeting or F.game or F.wechat or F.studying or F.appQuiet end,
    studying = function() return F.studying == true end,
    gaming = function() return F.game == true end,
    test = { flags = F },
  }, F
end

T.section("companion.lua：安静的理由")

it("没装桌面互动、什么都没开：不安静，托腮和日常小动作都照做", function()
  eq(Q.why(nil), nil)
  local d = fakeDesktop()
  eq(Q.why(d), nil)
  local q = Q.idle(d)
  ok(q.chin and q.daily)
end)

it("六种理由各自认得出来；同时有几种时报最严的那种", function()
  for flag, why in pairs({ studying = "focus", meeting = "meeting", game = "游戏", focus = "doNotDisturb", wechat = "微信", appQuiet = "quietApps" }) do
    local d = fakeDesktop({ [flag] = true })
    eq(Q.why(d), why, flag)
  end
  eq(Q.why(fakeDesktop({ appQuiet = true, meeting = true, studying = true })), "focus")
  eq(Q.why(fakeDesktop({ wechat = true, game = true })), "游戏")
end)

it("日常小动作六种都不做；托腮只在专注、开会、游戏时不做", function()
  for flag, chin in pairs({ studying = false, meeting = false, game = false, focus = true, wechat = true, appQuiet = true }) do
    local q = Q.idle(fakeDesktop({ [flag] = true }))
    eq(q.daily, false, flag .. " 日常小动作")
    eq(q.chin, chin, flag .. " 托腮")
  end
end)

it("没有标志的 desktop（旧版）：按 studying() / gaming() / quiet() 认", function()
  local F = {}
  local d = { quiet = function() return F.q end, studying = function() return F.s end, gaming = function() return F.g end }
  eq(Q.why(d), nil)
  F.q = true; eq(Q.why(d), "quiet"); eq(Q.idle(d).daily, false); eq(Q.idle(d).chin, true)
  F.g = true; eq(Q.why(d), "游戏")
  F.s = true; eq(Q.why(d), "focus")
  local bad = { quiet = function() error("插件停着") end }
  eq(Q.why(bad), nil, "desktop 的函数报错时当作不安静，不往外抛")
end)

it("票据：开票后 bump 过就作废；到点时这一类被安静的理由挡着也作废；恢复后新开的票照常有效", function()
  local d, F = fakeDesktop()
  local t = Q.ticket("daily")
  ok(Q.valid(t, d))
  F.meeting = true
  local v, why = Q.valid(t, d)
  eq(v, false); eq(why, "meeting")
  F.meeting = false
  ok(Q.valid(t, d), "没 bump：理由没了还有效")
  Q.bump()
  v, why = Q.valid(t, d)
  eq(v, false); eq(why, "作废了")
  ok(Q.valid(Q.ticket("daily"), d))
  F.focus = true
  ok(Q.valid(Q.ticket("chin"), d), "勿扰照旧托腮")
  eq((Q.valid(Q.ticket("daily"), d)), false)
  ok(Q.valid(Q.ticket(), d), "不分类的票只看 bump")
  eq(Q.valid(nil, d), false)
end)


T.section("companion.lua：日常小动作轮换（#242）")

-- 按顺序吐数的假 rand（越界就夹到最后一个），和 math.random(n) 同款
local function seq(...)
  local v, i = { ... }, 0
  return function(n) i = i + 1; local x = v[(i - 1) % #v + 1]; return math.min(math.max(1, x), n) end
end

it("不重复的范围：名单一半往下取整、至少 1、小于名单长度；1 个以下是 0", function()
  eq(Q.recentSpan(0), 0); eq(Q.recentSpan(1), 0)
  eq(Q.recentSpan(2), 1); eq(Q.recentSpan(3), 1); eq(Q.recentSpan(4), 2); eq(Q.recentSpan(5), 2)
  eq(Q.recentSpan(18), 9); eq(Q.recentSpan(21), 10)
end)

it("名单只有一个时照旧挑它（连着也是它）；名单空时 nil", function()
  Q.resetDaily()
  for _ = 1, 3 do eq(Q.pickDaily({ "点头" }), "点头"); Q.didDaily("点头") end
  eq(Q.pickDaily({}), nil); eq(Q.pickDaily(nil), nil)
end)

it("真随机挑 300 次：最近 N 次里都不重复，名单里每个都轮得到", function()
  local names = { "捂嘴笑", "叉腰", "提裙边", "点头", "歪头", "挥手", "鞠躬", "低头看纸", "手放胸口", "撩头发", "抱胸", "背手", "低头", "抬头", "抬膝", "交叉腿", "蹲下", "坐下" }
  local span = Q.recentSpan(#names)
  eq(span, 9)
  Q.resetDaily()
  local got, seen = {}, {}
  for i = 1, 300 do
    local k = Q.pickDaily(names)
    for j = math.max(1, i - span), i - 1 do ok(got[j] ~= k, string.format("第 %d 次「%s」和第 %d 次一样（隔不到 %d 次）", i, k, j, span)) end
    got[i] = k; seen[k] = true; Q.didDaily(k)
  end
  for _, k in ipairs(names) do ok(seen[k], "轮不到「" .. k .. "」") end
end)

it("挑的顺序和传进来的顺序无关（先排序）；rand 总给 1 时也不会紧挨着重复", function()
  Q.resetDaily()
  local a = Q.pickDaily({ "歪头", "点头", "叉腰", "挥手" }, seq(1))
  Q.resetDaily()
  eq(Q.pickDaily({ "挥手", "叉腰", "点头", "歪头" }, seq(1)), a)
  Q.resetDaily()
  local last
  for _ = 1, 10 do
    local k = Q.pickDaily({ "歪头", "点头", "叉腰", "挥手" }, seq(1))
    ok(k ~= last, "紧挨着重复了：" .. k)
    last = k; Q.didDaily(k)
  end
end)

it("只记真做了的：挑了没 didDaily（作废了）不挡下一次；名单两次之间变短也总有得挑", function()
  Q.resetDaily()
  Q.didDaily("点头")
  eq(Q.pickDaily({ "点头", "歪头" }, seq(1)), "歪头")
  eq(Q.pickDaily({ "点头", "歪头" }, seq(1)), "歪头", "上一次挑了歪头但没做：照样还挑歪头，不回头挑点头")
  Q.resetDaily()
  for _, k in ipairs({ "a", "b", "c", "d", "e", "f" }) do Q.didDaily(k) end
  eq(Q.pickDaily({ "e", "f" }, seq(1)), "e", "名单剩两个：只避开上一次")
  eq(#Q.dailyHistory(), 6)
  for i = 1, 100 do Q.didDaily("x" .. i) end
  ok(#Q.dailyHistory() <= 64, "记的条数有上限")
end)

-- ---------------------------------------------------------------- natsume.lua 的钩子（假渲染器）
local sent, sock, every = {}, nil, {}
local function stub() local o = {}; return setmetatable(o, { __index = function() return function() return o end end }) end
hs.socket = { new = function()
  local s = { cb = nil }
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
hs.caffeinate.sessionProperties = function() return {} end          -- 日常小动作看锁屏
hs.webview = { usercontent = { new = function() return { setCallback = function() end } end }, new = function() return stub() end }

local N = require("plugins.natsume.natsume")
local desk, flags = fakeDesktop()
local ctx = { on = function() end, emit = function() end, use = function(s) if s == "desktop" then return desk end end }
local IDLE = 77                    -- 闲时计时器的秒数（start 时给定成固定值，好挑出来跑）

local function connect() for _, t in ipairs(every) do if t.running then t.fn() end end end
local function calls(fn) local o = {}; for _, m in ipairs(sent) do if m.type == "natsume" and m.fn == fn then o[#o + 1] = m.arg end end; return o end
local function runAfter(sec)
  local n, list = 0, {}
  for i, t in ipairs(T.fake.timers) do list[i] = t end     -- 先抄一份：闲时计时器跑完会再排一个同样秒数的
  for _, t in ipairs(list) do
    if t.running and math.abs(t.sec - sec) < 1e-6 then t.running = false; n = n + 1; t.fn() end
  end
  return n
end
-- 起一个就绪的夏目：引擎报能力（一个日常动作、两个姿势），状态机稳在候命，没浮着
local function boot(daily, moves)
  sent, every = {}, {}
  N.stop()
  N.shellOff = nil
  for k in pairs(flags) do flags[k] = nil end
  N.start({ assetsRoot = T.tmp, nativeBin = "/x/natsume-render", idle = { IDLE, IDLE }, dailyChance = daily and 100 or 0, daily = true }, ctx)
  connect()
  N._nativeMessage({ type = "ready", box = { w = 118, h = 141 }, gap = 8 })
  N._nativeMessage({ type = "engine", state = "ready", ["interface"] = 2, ["capabilities"] = { ["actions"] = moves or { "点头" }, ["poses"] = { "候命", "捧沙漏" }, ["walk"] = { "right", "left" } } })
  N._nativeMessage({ type = "state", ["state"] = "wait", ["target"] = "wait", ["stage"] = "稳态", ["sessionTurn"] = 1 })
  sent = {}
end
-- 闲时计时器到点一次（日常小动作排着的 1.5 秒那一下也跑掉），返回这一下发了什么
local function idleTick()
  sent = {}
  eq(runAfter(IDLE), 1, "闲时计时器排着")
  runAfter(1.5)
  local idle, cancel = 0, 0
  for _, r in ipairs(calls("react")) do
    if r.kind == "idle" then idle = idle + 1 elseif r.kind == "cancel" then cancel = cancel + 1 end
  end
  return { idle = idle, gesture = #calls("gesture"), cancel = cancel }
end

T.section("natsume.lua：闲时计时器和日常小动作")

it("平时（守护）：日常小动作照做；关掉日常小动作的几成时照旧托腮", function()
  boot(true)
  eq(N.dailyWhyNot(), nil)
  local r = idleTick()
  eq(r.gesture, 1, "做了日常小动作"); eq(r.idle, 0)
  boot(false)
  r = idleTick()
  eq(r.idle, 1, "托腮"); eq(r.gesture, 0)
end)

it("开会时：闲时计时器到点不做日常小动作、也不托腮；开会结束后恢复", function()
  boot(true)
  flags.meeting = true
  eq(N.dailyWhyNot(), "meeting")
  local r = idleTick()
  eq(r.gesture, 0, "开会不做日常小动作"); eq(r.idle, 0, "开会不托腮"); eq(r.cancel, 0)
  boot(false)
  flags.meeting = true
  eq(idleTick().idle, 0, "开会不托腮")
  flags.meeting = nil
  eq(idleTick().idle, 1, "开完会照旧托腮")
end)

it("专注时：连托腮也不发（免得冲掉专注姿势）；专注结束后日常小动作恢复", function()
  boot(false)
  flags.studying = true
  local r = idleTick()
  eq(r.idle, 0, "专注不托腮"); eq(r.gesture, 0)
  boot(true)
  flags.studying = true
  eq(N.dailyWhyNot(), "focus")
  eq(idleTick().gesture, 0, "专注不做日常小动作")
  flags.studying = nil
  eq(idleTick().gesture, 1, "专注结束后照做")
end)

it("勿扰、微信、安静的应用：不做日常小动作，托腮照旧", function()
  for _, flag in ipairs({ "focus", "wechat", "appQuiet" }) do
    boot(true)
    flags[flag] = true
    local r = idleTick()
    eq(r.gesture, 0, flag .. " 不做日常小动作"); eq(r.idle, 1, flag .. " 托腮照旧")
  end
end)

it("打游戏（原来的规矩，守护）：不托腮、不做日常小动作", function()
  boot(true)
  flags.game = true
  local r = idleTick()
  eq(r.idle, 0); eq(r.gesture, 0)
end)

it("日常小动作排着的那 1.5 秒里开了会：那一下不做（过时了），开完会也不补", function()
  boot(true)
  sent = {}
  eq(runAfter(IDLE), 1)
  eq(#calls("react"), 1, "先回候命"); eq(calls("react")[1].kind, "cancel")
  flags.meeting = true
  eq(runAfter(1.5), 1)
  eq(#calls("gesture"), 0, "到点时在开会，不做")
  flags.meeting = nil
  eq(runAfter(1.5), 0, "没有补的")
  eq(#calls("gesture"), 0)
end)


T.section("natsume.lua：原地待机的日常小动作轮换（#242）")

local MOVES = { "点头", "歪头", "挥手", "叉腰" }        -- 都在启用.json 的「动作」和「日常」里
-- 把 math.random 换成总给最小的那个（挑选里的随机都给 1，闲时计时器的秒数照旧给 a），跑完换回来
local function lowRandom(fn)
  local real = math.random
  math.random = function(a, b) if b then return a end return 1 end
  local okR, err = pcall(fn)
  math.random = real
  if not okR then error(err, 0) end
end
local function gestures() local o = {}; for _, g in ipairs(calls("gesture")) do o[#o + 1] = g.kind end; return o end
-- 闲时到点 n 次，返回依次真发给页面的日常小动作名
local function ticks(n)
  local got = {}
  for _ = 1, n do
    sent = {}
    eq(runAfter(IDLE), 1, "闲时计时器排着")
    runAfter(1.5)
    for _, k in ipairs(gestures()) do got[#got + 1] = k end
  end
  return got
end

it("连着 10 次闲时都做日常小动作：没有紧挨着的重复（守护：以前就避开上一次）", function()
  boot(true, MOVES)
  local got = ticks(10)
  eq(#got, 10)
  for i = 2, #got do ok(got[i] ~= got[i - 1], string.format("第 %d、%d 次都是「%s」", i - 1, i, got[i])) end
end)

it("最近 N 次（名单 4 个 → N = 2）里都不重复：挑选总给第一个时也不会两个来回换", function()
  lowRandom(function()
    boot(true, MOVES)
    local got = ticks(10)
    eq(#got, 10)
    for i = 3, #got do
      ok(got[i] ~= got[i - 1] and got[i] ~= got[i - 2], string.format("第 %d 次「%s」和前两次 %s / %s 重了", i, got[i], got[i - 1], got[i - 2]))
    end
  end)
end)

it("名单只有一个时照旧能挑、每次都做它", function()
  boot(true, { "点头" })
  local got = ticks(3)
  eq(#got, 3)
  for _, k in ipairs(got) do eq(k, "点头") end
end)

it("坐姿专属段不能从站姿口令、轮盘或日常轮换触发", function()
  local seated = { "坐沿换手", "坐沿晃脚", "坐沿往下看", "坐沿碰手" }
  boot(true, seated)
  for _, name in ipairs(seated) do
    eq(N.gestures()[name], nil)
    eq(N.dailyGestures()[name], nil)
  end
  eq(N.seatMove(), false)
  eq(#calls("gesture"), 0)
end)

-- PRO-435（美术 0.3.19）：「换重心」进了启用.json 的「动作」和「日常」，引擎报包里有这段时闲时会挑到它。
-- 在 a37d40c5（enabled.json 还没有换重心）上前两条失败：名单里没有它，dailyWhyNot 报「启用名单里没有日常小动作」、一次也不做
it("PRO-435：包里有「换重心」、启用名单里有它：闲时日常小动作挑到它", function()
  boot(true, { "换重心" })
  eq(N.dailyWhyNot(), nil)
  local got = ticks(2)
  eq(#got, 2)
  for _, k in ipairs(got) do eq(k, "换重心") end
end)

it("PRO-435：「换重心」混在别的日常动作里轮着来，不紧挨着重复", function()
  lowRandom(function()
    boot(true, { "点头", "歪头", "换重心" })
    local got = ticks(9)
    eq(#got, 9)
    local n = 0
    for i, k in ipairs(got) do
      if k == "换重心" then n = n + 1 end
      if i > 1 then ok(k ~= got[i - 1], string.format("第 %d、%d 次都是「%s」", i - 1, i, k)) end
    end
    ok(n >= 2, "9 次里换重心只做了 " .. n .. " 次")
  end)
end)

it("PRO-435 守护：引擎没报这段（旧包）时不挑「换重心」", function()
  boot(true, { "点头", "歪头" })
  local got = ticks(4)
  eq(#got, 4)
  for _, k in ipairs(got) do ok(k ~= "换重心", "包里没有还挑了换重心") end
end)

-- PRO-636（美术 0.3.24，PRO-380）：「抚平围裙」「背手侧看」进了启用.json 的「动作」和「日常」，和「换重心」一起轮换。
-- 在 d223ff2b（enabled.json 还没有这两段）上两条都失败
for _, name in ipairs({ "抚平围裙", "背手侧看" }) do
  it("PRO-636：「" .. name .. "」闲时挑得到，和「换重心」交替做", function()
    boot(true, { name, "换重心" })
    eq(N.dailyWhyNot(), nil)
    local got = ticks(4)
    eq(#got, 4)
    local seen = {}
    for i, k in ipairs(got) do
      seen[k] = (seen[k] or 0) + 1
      if i > 1 then ok(k ~= got[i - 1], string.format("第 %d、%d 次都是「%s」", i - 1, i, k)) end
    end
    eq(seen[name], 2); eq(seen["换重心"], 2)
  end)
end

it("PRO-636：三段原地待机放在一起，每段都轮得到、不紧挨着重复", function()
  math.randomseed(636)
  boot(true, { "换重心", "抚平围裙", "背手侧看" })
  local got = ticks(40)
  eq(#got, 40)
  local seen = {}
  for i, k in ipairs(got) do
    seen[k] = true
    if i > 1 then ok(k ~= got[i - 1], string.format("第 %d、%d 次都是「%s」", i - 1, i, k)) end
  end
  for _, k in ipairs({ "换重心", "抚平围裙", "背手侧看" }) do ok(seen[k], "40 次里没做过「" .. k .. "」") end
end)

it("排着的那一下作废了（1.5 秒里开了会）不算做过：下一次不会回头挑刚做过的那个", function()
  lowRandom(function()
    boot(true, { "点头", "歪头" })
    local a = ticks(1)[1]
    ok(a, "第一次做了")
    sent = {}
    eq(runAfter(IDLE), 1)
    flags.meeting = true
    runAfter(1.5)
    eq(#gestures(), 0, "开会，作废")
    flags.meeting = nil
    local b = ticks(1)[1]
    ok(b and b ~= a, "开完会这一次和上一次真做的「" .. tostring(a) .. "」紧挨着重复了：" .. tostring(b))
  end)
end)

it("排着的那 1.5 秒里叫她（react listen）：到点不再发日常小动作（不把她从倾听里拉走）", function()
  boot(true, MOVES)
  sent = {}
  eq(runAfter(IDLE), 1)
  N.react("listen")
  runAfter(1.5)
  eq(#gestures(), 0, "叫她以后排着的日常小动作还发了")
end)

it("排着的那 1.5 秒里语音一轮开始（turn listen_start）：到点不发", function()
  boot(true, MOVES)
  sent = {}
  eq(runAfter(IDLE), 1)
  N.turn("listen_start")
  runAfter(1.5)
  eq(#gestures(), 0, "语音一轮开始以后排着的日常小动作还发了")
end)

it("排着的那 1.5 秒里把她拖起来：到点不发", function()
  boot(true, MOVES)
  sent = {}
  eq(runAfter(IDLE), 1)
  N.lift(100, 900, true)
  ok(N.lifted(), "拎着")
  runAfter(1.5)
  eq(#gestures(), 0, "拖起来以后排着的日常小动作还发了")
end)

it("排着的那 1.5 秒里 natsume 停了（重载）：到点不出错、不发", function()
  boot(true, MOVES)
  sent = {}
  eq(runAfter(IDLE), 1)
  N.stop()
  runAfter(1.5)
  eq(#gestures(), 0)
end)

it("安静规则照旧挡（守护）：六种理由下轮换不做、也不记", function()
  for _, flag in ipairs({ "studying", "meeting", "game", "focus", "wechat", "appQuiet" }) do
    boot(true, MOVES)
    local before = #Q.dailyHistory()
    flags[flag] = true
    eq(#ticks(3), 0, flag .. " 做了日常小动作")
    eq(#Q.dailyHistory(), before, flag .. " 记了没做的")
    flags[flag] = nil
    eq(#ticks(1), 1, flag .. " 结束后照做（不是因为别的原因一直不做）")
  end
end)

it("间隔没变短（守护）：每次闲时到点只排回一个同样秒数的闲时计时器，一下最多一个动作", function()
  boot(true, MOVES)
  for i = 1, 10 do
    sent = {}
    eq(runAfter(IDLE), 1, "第 " .. i .. " 次闲时计时器")
    local again = 0
    for _, t in ipairs(T.fake.timers) do if t.running and math.abs(t.sec - IDLE) < 1e-6 then again = again + 1 end end
    eq(again, 1, "排回去的闲时计时器")
    runAfter(1.5)
    eq(#gestures(), 1, "这一下（几成给满）做一个")
    eq(runAfter(1.5), 0, "没有额外排着的动作")
  end
end)

it("别的插件直接 react(\"idle\")（natsume-roam 溜达完停下那一下）：专注、开会、游戏时不托腮；勿扰照旧；没事时照旧", function()
  for flag, sends in pairs({ studying = 0, meeting = 0, game = 0, focus = 1 }) do
    boot(false)
    flags[flag] = true
    N.react("idle")
    local n = 0
    for _, r in ipairs(calls("react")) do if r.kind == "idle" then n = n + 1 end end
    eq(n, sends, flag)
  end
  boot(false)
  N.react("idle")
  eq(#calls("react"), 1, "没事时照旧托腮")
end)

it("停下夏目时日常小动作排着的那 1.5 秒一起停掉：停了马上又起，不发旧的那一下", function()
  boot(true)
  eq(runAfter(IDLE), 1)
  local pending
  for _, t in ipairs(T.fake.timers) do if t.running and math.abs(t.sec - 1.5) < 1e-6 then pending = t end end
  ok(pending, "排着 1.5 秒那一下")
  N.stop()
  ok(not pending.running, "停掉了")
  ok(N.dailyTimer == nil)
  boot(true)
  eq(runAfter(1.5), 0, "新起来以后没有旧的那一下")
  eq(#calls("gesture"), 0)
end)

T.section("natsume.lua：dailyMove(true) 的拒绝原因和强制放过哪些闸门（#242 第 10 步）")

-- 页面推一条状态（同渲染器的 state）
local function shell(st) N._nativeMessage({ type = "state", ["state"] = st, ["target"] = st, ["stage"] = "稳态", ["sessionTurn"] = 1 }) end
local function lastLog() return N.log[#N.log] or "" end

it("被挡时返回第二个值（固定的原因）并记一行日志；没轮到几成时返回「没轮到」、不记", function()
  boot(false, MOVES)
  flags.meeting = true
  local date = os.date
  os.date = function(format, when) return date("!" .. format, when or 0) end
  local ran, r, why = pcall(N.dailyMove, true)
  os.date = date
  ok(ran, r)
  eq(r, false); eq(why, "meeting")
  eq(lastLog(), "00:00:00 日常小动作没做：meeting（强制）")
  flags.meeting = nil
  local n = #N.log
  r, why = N.dailyMove()                    -- boot(false)：几成是 0
  eq(r, false); eq(why, "没轮到")
  eq(#N.log, n, "没轮到不记日志")
  eq(runAfter(1.5), 0); eq(#gestures(), 0)
end)

it("叫过她、清掉倾听、页面已稳在候命（还浮着等 backDelay 退回）：dailyMove(true) 照样排上，1.5 秒后真发", function()
  boot(false, MOVES)
  N.react("listen"); shell("listen")
  N.react("cancel"); shell("wait")
  N._nativeMessage({ type = "settled" })
  eq(N.dailyWhyNot(), "还浮在前面", "不强制照旧不做（闲时计时器本来也不在浮着时做）")
  sent = {}
  local r, why = N.dailyMove(true)
  eq(r, true, tostring(why))
  eq(runAfter(1.5), 1)
  eq(#gestures(), 1, "到点又被「浮在前面」作废了")
  eq(#Q.dailyHistory() > 0, true)
end)

it("已经在候命时再 react cancel（页面不会再报 settled，一直浮着）：dailyMove(true) 照样做", function()
  boot(false, MOVES)
  N.react("cancel")                          -- float() 了，状态没变：等不到 settled
  sent = {}
  local r, why = N.dailyMove(true)
  eq(r, true, tostring(why))
  runAfter(1.5)
  eq(#gestures(), 1)
end)

it("你走开了（idleTime > 300）：不强制照挡，强制放过（hs -c 不算键鼠输入）", function()
  local real = hs.host.idleTime
  hs.host.idleTime = function() return 400 end
  local okR, err = pcall(function()
    boot(false, MOVES)
    eq(N.dailyWhyNot(), "你走开了")
    local r, why = N.dailyMove(true)
    eq(r, true, tostring(why))
    runAfter(1.5)
    eq(#gestures(), 1)
  end)
  hs.host.idleTime = real
  if not okR then error(err, 0) end
end)

it("强制放过「浮着等退回」以后，1.5 秒里叫她 / 语音一轮开始 / 拖起来：照样作废、不记进轮换", function()
  for _, how in ipairs({ "listen", "listen_start", "lift" }) do
    boot(false, MOVES)
    N.react("cancel")                        -- 浮着等退回
    local before = #Q.dailyHistory()
    sent = {}
    local r, why = N.dailyMove(true)
    eq(r, true, how .. " " .. tostring(why))
    if how == "listen" then N.react("listen")             -- 页面的状态还没推回来：靠 floatSeq 认出被打断
    elseif how == "listen_start" then N.turn("listen_start")
    else N.lift(100, 900, true) end
    runAfter(1.5)
    eq(#gestures(), 0, how .. "：排着的日常小动作还发了")
    eq(#Q.dailyHistory(), before, how .. "：作废的记进了轮换")
    ok(lastLog():find("日常小动作作废", 1, true), how .. " " .. lastLog())
  end
end)

it("强制也不放过：聊天卡开着、正在反应、气泡开着、拎着、专注 / 开会 / 游戏 / 勿扰 / 微信 / 安静应用", function()
  local cases = {
    { "聊天卡", function() N.hold(true) end, "聊天开着" },
    { "反应中", function() N.react("listen"); shell("listen") end, "还浮在前面" },
    { "bubble", function() N._nativeMessage({ type = "bubble", w = 120, h = 40 }) end, "气泡开着（在说话）" },
    { "拎着", function() N.lift(100, 900, true) end, "拎着或在空中" },
  }
  for flag, why in pairs({ studying = "focus", meeting = "meeting", game = "游戏", focus = "doNotDisturb", wechat = "微信", appQuiet = "quietApps" }) do
    cases[#cases + 1] = { flag, function() flags[flag] = true end, why }
  end
  for _, c in ipairs(cases) do
    boot(false, MOVES)
    c[2]()
    sent = {}
    local r, why = N.dailyMove(true)
    eq(r, false, c[1]); eq(why, c[3], c[1])
    eq(runAfter(1.5), 0, c[1] .. "：被挡了还排了")
    eq(#gestures(), 0, c[1])
    N._nativeMessage({ type = "bubble", w = 0, h = 0 })   -- 气泡不随 stop 清掉：收回，免得漏到后面的用例
  end
end)

it("强制、没浮着时排上，1.5 秒里叫她照样作废（守护：第 8 步）", function()
  boot(false, MOVES)
  sent = {}
  eq(N.dailyMove(true), true)
  N.react("listen")
  runAfter(1.5)
  eq(#gestures(), 0)
  ok(lastLog():find("日常小动作作废：", 1, true), lastLog())
end)

T.section("natsume.lua：浮起后等不到 settled 的兜底退回（#242，新 MBP 在 43b3261b 上确认）")

local WATCH = 3 + 2                -- backDelay（默认 3）+ 2 秒
-- start 时排的 5 秒预热（M.warmTimer）秒数和兜底一样：先停掉，免得 runAfter(WATCH) 把它也跑了
local function boot2(daily, moves) boot(daily, moves); if N.warmTimer then N.warmTimer:stop() end end

it("已经在候命时再 react cancel（页面不再报 settled）：backDelay + 2 秒后自己退回桌面层，闲时计时器恢复", function()
  boot2(false, MOVES)
  N.react("cancel")
  ok(not N.calm(), "cancel 后浮起来了")
  eq(idleTick().idle, 0, "浮着时闲时那一下不托腮（就是 Mac 上看到的停住）")
  eq(runAfter(WATCH), 1, "没有兜底计时器")
  ok(N.calm(), "到点还浮着")
  ok(lastLog():find("自己退回桌面层", 1, true), lastLog())
  eq(idleTick().idle, 1, "退回后闲时照旧托腮")
  boot2(true, MOVES)
  N.react("cancel")
  eq(N.dailyWhyNot(), "还浮在前面")
  runAfter(WATCH)
  eq(N.dailyWhyNot(), nil, "退回后日常小动作照做")
  eq(idleTick().gesture, 1)
end)

it("兜底到点时还在倾听（外壳不稳）不退；之后外壳回到候命、没报 settled，下一次到点再退", function()
  boot2(false, MOVES)
  N.react("listen"); shell("listen")
  eq(runAfter(WATCH), 1)
  ok(not N.calm(), "倾听中被兜底退回了")
  shell("wait")                    -- 不发 settled
  eq(runAfter(WATCH), 1, "没再排一次兜底")
  ok(N.calm(), "回到候命后兜底没退回")
end)

it("兜底不误退回（守护）：聊天卡开着时到点不退，收起后照常 backDelay 退回；倾听里报了 settled 的照常走 settled 那一路", function()
  boot2(false, MOVES)
  N.hold(true)
  runAfter(WATCH); runAfter(WATCH)
  ok(not N.calm(), "聊天卡开着被退回了")
  N.hold(false)
  runAfter(3)
  ok(N.calm(), "收起聊天卡后没退回")
  boot2(false, MOVES)
  N.react("listen"); shell("listen")
  N.react("cancel"); shell("wait")
  N._nativeMessage({ type = "settled" })
  runAfter(3)
  ok(N.calm(), "settled 后没退回")
end)

T.section("natsume.lua：被当前窗口挡着只算真窗口（#242，新 MBP 在 28b54738 上实测）")

-- 焦点对象：o.id / o.role / o.standard；框是整块屏（Finder 桌面就是这么大）
local function focusWin(o)
  local app = { bundleID = function() return "com.apple.finder" end }
  return { application = function() return app end, id = function() return o.id end, role = function() return o.role end,
    isStandard = function() return o.standard end, screen = function() return SCR end,
    frame = function() return { x = 0, y = 0, w = 1512, h = 982 } end }
end
local function withFocus(w, fn)
  local real = hs.window.focusedWindow
  hs.window.focusedWindow = function() return w end
  local okR, err = pcall(fn)
  hs.window.focusedWindow = real
  if not okR then error(err, 0) end
end

it("Finder 前台、没有普通窗口（焦点对象是整屏的桌面 AXScrollArea、id 0）：不算被挡着，日常小动作照做", function()
  withFocus(focusWin({ id = 0, role = "AXScrollArea", standard = false }), function()
    boot(true, MOVES)
    eq(N.dailyWhyNot(), nil)
    eq(idleTick().gesture, 1)
  end)
end)

it("真窗口盖住她（标准窗口、对话框）：照样算被挡着（守护）", function()
  for _, o in ipairs({ { id = 4321, role = "AXWindow", standard = true }, { id = 4322, role = "AXWindow", standard = false } }) do
    withFocus(focusWin(o), function()
      boot(true, MOVES)
      eq(N.dailyWhyNot(), "被当前窗口挡着", tostring(o.id))
      eq(idleTick().gesture, 0, tostring(o.id))
    end)
  end
end)

T.section("「安静的应用」切走后马上放行（#242 第 12 步，新 MBP 在 7ee1dc10 上实测）")

it("判断前先调 desktop.refreshApp 按真前台重对：切到 Finder 后 dailyWhyNot() 立刻是 nil；还在 Terminal 时照旧挡", function()
  local front = "com.apple.Terminal"
  desk.refreshApp = function() flags.appQuiet = front == "com.apple.Terminal" or nil end
  local okR, err = pcall(function()
    boot(true, MOVES)
    flags.appQuiet = true
    eq(N.dailyWhyNot(), "quietApps", "Terminal 在前台")
    front = "com.apple.finder"                -- 切走了，激活回调没清标志
    eq(N.dailyWhyNot(), nil, "切到 Finder 后还是安静应用")
    eq(Q.why(desk), nil)
  end)
  desk.refreshApp = nil
  if not okR then error(err, 0) end
end)

T.section("natsume.debug.pose")

it("包里没有的姿势返回 false、不发试姿势；有的照旧 true；nil 还原照旧 true", function()
  boot(false)
  local r, why = N.debug.pose("没有这个姿势")
  eq(r, false)
  ok(type(why) == "string" and why:find("没有这个姿势", 1, true), tostring(why))
  eq(#calls("tryPose"), 0)
  eq(N.debug.pose("捧沙漏"), true)
  eq(calls("tryPose")[1].name, "捧沙漏")
  eq(N.debug.pose(nil), true)
  eq(calls("tryPose")[2].name, false)
end)

N.stop()
T.done()
