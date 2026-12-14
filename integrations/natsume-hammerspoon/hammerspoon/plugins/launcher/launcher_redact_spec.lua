-- launcher.log 去敏（#246）：从各个入口塞带标记的应用名、bundle ID、窗口标题、搜索词、台词、路径、网址、报错，
-- 默认（详细日志开着、调试开关关着）写出来的行里一个标记都不能有，只有类别和数字；计时字段、事件名照旧。
-- 调试开关 require("core.redact").config.logRaw 打开时才记原文。读的是真写出来的 launcher.log（M.trace.path）。
-- 网页、热键、窗口、应用都是假的；「打开」只看假 hs.task 收到的 /usr/bin/open，测试自己喂退出码和报错。
local T = dofile((debug.getinfo(1, "S").source:match("^@(.*/)") or "./") .. "../../test/framework.lua")
local it, ok = T.it, T.ok

local okR, RD = pcall(require, "core.redact")         -- 旧代码（7b6c9132）没有这个模块：开关当它不存在，旧代码一直记原文
if not okR then RD = { config = {} } end

local HOME = os.getenv("HOME") or "/Users/someone"
local MARK = "ZZ标记"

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
hs.pasteboard = { setContents = function() end }
local pwNew = hs.pathwatcher.new
hs.pathwatcher.new = function(path, fn) cap.pw = fn; return pwNew(path, fn) end

local function fakeApp(pid, name)
  return { pid = function() return pid end, name = function() return name end, bundleID = function() return "x." .. name end,
    path = function() return "/Applications/" .. name .. ".app" end, activate = function() end, kind = function() return 1 end }
end
local front = fakeApp(100, "ZZ标记应用")
hs.application.frontmostApplication = function() return front end
hs.application.runningApplications = function() return {} end
-- 失焦时看的那个窗口：标题、所属应用都带标记
hs.window = { focusedWindow = function()
  return { title = function() return "ZZ标记标题 - 我的文档" end, application = function() return front end }
end }

local M = require("plugins.launcher.launcher")
M.config.appDirs = { T.tmp }
M.config.extraApps = {}
M.config.panes = {}
M.config.logDetail = true
M.start()
T.fake.fire()                                         -- 拼页（下一拍）
cap.onMessage({ body = { type = "ready" } })

local function page(msg) cap.onMessage({ body = msg }) end
local function opens()
  local o = {}
  for _, t in ipairs(T.fake.tasks) do if t.path == "/usr/bin/open" then o[#o + 1] = t end end
  return o
end
local function reopen(opts)
  if M.visible() then M.hide(false, "测试") end
  T.fake.fire()
  M.show(opts)
  ok(M.visible(), "呼出来了")
  return M.seq()
end
local function grab(fn)
  local n0 = #(T.read(M.trace.path) or "")
  fn()
  return (T.read(M.trace.path) or ""):sub(n0 + 1)
end
local function clean(text)
  local at = text:find(MARK, 1, true)
  ok(not at, "launcher.log 里不该有原文：" .. (at and text:sub(math.max(1, at - 80), at + 60) or ""))
  ok(not text:find(HOME .. "/", 1, true), "launcher.log 里不该有主目录下的路径")
end

T.section("默认：只记类别和数字")

it("呼出：预填搜索词、语音唤醒词、前台应用只记类别；计时字段照旧；开着再呼出（show.skip）也一样", function()
  local text = grab(function()
    reopen({ query = "ZZ标记搜索", voice = { state = "ack", word = "ZZ标记台词" } })
    T.fake.fire()                                     -- 下一拍切输入法（ime 行）
    M.show({ query = "ZZ标记搜索" })                  -- 开着又来一次：show.voice / show.skip
    M.hide(false, "测试")
    M.show({ query = "ZZ标记搜索" })
  end)
  T.has(text, " show {", "有 show 行")
  T.has(text, '"query":"6字·混合"', "搜索词只记几个字、哪一类")
  T.has(text, '"voice":"6字·混合"', "唤醒词同样")
  T.has(text, '"frontBundle":"其他"', "前台应用只记类别")
  T.has(text, '"front":"其他"')
  T.has(text, '"openMs":', "计时字段照旧")
  T.has(text, '"openBytes":')
  T.has(text, " show.skip {", "有 show.skip 行")
  clean(text)
end)

it("网页发来的 enter：输入框里的字、选中那行和第一行的名字只记几个字", function()
  local gen = reopen()
  local text = grab(function()
    page({ type = "log", ev = "enter", q = "ZZ标记搜索", name = "ZZ标记应用", first = "ZZ标记应用", mode = "files",
      sel = 0, rows = 3, kind = "app", gen = gen })
  end)
  T.has(text, " enter {", "有 enter 行")
  T.has(text, '"q":"6字·混合"')
  T.has(text, '"rows":3', "数字照旧")
  T.has(text, '"kind":"app"', "行种类照旧")
  clean(text)
end)

it("打开应用（冷启动、open -b 失败再按路径）：应用名、路径、bundle ID、open 的报错只记类别", function()
  local gen = reopen()
  local text = grab(function()
    page({ type = "open", path = "/Applications/ZZ标记应用.app", bundleID = "x.ZZ标记应用", gen = gen })
    local o = opens()
    ok(o[1], "起了 open -b")
    if o[1] then o[1].cb(1, "", "LSOpen 打不开 /Applications/ZZ标记应用.app（ZZ标记应用）(-10814)") end
    local o2 = opens()
    ok(o2[2], "退回按路径开")
    if o2[2] then o2[2].cb(0, "", "") end
    T.fake.fire()                                     -- 0.5 秒、2 秒看一眼前台（launch.check），10 秒没到前台（launch.front）
  end)
  T.has(text, " launch {", "有 launch 行")
  T.has(text, '"how":"open -b"', "怎么开的照旧")
  T.has(text, '"path":"应用目录 应用"', "路径只记在哪一类地方、是应用")
  T.has(text, '"err":"LSOpen (-10814)"', "报错只记类型和错误码")
  T.has(text, '"hideMs":', "计时字段照旧")
  T.has(text, " launch.check {", "有 launch.check 行")
  T.has(text, " launch.front {", "有 launch.front 行")
  clean(text)
end)

it("失焦收起：窗口标题、抢焦点的应用、刚打开的应用只记类别", function()
  reopen()
  local text = grab(function()
    local was = front
    front = fakeApp(200, "ZZ标记别的应用")
    cap.window("focusChange", nil, false)
    T.fake.advance(150)
    T.fake.fire()                                     -- 0.15 秒后判定：前台换了 → hide.lost、hide
    T.fake.fire()                                     -- 0.3 秒后再看一眼前台（hide.front）
    front = was
  end)
  T.has(text, " hide.lost {", "有 hide.lost 行")
  T.has(text, '"focusTitle":"', "窗口标题那一项还在（只是类别）")
  T.has(text, " hide {", "有 hide 行")
  T.has(text, '"why":"blur"', "收起原因照旧")
  T.has(text, " hide.front {", "有 hide.front 行")
  clean(text)
end)

it("打开文件、网址：路径、网址、网页应用、报错只记类别", function()
  local text = grab(function()
    reopen()
    page({ type = "openPath", path = HOME .. "/Documents/ZZ标记文件.pdf", gen = M.seq() })
    local o = opens()
    if o[1] then o[1].cb(1, "", "The file " .. HOME .. "/Documents/ZZ标记文件.pdf does not exist.") end
    reopen()
    page({ type = "openURL", url = "https://example.com/ZZ标记网址?q=ZZ标记搜索", app = "ZZ标记网页应用", gen = M.seq() })
    local o2 = opens()
    if o2[2] then o2[2].cb(1, "", "打不开 ZZ标记网址") end
  end)
  T.has(text, " openPath {", "有 openPath 行")
  T.has(text, '"path":"主目录 .pdf"')
  T.has(text, '"err":"does not exist"')
  T.has(text, " openURL {", "有 openURL 行")
  T.has(text, '"url":"https"')
  clean(text)
end)

it("插件经 M.event 写的（开命令行的文件夹）、应用文件夹变动：路径只记类别", function()
  local text = grab(function()
    M.event("terminal", { path = HOME .. "/ZZ标记目录", why = "finder", src = "启动器", ms = 3 })
    ok(cap.pw, "应用文件夹监视起来了")
    cap.pw({ T.tmp .. "/ZZ标记应用.app/Contents/Info.plist" })
  end)
  T.has(text, ' terminal {', "有 terminal 行")
  T.has(text, '"path":"主目录"')
  T.has(text, '"why":"finder"', "原因照旧")
  T.has(text, ' appdir {', "有 appdir 行")
  clean(text)
end)

it("网页 ready 时插件出错：错误原文只记代码位置和类型", function()
  if M.visible() then M.hide(false, "测试") end
  local text = grab(function()
    local undo = M.register({ name = "zz-bad", ready = function() error("读 ZZ标记标题 出错：" .. HOME .. "/ZZ标记文件") end })
    T.fake.fire()                                     -- 重新拼页
    page({ type = "ready" })
    for _ = 1, 30 do T.fake.fire() end                -- 分片推完
    undo()
    T.fake.fire()
    page({ type = "ready" })
    for _ = 1, 30 do T.fake.fire() end
  end)
  T.has(text, '"where":"ready 分片"', "有出错那一行")
  T.has(text, 'launcher_redact_spec.lua:', "代码位置照记")
  clean(text)
end)

T.section("调试开关打开：记原文")

it("logRaw = true：搜索词、行名、路径记原文；关上又回到去敏", function()
  RD.config.logRaw = true
  local text = grab(function()
    local gen = reopen({ query = "ZZ标记搜索" })
    page({ type = "log", ev = "enter", q = "ZZ标记搜索", name = "ZZ标记应用", gen = gen })
    page({ type = "openPath", path = HOME .. "/Documents/ZZ标记文件.pdf", gen = gen })
    local o = opens()
    if o[1] then o[1].cb(0, "", "") end               -- openPath 那一行在 open 跑完时记
  end)
  RD.config.logRaw = false
  T.has(text, '"query":"ZZ标记搜索"', "搜索词原文")
  T.has(text, '"name":"ZZ标记应用"', "行名原文")
  T.has(text, HOME .. "/Documents/ZZ标记文件.pdf", "路径原文")
  if okR then
    local again = grab(function() reopen({ query = "ZZ标记搜索" }) end)
    clean(again)
  end
end)

T.done()
