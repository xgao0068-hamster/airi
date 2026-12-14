-- 拖动落座的判定与座板。这里的尺寸按人物的一倍大小计，速度用屏幕点/秒。
local P = require("plugins.natsume.physics")
local U = require("core.util")
local D = require("plugins.natsume.stay")    -- 留在原桌面（#152 第二步）
-- 旧素材记录的掌根高出指尖 8 点。带可见座面锚的新素材直接按掌缘定位。
local S = { contactDepth = 8, dragHead = 141, boardWidth = 121, boardDepth = 113, openTime = .17 }
S.headroom = 97 + S.contactDepth

local function clamp(v, lo, hi) return math.max(lo, math.min(hi, v)) end

-- 只在按住夏目时订阅。窗口变化时收起过期提示，并请绘制器在后台重新读取。
function S.watchChanges(invalidate)
  local apps, spaces = hs.application.watcher, hs.spaces and hs.spaces.watcher
  local focus, appWatch, spaceWatch
  local function front(app)
    if focus then focus:stop(); focus = nil end
    local ui = hs.uielement and hs.uielement.watcher
    if app and app.newWatcher and ui then
      focus = app:newWatcher(invalidate):start({ ui.focusedWindowChanged, ui.windowCreated })
    end
  end
  if apps then
    front(hs.application.frontmostApplication())
    appWatch = apps.new(function(_, event, app)
      if event == apps.activated then front(app) end
      invalidate()
    end):start()
  end
  if spaces then spaceWatch = spaces.new(invalidate):start() end
  return function()
    if focus then focus:stop() end
    if appWatch then appWatch:stop() end
    if spaceWatch then spaceWatch:stop() end
  end
end

-- 同一焦点窗口可以在不触发激活通知的情况下移位或关闭。只监听当前候选窗。
function S.watchTarget(findWindow, invalidate)
  local id, pid, watching
  return function(target)
    if target and id == target.id and pid == target.pid then return end
    if watching then watching:stop(); watching = nil end
    id, pid = target and target.id, target and target.pid
    local ui = hs.uielement and hs.uielement.watcher
    if not id or not ui then return end
    local win = findWindow(id, pid)
    if win and win.newWatcher then
      local mine
      mine = win:newWatcher(function()
        if watching == mine then invalidate() end
      end)
      if mine then watching = mine:start({ ui.windowMoved, ui.windowResized, ui.windowMinimized, ui.elementDestroyed }) end
    end
  end
end

-- 原生全屏空间和确实铺满物理屏幕的无边框窗口，都以物理屏幕边界计算坐席。
-- 留在原桌面时她不在原生全屏空间里：那块屏眼前是全屏应用，也不改她所在桌面的坐席（不然坐着的她重算坐席时被判没地方、掉下来）
function S.viewport(screen, windows)
  local f = screen:frame()
  local full = screen.fullFrame and screen:fullFrame() or f
  local fullscreen = not D.active() and U.frontFullscreen(screen)
  if not fullscreen then
    for _, w in ipairs(windows or {}) do
      if w.opaque ~= false and math.abs(w.x - full.x) <= 1 and math.abs(w.y - full.y) <= 1
          and math.abs(w.w - full.w) <= 1 and math.abs(w.h - full.h) <= 1 then
        fullscreen = true
        break
      end
    end
  end
  if fullscreen then f = full end
  return { x = f.x, y = f.y, w = f.w, h = f.h, fullscreen = fullscreen }
end

-- 返回同一段露出的窗口上沿能承托的位置。x 是人物框的中心。
-- 被拎起时设定的头顶高度含人物框底部留白。
-- heldHead 是拖动时的头顶，缺省时按已坐在这段上沿处理。
function S.target(wins, scr, k, x, heldHead, feet, boundId, fixedBelow)
  -- 留在原桌面时她不会在全屏应用里（全屏是另一个桌面，#152 第二步 11-28 用户定），#155 的全屏坐席先放下。
  -- 铺满物理屏幕的无边框窗口（viewport 也算 fullscreen）一并不给：同一套窗下坐席，等 #155 再定
  if scr.fullscreen and D.active() then return nil end
  local best, bestCost
  local half = S.boardWidth * k / 2
  local width = half + 8 * k
  for i, w in ipairs(wins) do
    local gap = w.y - scr.y
    local below = fixedBelow
    if below == nil then below = gap < S.headroom * k end
    if scr.fullscreen then below = true end
    local y = w.y + (below and S.boardDepth * k or 0)
    local minY = below and w.y or w.y - S.headroom * k
    local maxY = y + 48 * k
    local dist = heldHead and (below and math.abs(heldHead - w.y) or math.abs(feet - w.y)) or 0
    if w.stand and w.opaque ~= false and gap >= -1 and (below or gap >= S.headroom * k)
        and (not boundId or w.id == boundId) and maxY <= scr.y + scr.h and maxY <= w.y + w.h
        and dist <= (below and 22 or 60 * k) then
      local spans = P.exposed(wins, i, math.max(scr.x, w.x), math.min(scr.x + scr.w, w.x + w.w), minY, maxY)
      for _, span in ipairs(spans) do
        local lo, hi = span[1] + width, span[2] - width
        if lo <= hi then
          local cx = clamp(x, lo, hi)
          local dx = math.abs(cx - x)
          local cost = dx + dist
          if dx <= 24 * k and (not bestCost or cost < bestCost) then
            bestCost = cost
            best = { id = w.id, pid = w.pid, win = w, x = cx, y = y, below = below, viewport = scr, fullscreen = scr.fullscreen == true,
              lo = lo, hi = hi, spanLo = span[1], spanHi = span[2] }
          end
        end
      end
    end
  end
  return best
end

function S.confirm(pending, target, pointer, t)
  if not target then return nil end
  if not pending or pending.target.id ~= target.id or pending.target.pid ~= target.pid or pending.target.below ~= target.below
      or math.abs(pending.target.y - target.y) > 1
      or math.max(pending.target.spanLo, target.spanLo) >= math.min(pending.target.spanHi, target.spanHi)
      or (pointer.x - pending.x)^2 + (pointer.y - pending.y)^2 > 8^2 then
    pending = { x = pointer.x, y = pointer.y, since = t }
  end
  pending.target = target
  pending.ready = t - pending.since + 1e-9 >= .15
  return pending
end

-- 用现有的甩动采样，停住后衰减，而不是沿用最后一个 drag 事件的速度。
function S.velocity(trail, t)
  if not trail[#trail] then return 0, 0 end
  local vx, vy = P.velocity(trail)
  local p = clamp((t - trail[#trail].t - .025) / .09, 0, 1)
  local fresh = 1 - p * p * (3 - 2 * p)
  return vx * fresh, vy * fresh
end

-- 座板、提示线：懒建，绑在她的桌面（stay.lua 的 D.slot）。以前 behavior 同时设 transient 和 stationary：两个互斥
-- （AppKit 的 Spaces 行为只能三选一：managed / transient / stationary），#155 发现普通桌面上座板不上屏，可能和这个有关，只留 stationary
local lastHint, motion
local BEHAVIOR = { "canJoinAllSpaces", "fullScreenAuxiliary", "stationary" }
local function canvas(below)   -- below：座板比提示线低一层
  return D.slot(BEHAVIOR, function()
    local c = hs.canvas.new({ x = 0, y = 0, w = 4, h = 4 })
    c:level(hs.canvas.windowLevels.floating - below)
    return c
  end)
end
local hints, boards = canvas(0), canvas(1)

function S.hint(candidate, k)
  if not candidate or not candidate.target.below then
    if lastHint then local hint = hints.current(); if hint then hint:hide() end; lastHint = nil end
    return
  end
  local x, y, ready = candidate.target.x, candidate.target.win.y, candidate.ready
  if lastHint and lastHint.x == x and lastHint.y == y and lastHint.ready == ready and lastHint.k == k then return end
  local hint = hints.get()
  if not hint then return end                 -- 她不在你眼前的桌面上：不建、不显示
  lastHint = { x = x, y = y, ready = ready, k = k }
  local width = S.boardWidth * k
  hint:frame({ x = x - width / 2 - 1, y = y - 2, w = width + 2, h = 4 })
  hint[1] = { type = "segments", action = "stroke", strokeColor = { red = .28, green = .58, blue = .98, alpha = candidate.ready and .96 or .65 },
    strokeWidth = candidate.ready and 2 or 1, strokeDashPattern = candidate.ready and {} or { 4, 4 },
    coordinates = { { x = 1, y = 2 }, { x = width + 1, y = 2 } } }
  hint:show()
end

local function paint(target, k, p)
  local width = S.boardWidth * k
  local board = boards.get()
  if not board then return end                -- 她不在你眼前的桌面上：不建、不显示
  board:frame({ x = target.x - width / 2 - 1, y = target.y - 1, w = width + 2, h = 26 * k + 2 })
  local dark = hs.host.interfaceStyle() == "Dark"
  local ink = dark and { white = .72, alpha = p * .75 } or { red = .27, green = .32, blue = .42, alpha = p * .70 }
  local fill = dark and { red = .39, green = .47, blue = .58, alpha = p } or { red = .77, green = .85, blue = .93, alpha = p }
  board[1] = { type = "rectangle", action = "strokeAndFill", fillColor = fill, strokeColor = ink,
    roundedRectRadii = { xRadius = 2 * k, yRadius = 2 * k },
    frame = { x = 1, y = 1, w = width, h = math.max(1, 7 * k * p) } }
  for index, side in ipairs({ -1, 1 }) do
    local x = 1 + width / 2 + side * (width / 2 - 17 * k)
    board[index + 1] = { type = "segments", action = "stroke", strokeColor = ink, strokeWidth = 1.2,
      coordinates = { { x = x, y = 7 * k * p }, { x = x, y = 24 * k * p }, { x = x + side * 14 * k, y = 7 * k * p } } }
  end
  board:show()
end

function S.board(target, k, transition)
  if motion then motion:stop(); motion = nil end
  if transition == "close" and not boards.current() then return end
  if not target or not target.below then local board = boards.current(); if board then board:hide() end; return end
  if not transition then return paint(target, k, 1) end
  local start = hs.timer.absoluteTime()
  local duration = transition == "open" and S.openTime or .15
  motion = hs.timer.doEvery(1 / 60, function()
    local p = math.min(1, (hs.timer.absoluteTime() - start) / 1e9 / duration)
    local eased = p * p * (3 - 2 * p)
    if transition == "close" and p == 1 then local board = boards.current(); if board then board:hide() end
    else paint(target, k, transition == "open" and eased or 1 - eased) end
    if p == 1 then motion:stop(); motion = nil end
  end)
end

function S.stop()
  if motion then motion:stop(); motion = nil end
  hints.delete(); lastHint = nil
  boards.delete()
end

return S
