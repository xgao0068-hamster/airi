-- 通过网页消息、插件回调和假目录监视验证 ready、重扫和剪贴板推送。
local T = dofile((debug.getinfo(1, "S").source:match("^@(.*/)") or "./") .. "../../test/framework.lua")
local it, eq, ok = T.it, T.eq, T.ok
local U = require("core.util")

local PY = require("plugins.launcher.pinyin")
PY.dir = T.tmp .. "/启动器"                     -- 应用包缓存、拼音缓存都写临时目录（launcher.lua 载入时就定了路径）
PY.file = PY.dir .. "/拼音.json"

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
    function w:evaluateJavaScript(src) cap.js[#cap.js + 1] = src; return self end
    return w
  end,
}
hs.eventtap.new = function() return stub() end
hs.eventtap.event.types.leftMouseDown, hs.eventtap.event.types.rightMouseDown = 1, 3
hs.timer.delayed = { new = function(_, fn) return { start = fn, stop = function() end } end }
hs.canvas = { windowLevels = { modalPanel = 8 } }
hs.mouse = { getCurrentScreen = function() return { fullFrame = function() return { x = 0, y = 0, w = 1440, h = 900 } end } end }
hs.keycodes = { currentSourceID = function() return "com.apple.keylayout.ABC" end, currentMethod = function() return nil end }
hs.host.interfaceStyle = function() return nil end
hs.window = { focusedWindow = function() return nil end }
hs.application.runningApplications = function() return {} end

-- 应用扫描和目录变更都只用临时目录。
local APPDIR = T.tmp .. "/应用"
os.execute("mkdir -p '" .. APPDIR .. "'")
local iconReads = 0
hs.image = { iconForFile = function() iconReads = iconReads + 1 end }
hs.application.infoForBundlePath = function() return {} end
hs.fs.displayName = function(path) return path:match("([^/]+)$") end

local M = require("plugins.launcher.launcher")
M.config.appDirs = { APPDIR }
M.config.extraApps = {}
M.config.logDetail = false
-- 一组面板当应用：路径各不相同，名字是英文（不去算拼音）
local function panes(tag, n)
  local out = {}
  for i = 1, n do out[i] = { string.format("%s%02d", tag, i), "", string.format("test.%s.%d", tag, i) } end
  return out
end
M.config.panes = {}
M.start()
local appWatcher = assert(T.fake.watchers[1])

-- 真的剪贴板插件：记录换成假的，不监视真剪贴板
local CB = require("plugins.launcher-clipboard.clipboard")
local clips = {}
local clipChanged
CB.start = function(callback) clipChanged = callback end
CB.stop = function() end
CB.list = function() return clips end
local clipPlugin = require("plugins.launcher-clipboard.init")
clipPlugin.start({ use = function(n) if n == "launcher" then return M end end, after = U.after,
  here = T.root .. "/plugins/launcher-clipboard/", emit = function() end })
T.fake.fire()                                         -- 拼页（下一拍）

local function page(msg) cap.onMessage({ body = msg }) end
-- 让页面重拼一次（换个插件就会重拼）：ready 变回 false，等网页再报 ready
local function reload()
  M.register({ name = "测试-重拼" })
  T.fake.fire()
end
local function drain()
  for _ = 1, 100 do
    if #T.fake.timers == 0 then return end
    T.fake.fire()
  end
  error("分片没有跑完")
end
local function sent(fn, from)
  local n = 0
  for i = (from or 1), #cap.js do if cap.js[i]:find("window.launcher." .. fn .. "(", 1, true) then n = n + 1 end end
  return n
end
local function payload(fn, from)
  for i = from, #cap.js do
    local json = cap.js[i]:match("^window%.launcher%." .. fn .. "%((.*)%)$")
    if json then return hs.json.decode(json) end
  end
  error("缺少推送 " .. fn)
end

it("ready 推送设置面板和剪贴板记录，不读取或发送图标", function()
  M.config.panes = panes("P", 40)
  clips = {}
  for i = 1, 100 do clips[i] = { id = "c" .. i, kind = "text", text = "x", src = "/Applications/A.app" } end
  reload()
  local first = #cap.js + 1
  page({ type = "ready" })
  drain()
  local apps = payload("setApps", first)
  eq(#apps, 40)
  for _, app in ipairs(apps) do eq(app.pane, true); eq(app.icon, nil) end
  eq(#payload("setClips", first), 100)
  eq(iconReads, 0)
  eq(sent("setIcons", first), 0)
  eq(M.ensureIcon, nil)
  eq(M.fileIcons, nil)
  eq(M.config.paneIcon, nil)
  eq(M.config.iconBatch, nil)
  eq(M.config.iconBudgetMs, nil)
  clips = {}
end)

T.section("排队的呼出：应用先到，再弹面板，其余随后")

-- 验收预核对（#207）：排队的呼出常带预填搜索词（重载后马上语音说「打开 Safari」）。面板若先于应用列表弹出，页面只有
-- 「问 DeepSeek」那一行、高亮在它上面，应用到了 #164 的 keep 规则也把高亮留着，回车就去问 DeepSeek。
-- 所以应用那一片仍在 ready 里同步送完再弹面板，插件（剪贴板）放到后面的片
it("网页还没好时按了呼出（带预填词）：ready 里先送应用列表再弹面板，剪贴板在面板亮出之后才送", function()
  M.config.panes = panes("Q", 3)
  reload()
  M.show({ query = "Q02" })
  ok(not M.visible(), "网页没好时先记下")
  local js0 = #cap.js + 1
  page({ type = "ready" })
  ok(M.visible(), "ready 里当场补着弹出来了")
  local appsAt, queryAt
  for i = js0, #cap.js do
    if not appsAt and cap.js[i]:find("setApps", 1, true) then appsAt = i end
    if not queryAt and cap.js[i]:find("Q02", 1, true) and not cap.js[i]:find("setApps", 1, true) then queryAt = i end
  end
  ok(appsAt and queryAt, "送了应用、也带着预填词弹了面板")
  ok(appsAt < queryAt, "应用列表先于带预填词的面板送到（不然高亮停在「问 DeepSeek」上）")
  eq(sent("setClips", js0), 0, "剪贴板不在 ready 这一下里送")
  drain()
  ok(sent("setClips", js0) >= 1, "剪贴板随后送进去了")
  M.hide(false, "测试")
end)

T.section("ready 中途又来一次 ready")

it("插件分片中途重入 ready，只有新串运行后续分片", function()
  local started, later, finished = 0, 0, 0
  M.register({ name = "测试-首片", ready = function()
    started = started + 1
    return function() finished = finished + 1 end
  end })
  M.register({ name = "测试-末片", ready = function() later = later + 1 end })
  reload()
  page({ type = "ready" })
  for _ = 1, 10 do
    if started > 0 then break end
    T.fake.fire()
  end
  eq(started, 1)
  eq(later, 0)
  page({ type = "ready" })
  drain()
  eq(started, 2)
  eq(later, 1)
  eq(finished, 1)
end)

it("一个 tick 都没跑就又 ready：插件准备只跑一次", function()
  M.config.panes = panes("P", 3)
  local readyN = 0
  M.register({ name = "测试-计数", ready = function() readyN = readyN + 1 end })
  reload()
  readyN = 0
  local js0 = #cap.js + 1
  page({ type = "ready" })
  page({ type = "ready" })
  drain()
  eq(readyN, 1, "旧的那串作废，插件准备只跑一次")
  eq(sent("setClips", js0), 1, "剪贴板只送一遍")
end)

it("新增应用及全量重扫都刷新应用列表，不加载图标", function()
  M.config.panes = {}
  reload()
  page({ type = "ready" })
  drain()
  local path = APPDIR .. "/Fixture.app"
  assert(hs.fs.mkdir(path))
  for _, changed in ipairs({ path, APPDIR }) do
    local first = #cap.js + 1
    eq(appWatcher.path, APPDIR)
    appWatcher.fn({ changed })
    drain()
    eq(payload("setApps", first)[1].path, path)
    eq(sent("setIcons", first), 0)
    eq(iconReads, 0)
  end
end)

it("新增剪贴板图片只送摘要，收到 thumb 后按 id 送缩略图", function()
  local first = #cap.js + 1
  reload()
  page({ type = "ready" })
  drain()
  M.show({})
  CB.thumb = function(id) eq(id, "photo"); return "data:image/png;base64,AAAA" end
  clipChanged("add", { id = "photo", kind = "image", src = "/Applications/Camera.app" })
  eq(payload("addClip", first).id, "photo")
  eq(sent("setThumb", first), 0)
  page({ type = "thumb", id = "photo" })
  local thumb = payload("setThumb", first)
  eq(thumb.id, "photo")
  eq(thumb.url, "data:image/png;base64,AAAA")
  M.hide(false, "测试")
  eq(sent("setIcons", first), 0)
  eq(iconReads, 0)
end)

it("最新下载等后台完成后推送文件列表，读取失败时回报失败", function()
  local daily = require("plugins.launcher-daily.daily")
  daily.start = function() end
  local part, recent
  local launcher = {
    register = function(p) part = p; return function() end end,
    arr = M.arr,
    js = function(fn, data) eq(fn, "setRecent"); recent = data end,
  }
  require("plugins.launcher-daily.init").start({
    use = function() return launcher end, after = U.after, here = T.root .. "/plugins/launcher-daily/",
  })
  part.messages.recent({ which = "downloads" })
  eq(recent, nil)
  local scan = T.fake.tasks[#T.fake.tasks]
  ok(scan.running)
  scan.cb(0, '[{"path":"/fixture/report.pdf","dir":false,"t":5}]')
  eq(recent.failed, false)
  eq(recent.which, "downloads")
  eq(recent.list[1].path, "/fixture/report.pdf")
  eq(recent.list[1].icon, nil)
  recent = nil
  part.messages.recent({ which = "downloads" })
  eq(recent, nil)
  T.fake.tasks[#T.fake.tasks].cb(1, "")
  eq(recent.which, "downloads")
  eq(recent.failed, true)
  eq(#recent.list, 0)
end)

T.done()
