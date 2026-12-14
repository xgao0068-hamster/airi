-- 启动器能单独重载（11-07 架构检查补的 stop）：起来再停，呼出键、⌘Q / ⌘W、鼠标监听、应用文件夹监视、计时器、网页窗口都收掉；
-- 停完再起一次照样能起（core.reload 就是这么走的）。网页、热键这些是假的，只看建了什么、收了什么。
local T = dofile((debug.getinfo(1, "S").source:match("^@(.*/)") or "./") .. "../../test/framework.lua")
local it, eq, ok, has = T.it, T.eq, T.ok, T.has

local made = { hotkeys = {}, webviews = {}, taps = {}, every = {}, delayed = {} }
local function stub(list)
  local o = {}
  local mt = { __index = function(t, k) return function() return t end end }
  setmetatable(o, mt)
  if list then list[#list + 1] = o end
  return o
end
hs.hotkey = {
  new = function(mods, key)
    local h = stub(made.hotkeys)
    h.key = key
    function h:enable() self.enabled = true; return self end
    function h:disable() self.enabled = false; return self end
    function h:delete() self.deleted = true end
    return h
  end,
  getHotkeys = function() return {} end,
}
hs.webview = {
  usercontent = { new = function() return stub() end },
  new = function()
    local w = stub(made.webviews)
    function w:html(source) self.source = source; return self end
    function w:delete() self.deleted = true end
    return w
  end,
}
hs.eventtap.new = function()
  local t = stub(made.taps)
  function t:stop() self.stopped = true; return self end
  return t
end
local doEvery = hs.timer.doEvery
hs.timer.doEvery = function(sec, fn) local t = doEvery(sec, fn); made.every[#made.every + 1] = t; return t end
hs.timer.delayed = { new = function()
  local d = stub(made.delayed)
  function d:stop() self.stopped = true; return self end
  return d
end }
hs.canvas = { windowLevels = { modalPanel = 8 } }
hs.mouse = { getCurrentScreen = function() return { fullFrame = function() return { x = 0, y = 0, w = 1440, h = 900 } end } end }
hs.keycodes = { currentSourceID = function() return "com.apple.keylayout.ABC" end }
hs.host = { interfaceStyle = function() return nil end }
hs.application.runningApplications = function() return {} end

local M = require("plugins.launcher.launcher")
M.config.appDirs = { T.tmp }   -- 只监视临时目录
M.config.logDetail = true

it("起来：呼出键、⌘Q / ⌘W、网页窗口、监视器、自检计时器都建了", function()
  M.start()
  M.diagnoseLag(true)
  T.fake.fire()
  local source = made.webviews[1].source
  local tokens = require("core.tokens").read()
  local canonical = T.read(require("core.paths").design .. "/生成/zhimo.css")
  has(source, canonical)
  has(source, "--zm-bg:" .. tokens.color.dark.bg .. ";")
  has(source, "--zm-rule:" .. tokens.color.dark.rule .. ";")
  local output = os.getenv("ZHIMO_LAUNCHER_HTML")
  if output then T.write(output, source) end
  eq(#made.webviews, 1)
  ok(#made.hotkeys >= 3, "呼出键 + ⌘Q + ⌘W")
  ok(made.hotkeys[1].enabled, "呼出键登记上了")
  ok(M.hotkeyWatch, "呼出键自检")
  eq(#T.fake.watchers, 1)
  made.watcher = T.fake.watchers[1]   -- 每个 it 开头框架会清空 T.fake.watchers，先留着
  ok(made.watcher.running, "应用文件夹在监视")
end)

it("停：全部收掉", function()
  M.stop()
  for _, h in ipairs(made.hotkeys) do ok(h.deleted, "热键 " .. tostring(h.key) .. " 删了") end
  ok(made.webviews[1].deleted, "网页窗口删了")
  ok(made.taps[1].stopped, "鼠标监听停了")
  for _, t in ipairs(made.every) do ok(t.stopped, "每隔几秒的计时器停了") end
  ok(made.delayed[1].stopped, "延迟重扫停了")
  ok(not made.watcher.running, "应用文件夹不监视了")
  eq(M.hotkeyWatch, nil)
  eq(M.visible(), false)
end)

it("停完再起照样能起（单独重载）", function()
  local n = #made.webviews
  M.start()
  eq(#made.webviews, n + 1)
  M.stop()
  ok(made.webviews[n + 1].deleted, "第二个网页窗口也删了")
end)

T.done()
