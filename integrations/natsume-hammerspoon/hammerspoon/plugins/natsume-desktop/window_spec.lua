-- 站在窗口上：plugins/natsume-desktop/watch/window.lua 的纯逻辑（自己跳上去的条件、松手后那次「挪了」认不认）
local T = dofile((debug.getinfo(1, "S").source:match("^@(.*/)") or "./") .. "../../test/framework.lua")
local it, eq = T.it, T.eq
local W = require("plugins.natsume-desktop.watch.window")

local function base(extra)
  local s = { on = true, ground = "dock", herIdle = 900, userIdle = 5, now = 100000 }
  for k, v in pairs(extra or {}) do s[k] = v end
  return s
end

T.section("自己跳上去")

it("全屏跟随正在操作的窗口：副屏窗口、铺满副屏和另一块屏单独全屏", function()
  local U = require("core.util")
  local oldScreen, oldGeometry, oldFront, oldSpace = hs.screen, hs.geometry, U.frontFrame, U.frontFullscreen
  local main = { full = true, fullFrame = function() return {x=0,y=0,w=1920,h=1080} end }
  local second = { full = false, fullFrame = function() return {x=1920,y=0,w=1920,h=1080} end }
  local f = {x=2020,y=80,w=700,h=500}
  hs.geometry = {rect=function(x,y,w,h) return {x=x,y=y,w=w,h=h} end}
  hs.screen = {mainScreen=function() return main end, find=function(box) return box.x>=1920 and second or main end}
  U.frontFrame = function() return f end
  U.frontFullscreen = function(screen) return screen.full end
  eq(W.frontFullscreen(), false, "主屏全屏时，副屏的小窗口仍是普通窗口")
  main.full, second.full = false, true
  eq(W.frontFullscreen(), true, "副屏在独立全屏空间")
  second.full, f = false, second:fullFrame()
  eq(W.frontFullscreen(), true, "副屏的无边框窗口")
  hs.screen, hs.geometry, U.frontFrame, U.frontFullscreen = oldScreen, oldGeometry, oldFront, oldSpace
end)

it("开着、在 Dock 上沿、10 分钟没理她、你在用、这一小时没跳过：跳", function()
  eq(W.climbOk(base()), true)
  eq(W.climbOk(base({ lastClimb = 100000 - 3600 })), true)
end)

it("开关关着（默认）：不跳", function()
  local ok, why = W.climbOk(base({ on = false }))
  eq(ok, false); eq(why, "关着")
end)

it("10 分钟内理过她、你不在电脑前、这一小时跳过：不跳", function()
  eq(W.climbOk(base({ herIdle = 599 })), false)
  eq(W.climbOk(base({ userIdle = 300 })), false)
  local ok, why = W.climbOk(base({ lastClimb = 100000 - 3599 }))
  eq(ok, false); eq(why, "这一小时跳过了")
end)

it("开会、勿扰、全屏、打游戏、藏着、正忙、已经不在 Dock 上沿：不跳", function()
  for _, k in ipairs({ "quiet", "fullscreen", "gaming", "hidden", "busy" }) do eq(W.climbOk(base({ [k] = true })), false, k) end
  eq(W.climbOk(base({ ground = "window" })), false)
end)

T.section("坐在视频窗口上")

local function vid(extra)
  local s = { on = true, video = { playing = true, bundle = "company.thebrowser.dia" }, front = "company.thebrowser.dia",
    ground = "dock", winId = 7, now = 100000 }
  for k, v in pairs(extra or {}) do s[k] = v end
  return s
end

it("前台是在放的视频、没全屏、她在 Dock 或别的窗口上：去", function()
  eq(W.videoOk(vid()), true)
  eq(W.videoOk(vid({ ground = "window", onId = 3 })), true)
end)

it("没在放、在放的不是前台那个、全屏、打游戏、已经在上面、10 分钟内坐过：不去", function()
  eq(W.videoOk(vid({ video = { playing = false, bundle = "company.thebrowser.dia" } })), false)
  eq(W.videoOk(vid({ front = "com.apple.finder" })), false)
  eq(W.videoOk(vid({ fullscreen = true })), false)
  eq(W.videoOk(vid({ gaming = true })), false)
  eq(W.videoOk(vid({ ground = "window", onId = 7 })), false)
  eq(W.videoOk(vid({ seen = 100000 - 599 })), false)
  eq(W.videoOk(vid({ ground = "card" })), false)
end)

T.section("新窗口瞄一眼")

it("最前面的是上一回没有的窗口才算；第一回（还没记过）不算", function()
  local wins = { { id = 9 }, { id = 1 } }
  eq(W.newFront(nil, wins), nil)
  eq(W.newFront({ [1] = true }, wins).id, 9)
  eq(W.newFront({ [1] = true, [9] = true }, wins), nil)
end)

T.section("松手后那次「挪了」")

it("和最后读到的位置差 2 点以内：是拖完补来的，不算；差得多：键盘挪的", function()
  local a = { x = 100, y = 200, w = 800, h = 600 }
  eq(W.same(a, { x = 101, y = 198, w = 800, h = 600 }), true)
  eq(W.same(a, { x = 400, y = 200, w = 800, h = 600 }), false)
  eq(W.same(a, nil), false)
end)

T.section("手动坐席与空间切换")

it("空间切换后重查同一窗口，只有窗口确实离开才离座", function()
  local pending, handlers, spaceChanged, falls = {}, {}, nil, {}
  local function watcher()
    return { start = function(self) return self end, stop = function() end }
  end
  local oldSpaces, oldUI, oldApplication = hs.spaces, hs.uielement, hs.application.watcher
  hs.spaces = { watcher = { new = function(fn) spaceChanged = fn; return watcher() end } }
  hs.uielement = { watcher = { elementDestroyed = 1, windowMinimized = 2, windowMoved = 3, windowResized = 4 } }
  hs.application.watcher = { new = watcher }
  local win = { newWatcher = watcher, application = function() return nil end }
  local original = { id = 7, w = 800, h = 700, x = 120, y = 100 }
  local visible, revised = { original }, nil
  local n = {
    ground = function() return { kind = "window", id = 7, f = original, seatedByDrag = true } end,
    geo = require("plugins.natsume.ground"),
    phys = require("plugins.natsume.physics"),
    windows = function() return visible end,
    winById = function(id) return id == 7 and win or nil end,
    windowMoved = function(f, final, wins)
      revised = f
      eq(final, true)
      eq(wins, visible)
      return true
    end,
    body = function() return { x = 300, y = 120, w = 120, h = 140 } end,
    fall = function() falls[#falls + 1] = true end,
  }
  local ctx = {
    use = function(name) if name == "natsume" then return n end end,
    on = function(event, fn) handlers[event] = fn end,
    keep = function(item) return item end, drop = function() end,
    after = function(_, fn) pending[#pending + 1] = fn end,
  }
  W.start({ ctx = ctx, flags = {}, cfg = {}, log = function() end })
  handlers["natsume.ground"]("window", 7)
  visible = {}
  spaceChanged()
  eq(#falls, 0, "正在换空间，先保留手动坐席")
  local fullscreen = { id = 7, x = 0, y = 0, w = 1512, h = 982 }
  visible = { fullscreen }
  pending[#pending]()
  eq(revised, fullscreen, "同一窗口进全屏，按新窗口位置调整")
  eq(#falls, 0)
  visible = {}
  spaceChanged()
  eq(#falls, 0)
  pending[#pending]()
  eq(#falls, 1, "切换完成后窗口消失才离座")
  hs.spaces, hs.uielement, hs.application.watcher = oldSpaces, oldUI, oldApplication
end)

it("按住超过 50 毫秒才拎起，已经启动的挤窗监听也会停止读窗", function()
  local e = hs.eventtap.event.types
  local new, downType, upType = hs.eventtap.new, e.leftMouseDown, e.leftMouseUp
  local oldWindow, oldUI = hs.window, hs.uielement
  local mouse, delay, tick, handlers = nil, nil, nil, {}
  local frame = { x = 10, y = 100, w = 600, h = 400, id = 9 }
  local held, reads, saved, stopped = false, 0, 0, false
  local n = {
    lifted = function() return held end, ground = function() return { kind = "dock" } end,
    windows = function() return { frame } end, body = function() return frame end,
    pushed = function() saved = saved + 1 end, phys = { push = function() return 0 end },
  }
  local oldDragged = e.leftMouseDragged
  e.leftMouseDown, e.leftMouseUp, e.leftMouseDragged = 1, 2, 6
  hs.uielement = { watcher = {} }
  hs.eventtap.new = function(_, fn)
    mouse = fn
    return { start = function() end, stop = function() end }
  end
  local every = hs.timer.doEvery
  hs.timer.doEvery = function(sec, fn)
    if sec == 1/60 then tick = fn; return { stop = function() stopped = true end } end
    return every(sec, fn)
  end
  hs.window = { list = function()
    reads = reads + 1
    return { { kCGWindowNumber = 9, kCGWindowBounds = { X = 10, Y = 100, Width = 600, Height = 400 } } }
  end }
  local ctx = { use = function() return n end, on = function(event, fn) handlers[event] = fn end,
    keep = function(x) return x end, drop = function() end, after = function(_, fn) delay = fn end }
  W.start({ ctx = ctx, flags = {}, cfg = {}, log = function() end })
  mouse({ getType = function() return e.leftMouseDown end })
  T.fake.advance(1000)
  if delay then delay() end
  eq(tick, nil, "按住一秒未拖，没有帧回调")
  mouse({ getType = function() return e.leftMouseDragged end })
  tick()
  eq(reads, 1, "按住附近窗口会读一次它的位置")
  held = true
  handlers["natsume.lift"](true)
  eq(stopped, true)
  tick() -- 即便先前的一帧已排入队列
  eq(reads, 1)
  eq(saved, 0)
  hs.eventtap.new, e.leftMouseDown, e.leftMouseUp, e.leftMouseDragged = new, downType, upType, oldDragged
  hs.window, hs.uielement, hs.timer.doEvery = oldWindow, oldUI, every
end)


-- 留在原桌面（#152 第二步，PR #203 Mac 实测第 7 项：坐在窗沿上时别的应用进全屏，她掉下来了）：
-- 她的桌面没在眼前时，脚下窗口本来就不在眼前桌面的窗口表里，不能当它没了
local function standing(o)
  local pending, handlers, spaceChanged, every, falls = {}, {}, nil, {}, {}
  local function watcher() return { start = function(self) return self end, stop = function() end } end
  local old = { hs.spaces, hs.uielement, hs.application.watcher, hs.timer.doEvery, hs.eventtap.new, hs.window }
  local types = hs.eventtap.event.types
  local oldTypes = { types.leftMouseDown, types.leftMouseUp, types.leftMouseDragged }
  types.leftMouseDown, types.leftMouseUp, types.leftMouseDragged = 1, 2, 6
  local taps = {}
  hs.eventtap.new = function(_, fn) taps[#taps + 1] = fn; return watcher() end
  hs.window = { list = function() return {} end }        -- 按住鼠标逐帧读窗口表：眼前桌面上没有她脚下那个
  hs.spaces = { watcher = { new = function(fn) spaceChanged = fn; return watcher() end } }
  hs.uielement = { watcher = { elementDestroyed = 1, windowMinimized = 2, windowMoved = 3, windowResized = 4 } }
  hs.application.watcher = { new = watcher }
  local frameTimers = {}
  hs.timer.doEvery = function(sec, fn)
    local t = { sec = sec, fn = fn, running = true, stop = function(self) self.running = false end }
    if sec == 1 / 60 then frameTimers[#frameTimers + 1] = t end
    every[sec] = fn
    return t
  end
  local win = { newWatcher = watcher, application = function() return nil end }
  local f = { id = 7, w = 800, h = 700, x = 120, y = 100 }
  local env = { away = true, visible = { f }, falls = falls }
  local n = {
    ground = function() return { kind = "window", id = 7, f = f, seatedByDrag = o.drag, fullscreen = o.fullscreen } end,
    geo = require("plugins.natsume.ground"), phys = require("plugins.natsume.physics"),
    windows = function() return env.visible end,
    lifted = function() return false end,
    pushed = function() end,
    push = function(dx) env.pushed = dx end,
    winById = function(id) return id == 7 and win or nil end,
    windowMoved = function() return true end,
    body = function() return o.body or { x = 300, y = 300, w = 120, h = 140 } end,
    fall = function() falls[#falls + 1] = true end,
  }
  if o.stay then
    n.stay = { active = function() return true end }
    n.away = function() return env.away end
  end
  local ctx = { use = function(name) if name == "natsume" then return n end end, on = function(event, fn) handlers[event] = fn end,
    keep = function(item) return item end, drop = function() end, after = function(_, fn) pending[#pending + 1] = fn end }
  W.start({ ctx = ctx, flags = {}, cfg = {}, log = function() end })
  handlers["natsume.ground"]("window", 7)
  env.switch = function() spaceChanged() end
  env.settle = function() local p = pending; pending = {}; for _, fn in ipairs(p) do fn() end end
  env.tick = function() every[1]() end
  local function mouse(kind)
    for _, tap in ipairs(taps) do tap({ getType = function() return kind end }) end
  end
  env.down = function() mouse(1) end
  env.drag = function() mouse(6) end
  env.frame = function() every[1 / 60]() end
  env.frameTimers = frameTimers
  env.press = function() env.down(); env.drag(); env.frame() end
  env.release = function() mouse(2) end
  env.moved = function(fn) n.windowMoved = fn end
  env.restore = function()
    hs.spaces, hs.uielement, hs.application.watcher, hs.timer.doEvery, hs.eventtap.new, hs.window = table.unpack(old)
    types.leftMouseDown, types.leftMouseUp, types.leftMouseDragged = table.unpack(oldTypes, 1, 3)
  end
  return env
end

-- 原生全屏里唤出菜单栏（PRO-688，MBPM1 窗口表）：同一应用滑出一条 0 层工具栏窗口，排在全屏窗口前面、压在座板上的她身上。
-- 它是脚下这个窗口自己的标题栏，不算被别的窗口盖住
local function fullscreenSeat(front)
  local e = standing({ drag = true, fullscreen = true, body = { x = 600, y = 13, w = 121, h = 148 } })
  local seat = { id = 7, pid = 66699, x = 0, y = 0, w = 1440, h = 900, opaque = true, stand = true }
  e.visible = { front, seat }
  e.tick()
  local falls = #e.falls
  e.restore()
  return falls
end

it("原生全屏座板：菜单栏唤出、工具栏滑下来，她留在原座位", function()
  for _, y in ipairs({ -43, 0, 30 }) do      -- 滑出途中到停稳
    eq(fullscreenSeat({ id = 8, pid = 66699, x = 0, y = y, w = 1440, h = 52, opaque = true, stand = false }), 0,
      "工具栏在 y=" .. y)
  end
end)

it("原生全屏座板：别的应用的窗口、同一应用的对话框盖到她身上，照旧离座", function()
  eq(fullscreenSeat({ id = 8, pid = 500, x = 0, y = 30, w = 1440, h = 52, opaque = true, stand = false }), 1, "别的应用的横条")
  eq(fullscreenSeat({ id = 8, pid = 66699, x = 470, y = 30, w = 500, h = 300, opaque = true, stand = true }), 1, "同一应用的对话框")
  eq(fullscreenSeat({ id = 8, pid = 66699, x = 0, y = 0, w = 1440, h = 900, opaque = true, stand = true }), 1, "同一应用另一个整屏窗口")
end)

it("按住不排帧；同时跟脚下窗和挤窗，每帧只读一次窗口表，松手读最终位置", function()
  local e = standing({})
  local reads, followed = 0, {}
  local function row(id, x, y)
    return { kCGWindowNumber = id, kCGWindowBounds = { X = x, Y = y, Width = 300, Height = 400 } }
  end
  local rows = { row(9, 10, 100), row(7, 120, 100) }
  e.visible = { { id = 9, x = -20, y = 100, w = 300, h = 400 } }
  hs.window.list = function() reads = reads + 1; return rows end
  e.moved(function(f, final) followed[#followed + 1] = { x = f.x, final = final }; return true end)
  e.down()
  eq(T.fake.tickEvery(e.frameTimers, 1 / 60, 60), 0, "静止一秒没有跟随或挤窗回调")
  eq(reads, 0)
  e.drag(); e.drag()
  eq(#e.frameTimers, 1)
  e.frame()
  eq(reads, 1, "两个目标共用这次读表")
  eq(followed[1].x, 120)
  T.ok(e.pushed and e.pushed > 0, "邻窗右沿扫进人物左侧")
  rows[2] = row(7, 124, 100)
  e.release()
  eq(followed[#followed].final, true)
  eq(followed[#followed].x, 124)
  eq(T.fake.tickEvery(e.frameTimers, 1 / 60, 60), 0, "松手后停帧")
  e.restore()
end)

it("留在原桌面：她站在窗口上、你切到别的桌面（窗口表里没有脚下窗口）不掉；切回来窗口还在照旧站着", function()
  for _, drag in ipairs({ true, false }) do
    local e = standing({ stay = true, drag = drag })
    e.visible = {}
    e.switch(); e.settle(); e.tick()
    eq(#e.falls, 0, (drag and "拖上去的" or "自己跳上去的") .. "：切走了不掉")
    e.away = false; e.visible = { { id = 7, w = 800, h = 700, x = 120, y = 100 } }
    e.switch(); e.settle(); e.tick()
    eq(#e.falls, 0, (drag and "拖上去的" or "自己跳上去的") .. "：切回来窗口还在，照旧站着")
    e.restore()
  end
end)

it("留在原桌面：她不在眼前时你按住鼠标（全屏应用里拖东西），逐帧读窗口读不到她脚下那个也不掉；在眼前时照旧掉", function()
  local e = standing({ stay = true, drag = true })
  e.visible = {}
  e.switch()
  e.press()
  eq(#e.falls, 0, "不在眼前：不判掉落")
  e.away = false
  e.press()
  e.release(); e.settle(); e.settle()
  eq(#e.falls, 1, "在眼前读不到窗口：松手后现查确认，照旧掉")
  e.restore()
end)

-- PR #203 Mac Studio 第 7 项（70a58c76，#152 issuecomment-7238476528）：点别的应用的全屏按钮那一下，全屏动画里眼前的窗口表
-- 已经换了（没有她脚下的窗口），活动桌面还没报过来（away() 仍是 false）。这时读窗口表得出的「该掉了」都不算数，等切完再现查
it("留在原桌面：别的应用进全屏的动画里（窗口表已换、活动桌面还没变）按着、松开鼠标或每秒兜底，都先不掉；切完她不在眼前就不掉", function()
  for _, how in ipairs({ "按住", "松手", "每秒兜底" }) do
    local e = standing({ stay = true, drag = true })
    e.away = false
    e.visible = {}
    if how == "按住" then e.press(); e.release()
    elseif how == "松手" then e.release()
    else e.tick() end
    eq(#e.falls, 0, how .. "：动画里先不掉")
    if how ~= "每秒兜底" then
      e.settle()                                    -- 松手后 0.2 秒那次现查（还在动画里）
      eq(#e.falls, 0, how .. "：动画里现查也先不掉")
    end
    e.away = true                                   -- 切完了：她的桌面不在眼前
    e.settle(); e.settle()
    eq(#e.falls, 0, how .. "：切完她不在眼前，不掉")
    e.restore()
  end
end)

it("留在原桌面：动画里坐席重算不下（全屏桌面的可用区）先不掉；切完不在眼前不掉，在眼前仍重算不下才掉", function()
  for _, later in ipairs({ "away", "front" }) do
    local e = standing({ stay = true, drag = true })
    local fell = e.falls
    e.moved(function(_, _, _, hold)
      if hold then return false, "坐席空间不足" end
      fell[#fell + 1] = "windowMoved"              -- 真 windowMoved 重算不下会自己调 fall
      return false, "坐席空间不足"
    end)
    e.away = false
    e.tick()
    eq(#e.falls, 0, "动画里先不掉")
    if later == "away" then e.away = true end
    e.settle(); e.settle()
    eq(#e.falls, later == "away" and 0 or 1, later == "away" and "切完不在眼前：不掉" or "切完在眼前仍重算不下：掉")
    e.restore()
  end
end)

it("留在原桌面：每秒兜底一直看到同一个问题，不会把确认一直往后推", function()
  local e = standing({ stay = true, drag = true })
  e.away = false
  e.visible = {}
  e.tick(); e.tick(); e.tick()
  e.settle()
  eq(#e.falls, 1, "在眼前、窗口确实不见了：确认一次就掉")
  e.restore()
end)

it("没开留在原桌面：在眼前读不到脚下窗口照旧当场掉，不等", function()
  local e = standing({ stay = false, drag = true })
  e.away = false
  e.visible = {}
  e.tick()
  eq(#e.falls, 1)
  e.restore()
end)

it("留在原桌面：切回来窗口真没了，照常落下", function()
  local e = standing({ stay = true, drag = true })
  e.visible = {}
  e.switch(); e.settle()
  e.away = false
  e.switch(); e.settle()
  eq(#e.falls, 0, "切回来那次现查先等桌面切稳")
  e.settle()
  eq(#e.falls, 1, "再查一次窗口仍不在：落下")
  e.restore()
end)

it("没开留在原桌面（夏目加入所有桌面）：自己跳上去的照旧一换桌面就落下", function()
  local e = standing({ stay = false, drag = false })
  e.switch()
  eq(#e.falls, 1)
  e.restore()
end)


T.section("PRO-671 动作预览中：不自己跳上窗口、不跳去视频窗口")

it("预览中（preview = true）：climbOk、videoOk 都不让去，原因是「在预览动作」", function()
  local ok1, why1 = W.climbOk(base({ preview = true }))
  eq(ok1, false); eq(why1, "在预览动作")
  local ok2, why2 = W.videoOk(vid({ preview = true }))
  eq(ok2, false); eq(why2, "在预览动作")
  local ok3, why3 = W.videoOk(vid({ ground = "window", onId = 3, preview = true }))
  eq(ok3, false); eq(why3, "在预览动作")
end)

T.done()
