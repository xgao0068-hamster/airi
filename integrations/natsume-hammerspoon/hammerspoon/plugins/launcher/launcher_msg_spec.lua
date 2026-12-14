-- 启动器 Lua 这边收网页消息、失焦判断（#165 一次呼出只执行一次、#166 旧面板的点击不关新面板）。
-- 用真的 onMessage（经 usercontent 回调进来）、真的窗口失焦回调和鼠标监听回调；网页、热键、窗口都是假的，
-- 「打开应用」只看假 hs.task 收到了几个 /usr/bin/open，不真打开。
local T = dofile((debug.getinfo(1, "S").source:match("^@(.*/)") or "./") .. "../../test/framework.lua")
local it, eq, ok = T.it, T.eq, T.ok

local cap = { js = {} }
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
    function w:windowCallback(fn) cap.window = fn; return self end
    function w:evaluateJavaScript(src) cap.js[#cap.js + 1] = src; return self end
    function w:show() cap.shown = (cap.shown or 0) + 1; return self end
    return w
  end,
}
hs.eventtap.new = function(_, fn) cap.click = fn; return stub() end
hs.eventtap.event.types.leftMouseDown, hs.eventtap.event.types.rightMouseDown = 1, 3
hs.timer.delayed = { new = function() return stub() end }
hs.canvas = { windowLevels = { modalPanel = 8 } }
hs.mouse = { getCurrentScreen = function() return { fullFrame = function() return { x = 0, y = 0, w = 1440, h = 900 } end } end }
hs.keycodes = { currentSourceID = function() return "com.apple.keylayout.ABC" end, currentMethod = function() return nil end }
hs.host.interfaceStyle = function() return nil end
hs.window = { focusedWindow = function() return nil end }
hs.pasteboard = { setContents = function(s) cap.pasted = s end }
local function fakeApp(pid, name)
  return { pid = function() return pid end, name = function() return name end, bundleID = function() return "x." .. name end,
    path = function() return "/Applications/" .. name .. ".app" end, activate = function() end, kind = function() return 1 end }
end
local front = fakeApp(100, "Finder")
hs.application.frontmostApplication = function() return front end
hs.application.runningApplications = function() return {} end

local M = require("plugins.launcher.launcher")
M.config.appDirs = { T.tmp }
M.config.extraApps = {}
M.config.panes = {}
M.config.logDetail = false
M.start()
T.fake.fire()                                         -- 拼页（下一拍）
cap.onMessage({ body = { type = "ready" } })

local function page(msg) cap.onMessage({ body = msg }) end
local function opens()
  local n = 0
  for _, t in ipairs(T.fake.tasks) do if t.path == "/usr/bin/open" then n = n + 1 end end
  return n
end
local function reopen()
  if M.visible() then M.hide(false, "测试") end
  T.fake.fire()
  M.show()
  ok(M.visible(), "呼出来了")
  return M.seq()
end

T.section("#165 一次呼出只执行一次（Lua 这边）")

it("同一次呼出连着来两条 open：只开一次", function()
  local gen = reopen()
  page({ type = "open", path = "/Applications/Safari.app", gen = gen })
  page({ type = "open", path = "/Applications/Safari.app", gen = gen })
  eq(opens(), 1)
  eq(M.visible(), false)
end)

it("老网页不带代号也一样：第一条收起后第二条不做", function()
  reopen()
  page({ type = "open", path = "/Applications/Safari.app" })
  page({ type = "copy", text = "x" })
  eq(opens(), 1)
  eq(cap.pasted, nil, "没走到复制")
end)

it("上一次呼出的迟到消息：丢掉；这次的照常开一个", function()
  local old = reopen()
  local gen = reopen()
  ok(gen ~= old)
  page({ type = "open", path = "/Applications/Old.app", gen = old })
  eq(opens(), 0, "旧面板的不做")
  ok(M.visible(), "也不收起新面板")
  page({ type = "hide", why = "Esc", gen = old })
  ok(M.visible(), "旧面板的 Esc 不收起新面板")
  page({ type = "open", path = "/Applications/New.app", gen = gen })
  eq(opens(), 1)
end)

it("收起以后还能用语音、别的插件直接调动作（不经网页）", function()
  reopen()
  M.hide(false, "测试")
  M.actions.openPath("/tmp/x")
  eq(opens(), 1)
end)

it("收起以后、代号对不上的日志照样记；ready 照样重送应用列表", function()
  local old = reopen()
  reopen()
  M.hide(false, "测试")
  M.config.logDetail = true
  local okR, RD = pcall(require, "core.redact")       -- #246 起默认去敏：这里要对上原文，打开调试开关
  if okR then RD.config.logRaw = true end
  page({ type = "log", ev = "enter", q = "日志标记-165", gen = old })   -- 旧面板的、而且已经收起
  if okR then RD.config.logRaw = false end
  M.config.logDetail = false
  local log = T.read(M.trace.path) or ""
  T.has(log, "日志标记-165", "日志写进了 launcher.log")
  T.has(log, " enter ", "事件名照旧")
  local before = #cap.js
  page({ type = "ready", gen = old })
  local sentApps = false
  for i = before + 1, #cap.js do if cap.js[i]:find("window.launcher.setApps(", 1, true) then sentApps = true end end
  ok(sentApps, "ready 后重送了应用列表（pushAll 跑了）")
  -- 同样是收着、旧代号的普通消息就丢掉，对照上面两种不受影响
  page({ type = "open", path = "/Applications/Safari.app", gen = old })
  eq(opens(), 0)
end)

T.section("#166 上一次面板的点击不收起新面板")

local function lose() cap.window("focusChange", nil, false) end

it("点了上一轮的面板，100 毫秒后重开，新面板失焦但前台没换：不收起，把键盘拿回来", function()
  reopen()
  cap.click()                                         -- 点上一轮面板里的一行
  page({ type = "hide", why = "点了", gen = M.seq() })
  eq(M.visible(), false)
  T.fake.advance(100)
  T.fake.fire()
  M.show()
  local shows = cap.shown or 0
  lose()
  T.fake.advance(150)
  T.fake.fire()
  ok(M.visible(), "新面板还开着")
  ok((cap.shown or 0) > shows, "重新拿键盘")
end)

it("新面板开着时真点了别处：收起", function()
  reopen()
  T.fake.advance(500)
  cap.click()
  lose()
  T.fake.advance(150)
  T.fake.fire()
  eq(M.visible(), false)
end)

it("对照：没有上一轮点击，同前台失焦，保持显示", function()
  reopen()
  T.fake.advance(1000)
  lose()
  T.fake.advance(150)
  T.fake.fire()
  ok(M.visible())
end)

it("前台换成别的应用：照常收起", function()
  reopen()
  T.fake.advance(1000)
  local was = front
  front = fakeApp(200, "Mail")
  lose()
  T.fake.advance(150)
  T.fake.fire()
  front = was
  eq(M.visible(), false)
end)

T.section("PRO-670 给插件的呼出编号")

it("开着时 round() 是这一次的编号；收着时没有", function()
  local gen = reopen()
  eq(M.round(), gen)
  M.hide(false, "测试")
  eq(M.round(), nil)
end)

T.done()
