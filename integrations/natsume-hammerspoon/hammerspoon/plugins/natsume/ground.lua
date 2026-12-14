-- 夏目 · 「脚下」的纯算法（11-02 规划线程「开发需求-站在窗口上」）：第一步坐到自己的聊天卡、答案卡上沿时站在哪、站不站得下；
-- 第二步站在最前面那个窗口上沿：能站的范围、跟着窗口挪、拖太猛被甩下来、三次里说一次。
-- 第三步在窗口间跳：挑哪段、弧线。下落、丢出去、被窗口挤开的物理在 physics.lua。
-- 不碰 hs，单测 ground_spec.lua。位置一律是屏幕点；她的「框」是人物框（1 倍 118×141，乘大小倍数），框两边是透明的。

local G = {}

-- 人物框里她身子的左右边（1 倍点数；11-02 截她窗口量的：2 倍时身子在 32–206 点，框宽 236）
G.FIG = { l = 16, r = 103 }

local function overlap(a, b)
  return a.x < b.x + b.w and b.x < a.x + a.w and a.y < b.y + b.h and b.y < a.y + a.h
end

-- 她坐到卡片 card 的上沿：返回她左边缘的 x；坐不下返回 nil, 原因。o：
--   card = 卡片位置，scr = 卡片那块屏的可用区（frame()），x = 她现在左边缘的 x，k = 大小倍数，bh = 框高，
--   foot = 框底到她脚底的空（屏幕点），avoid = 不能盖住的矩形（答案卡下面的选区、框选），prefer = "right" 先试卡片右端
-- 脚踩在卡片上沿外面（框底 = 卡片上沿 + foot），不挡卡片里的字和按钮；身子不出卡片两边
function G.seat(o)
  local f, k = o.card, o.k
  local l, r = G.FIG.l * k, G.FIG.r * k
  local lo, hi = f.x - l, f.x + f.w - r
  if hi < lo then return nil, "卡太窄" end
  local top = f.y + (o.foot or 0) - o.bh
  if top < o.scr.y then return nil, "上方站不下" end
  local here = math.max(lo, math.min(hi, o.x))
  local cands = o.prefer == "right" and { hi, here, lo } or { here, hi, lo }
  for _, x in ipairs(cands) do
    local body = { x = x + l, y = top, w = r - l, h = o.bh - (o.foot or 0) }
    if not (o.avoid and overlap(body, o.avoid)) then return x end
  end
  return nil, "会挡住选区"
end

-- ---------------------------------------------------------------- 站在窗口上沿（第二步，开发需求 §2）
G.LEFT = 90        -- 窗口左边这么多点不站（红黄绿按钮那段）：她身子左边离窗口左边至少这么多
G.RIGHT = 20       -- 右边留这么多（窗口圆角）
G.MINW = 300       -- 只站这么宽以上的普通窗口

-- 她左边缘在窗口 f 上能到的范围（身子在「左边 + LEFT 到 右边 − RIGHT」里）；站不下（窗口窄、上方没地方）返回 nil, 原因
-- o：win = 窗口位置，scr = 窗口上沿所在那块屏的可用区，k，bh，foot
function G.range(o)
  local f, k = o.win, o.k
  local l, r = G.FIG.l * k, G.FIG.r * k
  local lo, hi = f.x + G.LEFT - l, f.x + f.w - G.RIGHT - r
  if hi < lo then return nil, "窗口太窄" end
  if f.y + (o.foot or 0) - o.bh < o.scr.y then return nil, "上方站不下" end
  return lo, hi
end

-- 窗口挪了 / 变大小了：她左边缘该在哪（离窗口左边 dx，夹回范围）；站不下返回 nil, 原因
function G.follow(o, dx)
  local lo, hi = G.range(o)
  if not lo then return nil, hi end
  return math.max(lo, math.min(hi, o.win.x + dx))
end

-- 拖太猛被甩下来：每帧喂窗口位置和时间，速度超过 fast 点/秒、或 window 秒内横向来回换向 turns 次 → 返回原因
function G.shaker(fast, window, turns)
  local sh = { fast = fast or 3000, window = window or 0.5, turns = turns or 2 }
  local last, dir, flips = nil, 0, {}
  function sh.feed(x, y, t)
    if not last then last = { x = x, y = y, t = t }; return nil end
    local dt = t - last.t
    if dt <= 0 then return nil end
    local dx, dy = x - last.x, y - last.y
    last = { x = x, y = y, t = t }
    local v = math.sqrt(dx * dx + dy * dy) / dt
    if v > sh.fast then return "太快" end
    if math.abs(dx) >= 2 then
      local d = dx > 0 and 1 or -1
      if dir ~= 0 and d ~= dir then flips[#flips + 1] = t end
      dir = d
    end
    while flips[1] and t - flips[1] > sh.window do table.remove(flips, 1) end
    if #flips >= sh.turns then return "来回晃" end
    return nil
  end
  function sh.reset() last, dir, flips = nil, 0, {} end
  return sh
end

-- 三次里说一次：第 1、4、7……次说
function G.every(n)
  local c = 0
  return function() c = c + 1; return c % n == 1 end
end

-- ---------------------------------------------------------------- 在窗口间跳（第三步）
G.HOP = { reach = 500, rise = 400, drop = 500, sec = 0.4, lift = 40 }   -- 横向够得着多远、往上 / 往下最多跳多高（点）、用多久、弧顶比高的那头再高多少（1 倍点）

-- 从她现在的位置（左边缘 x、框底 y）挑一段能跳过去的上沿：别的窗口的、横向 reach 以内、上下在 rise / drop 以内，挑最近的。
-- 返回那段和落点 x（她左边缘），没有返回 nil
function G.hopTarget(segs, x, y, exceptId)
  local best, bx, bd
  for _, s in ipairs(segs) do
    if s.id ~= exceptId and s.y >= y - G.HOP.rise and s.y <= y + G.HOP.drop then
      local tx = math.max(s.lo, math.min(s.hi, x))
      local d = math.abs(tx - x)
      if d > 0 and d <= G.HOP.reach and (not bd or d < bd) then best, bx, bd = s, tx, d end
    end
  end
  return best, bx
end

-- 跳的弧线：t 从 0 到 1，从 (x0, y0) 到 (x1, y1)，中间往上拱（弧顶比高的那头再高 h 点）
function G.arc(x0, y0, x1, y1, t, h)
  local top = math.min(y0, y1) - h
  -- 二次贝塞尔：控制点放在让弧顶刚好到 top 的高度
  local cy = 2 * top - (y0 + y1) / 2
  local u = 1 - t
  return x0 + (x1 - x0) * t, u * u * y0 + 2 * u * t * cy + t * t * y1
end

-- 缓动：上去先快后慢（规范 M2 的近似），落下先慢后快
function G.easeOut(t) return 1 - (1 - t) ^ 3 end
function G.easeIn(t) return t * t end

return G
