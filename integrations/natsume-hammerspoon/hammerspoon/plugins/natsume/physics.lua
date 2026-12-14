-- 夏目 · 最小物理（11-02 调研 `调研/夏目物理引擎.md`：不接现成引擎，自己写；用户卡片选「所有露出来的窗口上沿都能接住她」）。
-- 只有她一个会动的身体；地面是一组水平线段：每个窗口没被前面窗口挡住的那几段上沿（单向平台：往下落才接住，往上丢穿过去），
-- 加 Dock 上沿。纯算法，不碰 hs，单测 physics_spec.lua。位置都是屏幕点；她的「框」是人物框，身子是框里 FIG 那段（ground.lua）。
-- 开销：只在空中、被推时由 natsume.lua 开 60 帧/秒的定时器，地面线段松手那一刻读一次窗口表算好，落地就停。

local P = {}

-- 照调研「现成引擎里值得学的」：固定步长 1/60 秒、扫掠防穿透、单向平台、落地就睡（停定时器）、窗口速度传给她、
-- 升和落用不同的重力（落得比升得快，不飘）、最大下落速度、往下打射线（拎着时的落点影子）
-- 回弹加摩擦、屏幕边弹回还是贴住（wall = "bounce" / "slide"）、贴地（windowMoved 跟着窗口，natsume.lua）、落地离地事件（natsume.ground）、调试画框也照做
P.K = { dt = 1 / 60, gUp = 2200, gDown = 3200, maxV = 3500, maxFall = 2600, drag = 0.6, maxT = 4,
  wall = "bounce", bounce = 0.3, restitution = 0.12, hopMin = 900, friction = 2400, slideMin = 60, snapUp = 24, snapDown = 60 }

-- 松手时的速度：trail = { { x, y, t }… }（最近约 0.1 秒的鼠标位置），返回 vx, vy（点/秒，夹在 maxV 以内）
function P.velocity(trail)
  local n = #trail
  if n < 2 then return 0, 0 end
  local a, b = trail[1], trail[n]
  local dt = b.t - a.t
  if dt <= 0.005 then return 0, 0 end
  local vx, vy = (b.x - a.x) / dt, (b.y - a.y) / dt
  local v = math.sqrt(vx * vx + vy * vy)
  if v > P.K.maxV then vx, vy = vx * P.K.maxV / v, vy * P.K.maxV / v end
  return vx, vy
end

-- 从 [a, b] 里挖掉 [c, d]，返回剩下的几段
local function cut(list, c, d)
  local out = {}
  for _, s in ipairs(list) do
    if d <= s[1] or c >= s[2] then out[#out + 1] = s
    else
      if c > s[1] then out[#out + 1] = { s[1], c } end
      if d < s[2] then out[#out + 1] = { d, s[2] } end
    end
  end
  return out
end

-- 一定高度内没被更靠前的窗口挡住的横向区间。
function P.exposed(wins, index, left, right, top, bottom)
  local spans = { { left, right } }
  for i = 1, index - 1 do
    local w = wins[i]
    if w.y < bottom and w.y + w.h > top then spans = cut(spans, w.x, w.x + w.w) end
  end
  return spans
end

-- 地面线段。wins：从前往后的窗口 { id, x, y, w, h, top = 窗口上沿那块屏可用区的顶, stand }；
-- o：{ k, bh = 框高, foot = 框底到脚底, fig = { l, r }（1 倍）, left, right = 上沿两头不站多少点 }。
-- 每段：{ lo, hi = 她左边缘能站的范围, y = 站上去时框底, id, pid }。上方站不下的窗口没有；被前面窗口挡住她身子那块的部分挖掉
function P.segments(wins, o)
  local k = o.k
  local l, r = o.fig.l * k, o.fig.r * k
  local out = {}
  for i, w in ipairs(wins) do
    local y1, y2 = w.y + o.foot - o.bh, w.y                -- 站上去时她框的上下（脚踩在上沿）
    if y1 >= w.top and w.stand ~= false then                 -- stand = false 的（太小、不是普通窗口）只挡别人，自己不接
      local spans = P.exposed(wins, i, w.x + o.left, w.x + w.w - o.right, y1, y2)
      for _, s in ipairs(spans) do
        local lo, hi = s[1] - l, s[2] - r
        if hi >= lo then out[#out + 1] = { lo = lo, hi = hi, y = w.y + o.foot, id = w.id, pid = w.pid } end
      end
    end
  end
  return out
end

-- 她身子的矩形：x = 左边缘，base = 框底
function P.body(x, base, o)
  return { x = x + o.fig.l * o.k, y = base - o.bh, w = (o.fig.r - o.fig.l) * o.k, h = o.bh - o.foot }
end

local function hit(a, b) return a.x < b.x + b.w and b.x < a.x + a.w and a.y < b.y + b.h and b.y < a.y + a.h end

-- 她站在 wins[idx] 上时，身子有没有被它前面的窗口盖住
function P.covered(body, wins, idx)
  for j = 1, idx - 1 do if hit(body, wins[j]) then return true end end
  return false
end

-- 松手时脚就在某段上沿附近（上方 snapUp、下侧 snapDown 点以内）、横向在能站的范围里：直接站上去，返回那段
function P.snap(segs, x, feet)
  local best, bd
  for _, s in ipairs(segs) do
    local d = feet - s.y
    if d >= -P.K.snapUp and d <= P.K.snapDown and x >= s.lo and x <= s.hi and (not bd or math.abs(d) < bd) then best, bd = s, math.abs(d) end
  end
  return best
end

-- 走一步（固定 dt）。b = { x = 她左边缘, y = 框底, vx, vy, on = 站着/滑着的那段 }；
-- w = { left, right = 左边缘能到的范围, top = 屏幕顶, bh = 框高, floor = Dock 上沿的框底 }。
-- 停稳了返回脚下那段（Dock 上沿返回 FLOOR 那一段：floor = true），还在动返回 nil。
-- 在空中：升和落用不同的重力、限最大下落速度、横向空气阻力；屏幕左右边按 K.wall 弹回（bounce）或贴着（slide），顶到屏幕顶停止上升；
-- 这一帧脚底从上面穿过的上沿里取先碰到的那段（扫掠，丢得快也不穿过；往上时不接，单向平台）。
-- 落下那一下：碰到上沿就停住、横向速度清零（11-12 用户：「物理引擎不需要让夏目在落地时弹起来，让她落地后用动画表达落地站稳」——
-- 以前砸得重会小小弹一下、横向有速度会在那段上滑一小段，现在都不做，落地站稳交给引擎的落地动作：悬空退出 = 着地蹲稳、牵光标 = 理裙）。
function P.step(b, dt, w, segs)
  local K = P.K
  if b.on then                                              -- 在上沿上滑
    local s = b.on
    local dv = K.friction * dt
    if math.abs(b.vx) <= dv then b.vx = 0 else b.vx = b.vx - dv * (b.vx > 0 and 1 or -1) end
    b.x = b.x + b.vx * dt
    local lo, hi = s.floor and w.left or s.lo, s.floor and w.right or s.hi
    if b.x < lo or b.x > hi then
      if s.floor then b.x = math.max(lo, math.min(hi, b.x)); b.vx = 0
      else b.on, b.vy = nil, 0; return nil end              -- 滑出这段：接着掉
    end
    if b.vx == 0 then return s end
    return nil
  end
  local px, py = b.x, b.y
  b.vy = math.min(K.maxFall, b.vy + (b.vy < 0 and K.gUp or K.gDown) * dt)
  b.vx = b.vx * math.max(0, 1 - K.drag * dt)
  b.x, b.y = b.x + b.vx * dt, b.y + b.vy * dt
  if b.x < w.left or b.x > w.right then
    b.x = math.max(w.left, math.min(w.right, b.x))
    b.vx = K.wall == "bounce" and -b.vx * K.bounce or 0
  end
  if b.y - w.bh < w.top then b.y = w.top + w.bh; if b.vy < 0 then b.vy = 0 end end
  if b.vy <= 0 then return nil end
  local best, bt
  for _, s in ipairs(segs or {}) do
    if py <= s.y and b.y >= s.y then
      local t = (b.y > py) and (s.y - py) / (b.y - py) or 0
      local x = px + (b.x - px) * t
      if x >= s.lo and x <= s.hi and (not bt or t < bt) then best, bt = s, t end
    end
  end
  if best then b.x, b.y = px + (b.x - px) * bt, best.y
  elseif b.y >= w.floor then best = { floor = true, y = w.floor }; b.y = w.floor
  else return nil end
  b.vy, b.vx = 0, 0
  return best
end

-- 固定步长：定时器给的是真实过去的时间 elapsed，攒进 acc，按 1/60 秒一步步走（定时器抖也不影响飞多远）；
-- 返回 停在哪（同 step）或 nil, 剩下没走完的时间
function P.advance(b, acc, elapsed, w, segs)
  acc = acc + math.min(elapsed, 0.25)
  while acc >= P.K.dt do
    acc = acc - P.K.dt
    local r = P.step(b, P.K.dt, w, segs)
    if r then return r, 0 end
  end
  return nil, acc
end

-- 往下打射线：她左边缘在 x、框底在 feet 时，正下侧第一段能站的上沿（没有返回 nil，就是落到 Dock 上沿）
function P.below(segs, x, feet)
  local best
  for _, s in ipairs(segs) do
    if s.y >= feet and x >= s.lo and x <= s.hi and (not best or s.y < best.y) then best = s end
  end
  return best
end

-- 被窗口挤开：窗口从 old 挪到 new，它的左边或右边扫进了她的身子 body → 返回她该横移多少（正往右），没碰到返回 0
function P.push(body, old, new)
  if not (new.y < body.y + body.h and new.y + new.h > body.y) then return 0 end
  local bl, br = body.x, body.x + body.w
  if new.x + new.w > bl and old.x + old.w <= bl + 1 and new.x < bl then return new.x + new.w - bl end   -- 右边从左边推过来
  if new.x < br and old.x >= br - 1 and new.x + new.w > br then return new.x - br end                   -- 左边从右边推过来
  return 0
end

return P
