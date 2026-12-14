-- 各模块各抄一份的小工具，收在这里只留一份（计划 §3 第 7、8 条，§5）。
-- R1 只是建出来；老模块里的重复阶段 1 再换成调这里。插件要计时器的话优先用 ctx.after（stop 时会收）。

local U = {}

-- 一次性计时器留着引用，免得还没到点就被回收（回收了回调就不跑）。出自 launcher/init.lua。
local live = {}
function U.keep(o) if o then live[o] = true end; return o end
function U.drop(o) if o then live[o] = nil end end
function U.after(sec, fn)
  local t
  t = U.keep(hs.timer.doAfter(sec, function() U.drop(t); fn() end))
  return t
end

-- 逐级建目录（mkdir -p）。出自 launcher/clipboard.lua。
function U.mkdirs(path)
  local cur = ""
  for part in path:gmatch("[^/]+") do
    cur = cur .. "/" .. part
    if not hs.fs.attributes(cur) then hs.fs.mkdir(cur) end
  end
end

-- 读整个文件；读不到返回 nil 和原因（launcher/init.lua 那份是 assert，调用方要的话自己 assert）
function U.readFile(p)
  local f, err = io.open(p, "r")
  if not f then return nil, err end
  local s = f:read("a")
  f:close()
  return s
end

-- 只换第一处，按字面对（不当模式串）。出自 launcher/init.lua，拼页用。
function U.replacePlain(s, old, new)
  local i, j = s:find(old, 1, true)
  if not i then return s end
  return s:sub(1, i - 1) .. new .. s:sub(j + 1)
end

-- 去掉空白和标点、转小写，搜索比对用。出自 natsume/vocab.lua。
function U.squash(s) return ((s or ""):lower():gsub("[%s%p]", "")) end

-- 网址里的路径编码：字母数字和 -._~/ 以外的都写成 %XX。出自 launcher/init.lua、daily.lua、clipboard.lua 三份。
function U.percentEncode(s)
  return (s:gsub("[^%w%-%._~/]", function(c) return string.format("%%%02X", c:byte()) end))
end

-- 按 bundle ID 找正在跑的应用，没跑就 nil。别用 hs.application.get(bundleID)：找不到时它会退到 hs.window.find，
-- 用辅助功能把所有应用的窗口挨个问一遍，前台是 Claude 这类 Electron 应用时一次卡 0.5 秒（11-03 探针实测，呼出启动器卡顿的来源）
function U.running(bid)
  return (hs.application.applicationsForBundleID(bid) or {})[1]
end

-- 这块屏（不给就是有键盘焦点的那块）现在是不是全屏桌面（应用全屏、左右分屏都算）。看的是桌面（hs.spaces），不走辅助功能：
-- hs.window.focusedWindow():isFullScreen() 要问前台应用本身，Claude 这类 Electron 应用忙时一次等 0.5 秒（11-03 探针实测）；
-- 这个约 5–15 毫秒。带刘海的屏全屏窗口不盖菜单栏那条，按窗口大小认不出来，所以不按大小认
function U.frontFullscreen(scr)
  scr = scr or hs.screen.mainScreen()
  local ok, kind = pcall(function() return hs.spaces.spaceType(hs.spaces.activeSpaceOnScreen(scr)) end)
  return ok and kind == "fullscreen"
end

-- 前台应用最前面那个看得见的普通窗口在哪（{ x, y, w, h }，屏幕点），读窗口表、不走辅助功能，约 2 毫秒；没有就 nil
function U.frontFrame()
  local app = hs.application.frontmostApplication()
  local pid = app and app:pid()
  if not pid then return nil end
  for _, e in ipairs(hs.window.list(true) or {}) do
    local b = e.kCGWindowBounds
    if e.kCGWindowOwnerPID == pid and (e.kCGWindowLayer or 0) == 0 and (e.kCGWindowAlpha or 1) > 0 and b and b.Width > 1 and b.Height > 1 then
      return { x = b.X, y = b.Y, w = b.Width, h = b.Height }
    end
  end
end

-- 焦点对象是不是真窗口（#242，新 MBP 在 28b54738 上实测）：Finder 没有普通窗口时，hs.window.focusedWindow() 拿到的是
-- 桌面本身（role AXScrollArea、id 0、不是标准窗口、框是整块屏），按它的框算会以为整块屏都被窗口盖着。
-- 只排除 id 为 0 或 role 不是 AXWindow 的；不按 isStandard 排除：对话框、表单（subrole 不是标准窗口）是真窗口，照样能挡住她。
-- 问不到（没有这个方法、出错）时当真窗口，和原来一样。先问 id（便宜），桌面在这一步就排除了
function U.realWindow(w)
  if not w then return false end
  local okI, id = pcall(function() return w:id() end)
  if okI and id == 0 then return false end
  local okR, role = pcall(function() return w:role() end)
  if okR and type(role) == "string" and role ~= "AXWindow" then return false end
  return true
end

-- 毫秒（单调时钟），量耗时用
function U.ms() return hs.timer.absoluteTime() / 1e6 end

-- 深拷贝（只拷表和值，不拷元表），defaults 给 ctx.config 用
function U.copy(v)
  if type(v) ~= "table" then return v end
  local o = {}
  for k, x in pairs(v) do o[k] = U.copy(x) end
  return o
end

return U
