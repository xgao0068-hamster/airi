-- 不抢焦点的小窗口：点上去别把 Hammerspoon 带到前台（#253 选项小卡定的做法，#271 抽出来给右键轮盘也用）。
--
-- 为什么要这样（#253，Hammerspoon 源码 extensions/webview/libwebview.m）：HSWebViewWindow 是 NSPanel，hs.webview.new 一律以
-- borderless 建，windowStyle 是建好以后再 setStyleMask 加 nonactivating；WKWebView 那层 acceptsFirstMouse 为真，不在前台时
-- 第一下点击照样送进窗口。推断（没在 Mac 上单独验）：事后加的 nonactivating 没生效，按下那一下 Hammerspoon 就被激活了。
-- Lua 里没有办法在建窗口时就带上 nonactivating，所以两件事：
--   1. CT.tap：窗口显示时开一个 eventtap，左键按在窗口上、那一点最上面的窗口就是它（CT.onTop）时，按下吃掉
--      （不送到 Hammerspoon 的窗口，就没有激活），坐标交给使用的人（他再交给页面按坐标选）；配对的松开也吃掉
--      （UPWAIT 秒内；又按下了左键就不再等上一次的松开）。只管左键：右键、中键、侧键放行（轮盘的右键收起、盖在上面的窗口的右键都不能吃）。
--   2. CT.guard：兜底。点击还是送到了窗口（tap 没起来、被系统停了、被同层的窗口盖着放行了）时，只在「点之前前台不是
--      Hammerspoon、点了以后变成了它」时，activate 点之前最后一个不是 Hammerspoon 的前台应用（它自己的焦点窗口跟着回来），
--      只还一次。回调自己开了别的应用、点之前 Hammerspoon 就已经在前台超过 HS_GRACE 秒（你本来就在用 Hammerspoon 的窗口）
--      都不动。只记应用不记窗口：读焦点窗口走辅助功能，Electron 应用忙时一次要 0.5 秒（core/util.lua），读不起。
--      要开 Hammerspoon 自己窗口的操作（轮盘的「设置」这类）别调 touched，调 cancel 把还在等的稍后再查也停掉。
--   3. CT.onScreens：屏幕布局变了（接上 / 拔掉显示器、镜像、改排列、换主屏，#296）时叫用的人：开着的就收起作废，
--      再 tap.reset() 停掉 tap、清掉还等着吃的松开。窗口还停在旧坐标，不收就挡着原来那块、吃那里的点击（某台 Mac 镜像左副屏实测）。
--      收起比重摆稳：重摆要等夏目自己落位，时序难保证（#296 统筹定）。
-- 用的人：choice.lua（选项小卡）、watch/menu.lua（右键轮盘）。日志、时钟、留计时器的引用都由用的人给。
local CT = {
  BACK = { 0.15, 0.5 },  -- 点完以后再查几次前台（秒）：点击激活 Hammerspoon 和页面消息谁先到不一定（#253）
  HS_GRACE = 1,          -- 点之前 Hammerspoon 已经在前台这么久（秒）：是你自己在用它，点完不还（#253）
  UPWAIT = 5,            -- 吃掉按下以后，这么多秒内配对的松开也吃；过了不吃（万一漏了松开，不误吃别处的）
  FRAME_TOL = 16,        -- 窗口表里认自己的窗口：框差到这么多点也认（阴影、取整，#277）
}

-- 这个应用是不是 Hammerspoon 自己（比 bundleID，不比对象：hs.application 每次拿到的是新对象）
function CT.isHs(app)
  if not app then return false end
  local ok, b = pcall(function() return app:bundleID() end)
  return ok and require("core.appid").isSelf(b)
end

-- 是不是同一个应用（比 bundleID；hs.application 每次拿到的是新对象）
function CT.sameApp(a, b)
  if not (a and b) then return a == b end
  local ok1, x = pcall(function() return a:bundleID() end)
  local ok2, y = pcall(function() return b:bundleID() end)
  return ok1 and ok2 and x ~= nil and x == y
end

-- 秒（带小数，比前台换没换用）
function CT.clock()
  local ok, v = pcall(function() return hs.timer.secondsSinceEpoch() end)
  return ok and v or os.time()
end

-- 点 p 那里有没有别的窗口盖在自己的窗口上面（f：自己的窗口框，level：自己的窗口层级）（#272、#277）。
-- 返回 吃不吃, 原因（进日志：只有几何、层级、进程号）。name：日志里怎么称呼自己的窗口（默认「卡」，选项小卡的日志照旧）。
-- 读一次窗口表（hs.window.list，CGWindowList，从前往后，约 2 毫秒，不走辅助功能），从前往后看框住 p 的看得见的窗口：
--   - 是自己（Hammerspoon 的、框差不到 FRAME_TOL 点：阴影、取整差一点也认）：吃；
--   - 层级比自己高的：跳过接着看。这一层里多是不收点击的东西（程序坞、菜单栏、录屏指示这些系统窗口，Hammerspoon 自己的
--     提示条这类 hs.canvas），窗口表看不出收不收点击（#277）；
--   - 和自己同一层的别的窗口（右键轮盘、选项小卡、聊天卡、启动器、设置这些 Hammerspoon 的 modalPanel 面板，别的应用的同层面板）
--     排在前面：这才确定是盖着，放行；
--   - 读不到窗口表、窗口表里没找到自己（判断不了）：照吃（普通点击走 tap 那条路；万一真被盖着，盖着的那个收不到这一下）。
-- 已知的不足：层级更高、又真收点击的别的应用窗口（通知横幅）盖着时，这一下给了自己。
function CT.onTop(p, f, level, name)
  local ok, rows = pcall(function() return hs.window.list(true) end)
  if not (ok and type(rows) == "table") then return true, { why = "读不到窗口表" } end
  local me = hs.processInfo and hs.processInfo.processID
  level = tonumber(level) or 8
  local skipped, first
  local function geo(e)
    local b = e.kCGWindowBounds or {}
    return { pid = e.kCGWindowOwnerPID, me = e.kCGWindowOwnerPID == me, layer = e.kCGWindowLayer, x = b.X, y = b.Y, w = b.Width, h = b.Height }
  end
  for _, e in ipairs(rows) do
    local b = e.kCGWindowBounds
    if b and (e.kCGWindowAlpha or 1) > 0 and p.x >= b.X and p.x < b.X + b.Width and p.y >= b.Y and p.y < b.Y + b.Height then
      local T = CT.FRAME_TOL
      if me ~= nil and e.kCGWindowOwnerPID == me and math.abs(b.X - f.x) <= T and math.abs(b.Y - f.y) <= T
        and math.abs(b.Width - f.w) <= 2 * T and math.abs(b.Height - f.h) <= 2 * T then
        return true, skipped and { why = "跳过了上面的高层窗口", n = skipped, top = first } or nil
      end
      if (e.kCGWindowLayer or 0) > level then
        skipped = (skipped or 0) + 1
        first = first or geo(e)
      else
        return false, { why = "同层的窗口盖着", top = geo(e), n = skipped }
      end
    end
  end
  return true, { why = "窗口表里没找到" .. (name or "卡"), n = skipped, top = first, card = { x = f.x, y = f.y, w = f.w, h = f.h } }
end

-- 屏幕布局：每块屏的 UUID 和整块的框、哪块是主屏，排好拼成一串（比前后变没变）；第二个返回值是现在有几块屏。读不到返回 nil
function CT.layout()
  local ok, list = pcall(function() return hs.screen.allScreens() end)
  if not (ok and type(list) == "table") then return nil end
  local parts = {}
  for _, sc in ipairs(list) do
    local okU, u = pcall(function() return sc:getUUID() end)
    local okF, f = pcall(function() return sc:fullFrame() end)
    local box = (okF and type(f) == "table" and tonumber(f.x) and tonumber(f.y) and tonumber(f.w) and tonumber(f.h))
      and string.format("%.0f,%.0f,%.0f,%.0f", f.x, f.y, f.w, f.h) or "?"
    parts[#parts + 1] = tostring(okU and u or "?") .. "@" .. box
  end
  table.sort(parts)
  local okP, main = pcall(function() return hs.screen.primaryScreen():getUUID() end)
  return table.concat(parts, ";") .. "|" .. tostring(okP and main or "?"), #list
end

-- 屏幕布局变了就叫 fn(现在几块屏)（#296）。用 hs.screen.watcher（接上 / 拔掉、镜像、改排列、换主屏都会报）；
-- 报了但布局和上次一样（同一套屏、同一排列、同一个主屏）不叫。keep(watcher, 收尾)：留引用、插件停时停掉。
-- 没有 hs.screen.watcher（测试里的假 hs）就什么都不做，返回 nil
function CT.onScreens(fn, keep)
  local W = hs.screen and hs.screen.watcher
  if not (W and W.new) then return nil end
  local last = CT.layout()
  local w = W.new(function()
    local now, n = CT.layout()
    if now ~= nil and now == last then return end
    last = now
    fn(n)
  end)
  if keep then keep(w, function(x) x:stop() end) end
  w:start()
  return w
end

-- 还焦点（兜底）。o：
--   clock()：秒（测试里换掉）；log(字段表)：记一笔（只有 giveBack、票号）；keep(计时器) / drop(计时器)：留引用、放掉；
--   back：稍后再查的秒数表（默认 CT.BACK）；grace：Hammerspoon 在前台多久算你自己在用（默认 CT.HS_GRACE）。
-- 返回 G：
--   G.reset()：重新记（每次弹出时调：上一次记的应用不带过来）；G.note()：现在前台是谁记一下（弹出、每跳、按下时）；
--   G.touched(票)：被点过了，前台成了 Hammerspoon 就还回去（规矩见文件开头）；G.cancel()：停掉还在等的稍后再查。
function CT.guard(o)
  o = o or {}
  local clock = o.clock or CT.clock
  local G = {}
  local lastOther                -- 最近一个不是 Hammerspoon 的前台应用
  local hsSince                  -- 看到 Hammerspoon 在前台是从几时起（前台不是它时 nil）
  local backTimers = {}          -- 稍后再查前台的计时器（留引用）

  local function log(f) if o.log then o.log(f) end end

  function G.reset() lastOther, hsSince = nil, nil end

  function G.note()
    local ok, a = pcall(hs.application.frontmostApplication)
    if not (ok and a) then return end
    if CT.isHs(a) then hsSince = hsSince or clock()
    else lastOther, hsSince = a, nil end
  end

  local function frontNow()
    local ok, a = pcall(hs.application.frontmostApplication)
    return ok and a or nil
  end

  -- 还给 prev：prev 退了不动
  local function giveBack(prev, ticket)
    local okR, running = pcall(function() return prev:isRunning() end)
    if okR and running == false then return end
    pcall(function() prev:activate() end)
    log({ giveBack = true, ticket = ticket })
  end

  function G.cancel()
    for i, tm in pairs(backTimers) do tm:stop(); if o.drop then o.drop(tm) end; backTimers[i] = nil end
  end

  -- 被点过（点击可能送到了窗口、激活了 Hammerspoon）。只在「点之前前台不是 Hammerspoon、点了以后变成了它」时还：
  --   - 点之前就是 Hammerspoon（弹出时、或已经在前台超过 grace 秒，你在用它的窗口）、不知道原来是谁：不还；
  --   - 这时前台已经是 Hammerspoon（刚被点出来的）：马上还，不再查；
  --   - 这时前台还是原来的应用：激活可能落在页面消息后面，back 秒后再查。查到 Hammerspoon 就还一次、不再查；
  --     查到换成了别的应用（回调自己开的，比如入会开网页应用）也不再查。
  function G.touched(ticket)
    G.note()
    local prev = lastOther
    G.cancel()
    if not prev or (hsSince and clock() - hsSince > (o.grace or CT.HS_GRACE)) then return end
    local front = frontNow()
    if CT.isHs(front) then return giveBack(prev, ticket) end
    for i, sec in ipairs(o.back or CT.BACK) do
      local tm
      tm = hs.timer.doAfter(sec, function()
        if backTimers[i] == tm then backTimers[i] = nil end
        if o.drop then o.drop(tm) end
        local f = frontNow()
        if CT.isHs(f) then G.cancel(); giveBack(prev, ticket)
        elseif not CT.sameApp(f, front) then G.cancel() end
      end)
      backTimers[i] = tm
      if o.keep then o.keep(tm) end
    end
  end

  return G
end

-- 吃点在自己窗口上的左键。o：
--   target()：现在该不该拦：该拦时返回 窗口框, 附带（附带原样交给 eat、log）；不该拦返回 nil；
--   alive()：用的人还开着没有（收了：松开、按下以后 tap 停，还等着吃配对的松开时先开着）；
--   eat(p, 框, 附带)：吃掉了这次按下（p 是屏幕坐标），用的人按坐标交给页面；
--   log(字段表, 附带)：不是「直接认出自己」时记一笔（吃 / 放行、原因、几何）；
--   onTop(p, 框, 层级)：认最上层（默认 CT.onTop）；level()：自己的窗口层级（默认 modalPanel）；
--   clock()、upwait（默认 CT.UPWAIT）、keep(tap, 收尾)。
-- 返回 { start(), stop()（还等着吃配对的松开就先不停）, reset()（马上停、不再等松开：屏幕变了，#296）, handle(事件)（测试用） }
function CT.tap(o)
  local clock = o.clock or CT.clock
  local tap, eatUp = nil, nil    -- eatUp：吃掉了按下、还等着吃配对的松开，等到几时（clock）
  local M = {}

  function M.stop()
    if tap and not eatUp then tap:stop() end
  end

  -- 屏幕变了（#296）：窗口已经收了，还等着的松开也不吃（不然点原来那块的第一下松开被吞掉），tap 马上停
  function M.reset()
    eatUp = nil
    if tap then tap:stop() end
  end

  -- 又按下了左键（不管吃没吃），上一次等的松开作废：吃掉的按下漏了松开（tap 被系统停过）时，不误吃之后别处那次点击的松开
  local function onMouse(e)
    local T = hs.eventtap.event.types
    local ty = e:getType()
    if ty == T.leftMouseUp then
      local eat = eatUp ~= nil and clock() <= eatUp        -- 只吃自己吃掉的按下配对的那次松开；过了 upwait 不吃
      eatUp = nil
      if not o.alive() then M.stop() end
      return eat
    end
    if ty ~= T.leftMouseDown then return false end
    eatUp = nil
    local f, extra = o.target()
    if not f then
      if not o.alive() then M.stop() end
      return false
    end
    local p = e:location()
    if not (p and p.x >= f.x and p.x < f.x + f.w and p.y >= f.y and p.y < f.y + f.h) then return false end
    local lv = o.level and o.level() or (hs.canvas and hs.canvas.windowLevels or {}).modalPanel
    local eat, why = (o.onTop or CT.onTop)(p, f, lv)
    if why and o.log then o.log({ tap = eat and "吃" or "放行", why = why.why, n = why.n, top = why.top, card = why.card }, extra) end
    if not eat then return false end                        -- 同层的窗口盖着这一点：给上面那个
    eatUp = clock() + (o.upwait or CT.UPWAIT)
    o.eat(p, f, extra)
    return true
  end
  M.handle = onMouse

  function M.start()
    local T = hs.eventtap and hs.eventtap.event and hs.eventtap.event.types or {}
    if not tap then
      local kinds = {}
      for _, k in ipairs({ "leftMouseDown", "leftMouseUp" }) do
        if T[k] then kinds[#kinds + 1] = T[k] end
      end
      if #kinds == 0 then return end
      tap = hs.eventtap.new(kinds, onMouse)
      if o.keep then o.keep(tap, function(x) x:stop() end) end
    end
    tap:start()
  end

  return M
end

return CT
