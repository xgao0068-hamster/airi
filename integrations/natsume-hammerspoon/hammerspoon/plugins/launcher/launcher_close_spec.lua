-- PRO-430 收起：网页淡出放完（发 closed）才藏窗口，不再只按 Lua 自己的 60ms 计时藏（MBPM5 实测窗口在不透明度 0.19–0.36 时就没了）。
-- closed 没来时兜底计时照样藏；上一轮迟到的 closed、收起后马上又呼出的，都不能把新面板藏掉。
-- 用真的 fromPage（经 usercontent 回调进来）；网页、窗口都是假的，只数假窗口的 hide 调了几次。假环境照抄 launcher_msg_spec.lua。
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
    function w:hide() cap.hidden = (cap.hidden or 0) + 1; return self end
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

-- 这一轮还在等着的兜底计时（假 hs 不按时间走，只看登记的秒数）
local function pending()
  local n = 0
  for _, t in ipairs(T.fake.timers) do if t.running and math.abs(t.sec - (M.config.closeDelay + M.config.closeSlack)) < 1e-9 then n = n + 1 end end
  return n
end
local function open()
  T.fake.fire()
  M.show()
  ok(M.visible(), "呼出来了")
  return M.seq()
end
local function escHide()
  page({ type = "hide", why = "Esc", gen = M.seq() })
  eq(M.visible(), false, "收起了")
end

T.section("PRO-430 网页淡出放完才藏窗口")

-- 旧代码：closed 在 fromPage 里当成「已经收起」丢掉，窗口只靠 60ms 计时藏
it("收起后先不藏；网页发来这一轮的 closed 就藏，兜底计时作废", function()
  local gen = open()
  local before = cap.hidden or 0
  escHide()
  eq(cap.hidden or 0, before, "Lua 发了 close，窗口还在等淡出")
  eq(pending(), 1, "登记了兜底计时")
  page({ type = "closed", gen = gen })
  eq((cap.hidden or 0) - before, 1, "closed 一到就藏")
  eq(pending(), 0, "兜底计时停掉了")
  T.fake.fire()
  eq((cap.hidden or 0) - before, 1, "不会再藏一次")
end)

it("closed 没来：兜底计时到点照样藏", function()
  open()
  local before = cap.hidden or 0
  escHide()
  T.fake.fire()
  eq((cap.hidden or 0) - before, 1)
end)

it("兜底时间比收起动画长：closeSlack 至少 150ms", function()
  ok(M.config.closeSlack >= 0.15, "closeSlack = " .. tostring(M.config.closeSlack))
end)

it("上一轮迟到的 closed 不理", function()
  local old = open()
  escHide()
  local gen = open()
  ok(gen ~= old, "换了代号")
  escHide()
  local before = cap.hidden or 0
  page({ type = "closed", gen = old })
  eq(cap.hidden or 0, before, "旧代号的 closed 不藏")
  page({ type = "closed", gen = gen })
  eq((cap.hidden or 0) - before, 1, "这一轮的才藏")
end)

it("收起后马上又呼出：淡出那一轮的 closed 迟到也不藏新面板", function()
  open()
  escHide()
  local gen = M.seq()
  M.show()
  ok(M.visible())
  local before = cap.hidden or 0
  page({ type = "closed", gen = gen })
  page({ type = "closed" })
  eq(cap.hidden or 0, before, "新面板开着，不藏")
  ok(M.visible())
end)

it("动画全关（animate = false）：不等网页，0 秒就藏", function()
  M.config.animate = false
  open()
  local before = cap.hidden or 0
  escHide()
  local zero = 0
  for _, t in ipairs(T.fake.timers) do if t.running and t.sec == 0 then zero = zero + 1 end end
  M.config.animate = true
  ok(zero >= 1, "登记的是 0 秒的计时")
  T.fake.fire()
  eq((cap.hidden or 0) - before, 1)
end)

T.done()
