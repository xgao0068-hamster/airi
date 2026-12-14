-- 站在窗口上（11-02 规划线程「开发需求-站在窗口上」第二步）：她站在某个窗口上沿时（夏目核心 ground = window）跟着它。
--   确认拖动后每帧读一次这个窗口的位置（拖标题栏、拖右下角改大小都算），交给核心 windowMoved，松手停；
--   拖太猛（速度过线、0.5 秒内来回换向两次）→ 她脱手落下，三次里说一次「……喂。」；
--   关掉、缩进 Dock → 落下，三次里说一次「……掉下来了。」；⌘H、全屏、换桌面 → 落下不说；
--   换了前台窗口 / 应用：她身子被前面的窗口盖住了才落下（用户卡片选「露出来的上沿都能接住」）；每秒兜底看一次；
--   键盘或窗口管理器挪窗口（松手后才来的那一次「挪了」，和最后读到的位置对不上）→ 当作脚下没了，落下不说。
--   开始打游戏 → 不演，直接回 Dock 上沿。落下都交给夏目核心的物理（physics.lua），被甩时带着窗口的速度飞出去。
-- 被挤开：按住鼠标拖她附近的别的窗口时每帧读它，侧边扫进她身子就推她（打游戏时这个鼠标监听关掉）。
-- 读位置：拖动中辅助功能的 frame() 对 Cocoa 程序会给旧值，默认读窗口表（hs.window.list，单次约 3 毫秒，只在拖动和松手复核时读）；
-- W.read = "ax" 改读 win:frame()（§4 实测证明实时的话）。
-- 自己跳上去（desktop.climb，默认关）：没人理她 10 分钟以上、你在用电脑、不在开会 / 勿扰 / 全屏 / 打游戏、这一小时没跳过 →
--   先走到最前面那个窗口下侧，再 0.4 秒滑上去。
-- 台词走 say.lua（只出气泡、受开口闸门管）；这里只有这两句，不放 lines.lua。

local U = require("core.util")
local gate = require("plugins.natsume-desktop.gate")
local W = {}

W.LINES = { close = "……掉下来了。", shake = "……喂。" }
W.CLIMB = { idle = 600, every = 3600, tick = 30, userIdle = 120 }
W.read = "list"
W.settle = 0.8   -- 留在原桌面时，读窗口表得出「该掉了」先等这么久（桌面切完）再现查一次，见 checkCovered

-- 使用前台窗口实际占据的屏幕；另一块屏可以同时处于不同的空间。
function W.frontFullscreen()
  local f = U.frontFrame()
  local scr = f and hs.screen.find(hs.geometry.rect(f.x, f.y, f.w, f.h)) or hs.screen.mainScreen()
  return scr ~= nil and (U.frontFullscreen(scr) or gate.covers(f, scr:fullFrame()))
end

-- 自己跳上去的条件（纯逻辑，window_spec.lua）：s = { on, ground, herIdle, userIdle, quiet, fullscreen, gaming, hidden, busy, preview, lastClimb, now }
-- preview：在预览动作（PRO-671，夏目设置「动作预览」）——跳上窗口会打断预览，不去，也不记「这一小时跳过了」
function W.climbOk(s)
  if not s.on then return false, "关着" end
  if s.preview then return false, "在预览动作" end
  if s.ground ~= "dock" then return false, "不在 Dock 上沿" end
  if s.hidden or s.quiet or s.fullscreen or s.gaming then return false, "不合适" end
  if s.busy then return false, "在忙" end
  if (s.userIdle or 0) > W.CLIMB.userIdle then return false, "你不在" end
  if (s.herIdle or 0) < W.CLIMB.idle then return false, "刚理过她" end
  if s.lastClimb and s.now - s.lastClimb < W.CLIMB.every then return false, "这一小时跳过了" end
  return true
end

-- 坐在视频窗口上一起看（第三步，并进需求单乙5）的条件（纯逻辑）：s = { on, video = { playing, bundle }, front = 前台应用 bundle,
-- fullscreen, quiet, gaming, hidden, busy, preview = 在预览动作（PRO-671：不去，也不记坐过）, ground, onId = 她脚下的窗口, winId = 视频那个窗口,
-- seen = 这个窗口上次坐过的时间, now }
W.VIDEO = { again = 600, tick = 15 }
function W.videoOk(s)
  if not s.on then return false, "关着" end
  if s.preview then return false, "在预览动作" end
  if not (s.video and s.video.playing and s.video.bundle) then return false, "没在放" end
  if s.front ~= s.video.bundle then return false, "不在前台" end
  if s.fullscreen or s.quiet or s.gaming or s.hidden or s.busy then return false, "不合适" end
  if s.ground ~= "dock" and s.ground ~= "window" then return false, "在别处" end
  if s.winId and s.onId == s.winId then return false, "已经在上面" end
  if s.seen and s.now - s.seen < W.VIDEO.again then return false, "刚坐过" end
  return true
end

-- 新窗口弹出来：这一回最前面的窗口是不是上一回没有的（只看最前面那个，免得一开一堆窗口时一直转头）
function W.newFront(prevIds, wins)
  local w = wins[1]
  if not (w and prevIds) or prevIds[w.id] then return nil end
  return w
end

-- 原生全屏里菜单栏滑出时，应用把自己的工具栏另开成一个 0 层窗口，排在全屏窗口前面（PRO-688，某台 Mac 上的 Preview：
-- x=0 y=30 w=1440 h=52）。它是脚下这个窗口自己的标题栏，不算盖住她：同一应用、和脚下窗口同左边同宽、挂在顶部、够矮。
-- h 给标签栏、收藏栏留了余量；top 是滑到底时让给菜单栏的高度
W.TOOLBAR = { h = 160, top = 50 }
function W.ownToolbar(seat, w)
  return seat.pid ~= nil and w.pid == seat.pid and math.abs(w.x - seat.x) <= 1 and math.abs(w.w - seat.w) <= 1
    and w.h <= W.TOOLBAR.h and w.y <= seat.y + W.TOOLBAR.top
end

-- 两个位置差不多（松手后才来的「挪了」通知，和最后每帧读到的一样）
function W.same(a, b, tol)
  tol = tol or 2
  return a and b and math.abs(a.x - b.x) <= tol and math.abs(a.y - b.y) <= tol and math.abs(a.w - b.w) <= tol and math.abs(a.h - b.h) <= tol or false
end

function W.start(D)
  local C = D.ctx
  local function N() return C.use("natsume") end
  local E = hs.eventtap.event.types
  local UW = hs.uielement.watcher
  local st = { id = nil, win = nil, objs = {}, dragging = false, shaker = nil, down = false, touch = os.time(), last = nil, v = { 0, 0 } }
  local push = { id = nil, f = nil, t = 0 }   -- 正在被拖、可能挤到她的那个别的窗口
  local sayClose, sayShake                                  -- 三次里说一次（核心的 geo.every），第一次用到时建

  local function own(o) if o then C.keep(o); st.objs[#st.objs + 1] = o end; return o end
  local frameTimer, startFrames
  local function stopUnusedFrames()
    if not st.dragging and not push.id and frameTimer then
      frameTimer:stop()
      C.drop(frameTimer)
      frameTimer = nil
    end
  end
  local function stopTrack()
    st.dragging = false
    stopUnusedFrames()
    for _, o in ipairs(st.objs) do pcall(function() o:stop() end); C.drop(o) end
    st.objs, st.id, st.win, st.down, st.last, st.spaceCheck, st.confirm = {}, nil, nil, false, nil, nil, nil
  end

  -- 窗口表里某个窗口现在在哪（拖动中实时；辅助功能的 frame() 拖动中多半是旧值，11-02 实测）
  local function listFrame(id, rows)
    for _, e in ipairs(rows or {}) do
      if e.kCGWindowNumber == id then
        local b = e.kCGWindowBounds
        return { x = b.X, y = b.Y, w = b.Width, h = b.Height }
      end
    end
  end
  local function readFrame(rows)
    if W.read == "ax" then
      local f = st.win and st.win:frame()
      return f and { x = f.x, y = f.y, w = f.w, h = f.h }
    end
    return listFrame(st.id, rows or hs.window.list(true))
  end

  local staying
  -- 掉下去：vx、vy 是带走的速度（被甩下来时是窗口的速度，平台速度传给她）
  local function drop(why, line, vx, vy)
    local n = N()
    if not (n and n.ground().kind == "window") then return stopTrack() end
    D.log("window", { fall = why, staying = staying() or nil })
    stopTrack()
    n.fall(vx, vy)
    if line then
      local geo = n.geo
      sayClose = sayClose or geo.every(3)
      sayShake = sayShake or geo.every(3)
      if (line == "close" and sayClose()) or (line == "shake" and sayShake()) then D.say("window", nil, W.LINES[line]) end
    end
  end

  -- 留在原桌面（#152 第二步）：她的桌面没在眼前时，眼前桌面的窗口表里本来就没有她脚下的窗口，不能当它没了、也不重算站位，
  -- 回到眼前再照常看（PR #203 Mac 实测第 7 项：坐在窗沿上时别的应用进全屏，她掉下来了）。staying：留在原桌面生效
  local function away() local n = N(); return n and n.away and n.away(true) or false end
  function staying() local n = N(); return n and n.stay and n.stay.active() or false end

  -- 留在原桌面时，读眼前窗口表得出的「该掉了」（脚下窗口不在表里、坐席重算不下、被盖住）可能只是桌面正在切：
  -- 别的应用进全屏的动画里，窗口表已经换成全屏桌面的，活动桌面还没报过来，away() 仍是 false
  -- （PR #203 某台 Mac 在 70a58c76 上第 7 项又掉了，#152 issuecomment-7238476528）。
  -- 这时先不掉，等 W.settle 秒再现查一次（again = true），那时她在眼前、仍然不对才掉。已经在等的不重排，免得每秒兜底把确认一直往后推。
  -- 没开留在原桌面时她跟着到了眼前桌面，照旧当场掉。返回 true = 现在就可以掉
  local checkCovered
  -- 等过一轮还是要掉：日志带上她的桌面号和各屏活动桌面号（只有数字），Mac 回报时看得出是等得不够久还是真没了
  local function confirmed(why)
    local n = N()
    local her = n and n.stay and n.stay.herSpace and n.stay.herSpace()
    local act = {}
    local ok, list = pcall(function() return hs.spaces and hs.spaces.activeSpaces and hs.spaces.activeSpaces() end)
    if ok and type(list) == "table" then for _, sp in pairs(list) do act[#act + 1] = sp end end
    table.sort(act)
    D.log("window", { confirm = why, her = her, active = table.concat(act, ",") })
    return true
  end
  local function settled(why, again)
    if not staying() then return true end
    if again then return confirmed(why) end
    if st.confirm then return false end
    local token, id = {}, st.id
    st.confirm = token
    D.log("window", { wait = why })
    C.after(W.settle, function()
      if st.confirm ~= token or st.id ~= id then return end
      st.confirm = nil
      checkCovered(why, true)
    end)
    return false
  end

  -- 脚下那段还露着吗：她身子被前面的窗口盖住了 → 掉（选了「露出来的上沿都能接住」以后，切应用、换窗口不再直接掉）
  function checkCovered(why, again)
    local n = N()
    local ground = n and n.ground()
    if not (ground and st.id and ground.kind == "window") or st.spaceCheck then return end
    if away() then return end
    local wins = n.windows()
    local idx
    for i, w in ipairs(wins) do if w.id == st.id then idx = i; break end end
    if not idx then
      if not settled(why, again) then return end
      return drop(why == "换桌面" and "换桌面后窗口不可见" or "窗口不见了")
    end
    if ground.seatedByDrag then
      local hold = staying() and not again                   -- 留在原桌面：重算不下先别掉（windowMoved 第 4 个参数），等确认
      local ok, reason = n.windowMoved(wins[idx], true, wins, hold)
      if not ok then
        if hold then settled(why); return end
        if again and staying() then confirmed(why) end
        D.log("window", { fall = reason }); return stopTrack()
      end
    end
    local front = {}                                         -- 排在脚下窗口前面、真能盖住她的
    for i = 1, idx - 1 do
      if not (ground.fullscreen and W.ownToolbar(wins[idx], wins[i])) then front[#front + 1] = wins[i] end
    end
    if n.phys.covered(n.body(), front, #front + 1) then
      if not settled(why, again) then return end
      return drop("被盖住了：" .. (why or ""))
    end
  end

  local function frameTick(rows)
    local f = readFrame(rows)
    if not f then
      -- 留在原桌面：可能是别的应用正进全屏（点全屏按钮那一下按着鼠标），窗口表换了、活动桌面还没变。这一帧不算；
      -- 松手后 checkCovered 现查、确认了再掉。窗口真关了、缩进 Dock 有 elementDestroyed / windowMinimized
      if staying() then return end
      return drop("读不到窗口")
    end
    local t = hs.timer.secondsSinceEpoch()
    if st.last and t > st.last.t then st.v = { (f.x - st.last.x) / (t - st.last.t), (f.y - st.last.y) / (t - st.last.t) } end
    st.last = { x = f.x, y = f.y, t = t }
    local why = st.shaker.feed(f.x, f.y, t)
    if why then return drop("甩下来：" .. why, "shake", st.v[1], math.min(0, st.v[2])) end
    local ok, reason = N().windowMoved(f, false, nil, nil, rows)
    if not ok then D.log("window", { fall = reason }); stopTrack() end
  end

  local function onMouse(e)
    if e:getType() == E.leftMouseDown then
      st.down, st.dragging = true, false
      stopUnusedFrames()
      st.shaker.reset()
      local f = N().ground().f
      st.last = f and { x = f.x, y = f.y }
    elseif e:getType() == E.leftMouseDragged then
      if st.down and not st.dragging then
        st.dragging = true
        if st.last then
          st.last.t = hs.timer.secondsSinceEpoch()
          st.shaker.feed(st.last.x, st.last.y, st.last.t)
        end
        startFrames()
      end
    else
      st.down, st.dragging = false, false
      stopUnusedFrames()
      local f = st.id and readFrame()
      if f and not st.spaceCheck and not away() then N().windowMoved(f, true, nil, staying()) end   -- 留在原桌面：重算不下交给下面的现查确认
      C.after(0.2, function() checkCovered("松手") end)
    end
    return false
  end

  -- 窗口自己的通知（辅助功能）
  local function onWin(_, ev)
    if ev == UW.elementDestroyed then return drop("关了", "close") end
    if ev == UW.windowMinimized then return drop("缩进 Dock", "close") end
    if (ev == UW.windowMoved or ev == UW.windowResized) and not st.down then
      local g = N().ground()
      if g.seatedByDrag then
        local id = st.id
        C.after(0.2, function() if st.id == id then checkCovered("窗口挪动") end end)
        return
      end
      if st.win and st.win:isFullScreen() then return drop("全屏") end
      local f = st.win and st.win:frame()
      if f and not W.same({ x = f.x, y = f.y, w = f.w, h = f.h }, g.f) then return drop("键盘挪了窗口") end
    end
  end

  local function onApp(_, ev)
    if ev == UW.applicationHidden then return drop("⌘H") end
    C.after(0.15, function() checkCovered("换了窗口") end)
  end

  local function track(id)
    stopTrack()
    local n = N()
    local pid
    for _, w in ipairs(n.windows()) do if w.id == id then pid = w.pid; break end end
    local win = n.winById(id, pid)
    if not win then return end
    st.id, st.win = id, win
    st.shaker = n.geo.shaker(3000, 0.5, 2)
    own(win:newWatcher(onWin):start({ UW.elementDestroyed, UW.windowMinimized, UW.windowMoved, UW.windowResized }))
    local app = win:application()
    if app then own(app:newWatcher(onApp):start({ UW.applicationHidden, UW.focusedWindowChanged })) end
    -- 换了前台应用：看她身子被盖住没有（激活的是 Hammerspoon 自己不算，点她、拖她时它会成前台）
    own(hs.application.watcher.new(function(_, ev, a)
      if ev ~= hs.application.watcher.activated or not a or require("core.appid").isSelf(a:bundleID()) then return end
      C.after(0.15, function() checkCovered("切到 " .. (a:name() or "别的应用")) end)
    end):start())
    own(hs.spaces.watcher.new(function()
      if away() then st.spaceCheck = nil; return end         -- 你切走了、她留在原桌面：不掉、不重算
      -- 她加入所有桌面时（没开留在原桌面）跟着到了新桌面，自己跳上去的那个窗口不在这里：落下。留在原桌面时她没跟过来，
      -- 这次切换（切回她的桌面、另一块屏换了桌面）后照手动坐席那样等稳定了按可见窗口重查
      if not n.ground().seatedByDrag and not staying() then return drop("换桌面") end
      -- 观察对象可能还在另一个显示器，也可能是同一窗口正进入全屏；等切换稳定再按可见窗口重算。
      local pending = {}
      st.spaceCheck = pending
      C.after(0.6, function()
        if st.spaceCheck ~= pending then return end
        st.spaceCheck = nil
        checkCovered("换桌面")
      end)
    end):start())
    own(hs.eventtap.new({ E.leftMouseDown, E.leftMouseDragged, E.leftMouseUp }, onMouse):start())
    own(hs.timer.doEvery(1, function() if not st.down then checkCovered("新窗口") end end))   -- 兜底：新弹出来的窗口盖住她
    D.log("window", { stand = id, app = app and app:name() })
  end

  C.on("natsume.ground", function(kind, id)
    if kind == "window" then track(id) else stopTrack() end
  end)

  -- 被挤开：按住鼠标拖的是她附近的别的窗口时，每帧读它的位置，它的侧边扫进她身子就把她推开（physics.push）；松手停。
  -- 只在她在 Dock 上沿或窗口上沿时；打游戏时这个鼠标监听整个关掉
  local function stopPush()
    if push.id then local n = N(); if n and not n.lifted() then n.pushed() end end
    push.id, push.f = nil, nil
    stopUnusedFrames()
  end
  local function pushTick(rows)
    local n = N()
    if not n or n.lifted() then return stopPush() end
    local f = listFrame(push.id, rows)
    if not f then return stopPush() end
    local t = hs.timer.secondsSinceEpoch()
    local g = n.ground().kind
    if g == "dock" or g == "window" then
      local dx = n.phys.push(n.body(), push.f, f)
      if dx ~= 0 then n.push(dx, (f.x - push.f.x) / math.max(0.001, t - push.t)) end
    end
    push.f, push.t = f, t
  end
  -- 两种拖窗行为在同一帧使用同一份窗口表；读 AX 时仍按原路径跟随脚下的窗。
  function startFrames()
    if frameTimer then return end
    frameTimer = C.keep(hs.timer.doEvery(1 / 60, function()
      local follow = st.dragging and not st.spaceCheck and not away()
      local rows
      if push.id or (follow and W.read ~= "ax") then rows = hs.window.list(true) or {} end
      if follow then frameTick(rows) end
      if push.id then pushTick(rows) end
    end))
  end

  -- 第一个 dragged 到来时按下的窗口已经收到点击，取它此时的位置作挤窗起点。
  local awaitingDrag = false
  local pushTap = C.keep(hs.eventtap.new({ E.leftMouseDown, E.leftMouseDragged, E.leftMouseUp }, function(e)
    local kind = e:getType()
    if kind == E.leftMouseDown then
      if push.id then stopPush() end
      awaitingDrag = true
    elseif kind == E.leftMouseUp then
      awaitingDrag = false
      if push.id then pushTick(hs.window.list(true)); stopPush() end
    elseif awaitingDrag then
      awaitingDrag = false
      local n = N()
      if not n or n.lifted() or (n.ground().kind ~= "dock" and n.ground().kind ~= "window") then return false end
      local w = n.windows()[1]
      if not w or w.id == st.id then return false end
      local b = n.body()
      if not b or not (w.y < b.y + b.h + 50 and w.y + w.h > b.y - 50) then return false end
      if math.max(w.x - (b.x + b.w), b.x - (w.x + w.w)) > 400 then return false end
      push.id, push.f, push.t = w.id, w, hs.timer.secondsSinceEpoch()
      startFrames()
    end
    return false
  end))
  if not D.flags.game then pushTap:start() end

  C.on("desktop.game", function(on)
    local n = N()
    if on then
      awaitingDrag = false
      stopPush(); pushTap:stop()
      if n and n.ground().kind == "window" then stopTrack(); n.toDock() end
    else pushTap:start() end
  end)

  -- 坐在视频窗口上：前台是视频网站或播放器在放、没全屏 → 到那个窗口露出来的上沿上去（在窗口上就跳过去，在 Dock 上就走过去再上去）。
  -- 只在前台是认作视频的应用时才去问「谁在放」（osascript，后台跑）
  local watched = {}
  C.keep(hs.timer.doEvery(W.VIDEO.tick, function()
    local n, pl = N(), C.use("player")
    if not (n and pl and n.config.stand) then return end
    local app = hs.application.frontmostApplication()
    local bid = app and app:bundleID()
    if not (bid and pl.apps[bid]) then return end
    pl.refresh(function()
      if n.lifted() then return end
      local s = D.status()
      local wins = n.windows()
      local target
      for _, w in ipairs(wins) do if w.pid == app:pid() then target = w; break end end
      local g = n.ground()
      local ok = W.videoOk({ on = true, video = pl.video(), front = bid, fullscreen = s.fullscreen, quiet = s.meeting or s.focus,
        gaming = s.game, hidden = s.hidden, busy = s.busy or n.lifted(), preview = n.preview and n.preview.active(),
        ground = g.kind, onId = g.id, winId = target and target.id,
        seen = target and watched[target.id], now = os.time() })
      if not (ok and target) then return end
      local sg
      for _, x in ipairs((n.segments(nil, wins))) do if x.id == target.id then sg = x; break end end
      local win = sg and n.winById(sg.id, sg.pid)
      if not win then return end
      watched[target.id] = os.time()
      local w = n.where()
      local x = math.max(sg.lo, math.min(sg.hi, w.x))
      D.log("window", { video = pl.video().name })
      if g.kind == "window" then return n.jumpTo(win, x) end
      local r = C.use("roam")
      local scr = hs.screen.find(hs.geometry.rect(target.x + target.w / 2, target.y + 1, 1, 1)) or w.screen
      local function up() if n.ground().kind == "dock" then n.standOn(win, x, "rise") end end
      if r and r.goTo then r.goTo(scr, x, "去看视频", function(arrived) if arrived then up() end end, { prio = 5 }) else up() end
    end)
  end))

  -- 新窗口弹出来：瞄一眼（只动眼睛，不说话）。两秒看一次窗口表最前面那个
  local seenIds = nil
  C.keep(hs.timer.doEvery(2, function()
    local n = N()
    -- desktop.glance 关着（「少说点」那档也关它，第八批）：连窗口表都不读
    if not n or D.cfg.glance == false or D.flags.game or hs.host.idleTime() > 60 then seenIds = nil; return end
    if n.lifted() then return end
    local wins = n.windows()
    local w = W.newFront(seenIds, wins)
    seenIds = {}
    for _, x in ipairs(wins) do seenIds[x.id] = true end
    local s = D.status()
    if w and not (s.hidden or s.meeting or s.focus or s.fullscreen or n.lifted()) then n.glance({ x = w.x + w.w / 2, y = w.y }) end
  end))

  -- 自己跳上去
  local function touched() st.touch = os.time() end
  C.on("natsume.react", function(kind) if kind ~= "idle" then touched() end end)
  C.on("natsume.turn", touched)
  C.on("natsume.lift", function(up)
    if up then awaitingDrag = false; stopPush() end
    touched()
  end)
  C.keep(hs.timer.doEvery(W.CLIMB.tick, function()
    local n, r = N(), C.use("roam")
    if not n then return end
    local s = D.status()
    local ok = W.climbOk({ on = D.cfg.climb == true, ground = n.ground().kind, herIdle = os.time() - st.touch,
      userIdle = hs.host.idleTime(), quiet = s.meeting or s.focus, fullscreen = s.fullscreen, gaming = s.game, hidden = s.hidden,
      busy = s.busy or n.walking or (r and r.busy and r.busy()), preview = n.preview and n.preview.active(),
      lastClimb = C.state("climbAt"), now = os.time() })
    if not ok then return end
    local fw = n.frontWindow()
    local f = n.windowOK(fw)
    if not f then return end
    local w = n.where()
    local lo = f.x + n.geo.LEFT - n.geo.FIG.l * n.scale()
    local hi = f.x + f.w - n.geo.RIGHT - n.geo.FIG.r * n.scale()
    if hi < lo then return end
    local x = math.max(lo, math.min(hi, w.x))
    C.state("climbAt", os.time())
    touched()
    D.log("window", { climb = fw:id() })
    local scr = hs.screen.find(hs.geometry.rect(f.x + f.w / 2, f.y + 1, 1, 1)) or w.screen
    local function up() if n.ground().kind == "dock" then n.standOn(fw, x, "rise") end end
    if r and r.goTo then r.goTo(scr, x, "上窗口", function(arrived) if arrived then up() end end, { prio = 5 }) else up() end
  end))

  W.test = {
    status = function() return { id = st.id, down = st.down, read = W.read } end,
    stand = function(x) return N().standOn(N().frontWindow(), x) end,   -- 自测：站到最前面那个窗口上
    climbNow = function() C.state("climbAt", nil); st.touch = 0 end,
  }
  return W
end

return W
