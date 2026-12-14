-- 夏目「脚下」：plugins/natsume/ground.lua 的 G.seat（坐到卡片上沿站哪、站不站得下）
local T = dofile((debug.getinfo(1, "S").source:match("^@(.*/)") or "./") .. "../../test/framework.lua")
local it, eq = T.it, T.eq
local G = require("plugins.natsume.ground")

-- 2 倍大小：框 236×282，脚下空 4 点；屏幕可用区 y 从 34 起（刘海屏菜单栏）
local SCR = { x = 0, y = 34, w = 1512, h = 948 }
local function seat(card, x, extra)
  local o = { card = card, scr = SCR, x = x, k = 2, bh = 282, foot = 4 }
  for k, v in pairs(extra or {}) do o[k] = v end
  return G.seat(o)
end

T.section("G.seat 坐到卡片上沿")

it("她在卡片上方范围里：原地坐下", function()
  eq(seat({ x = 1000, y = 500, w = 340, h = 400 }, 1050), 1050)
end)

it("她在卡片外面：夹到身子不出卡片两边", function()
  -- 身子左边 = x + 32，右边 = x + 206
  eq(seat({ x = 1000, y = 500, w = 340, h = 400 }, 500), 1000 - 32)
  eq(seat({ x = 1000, y = 500, w = 340, h = 400 }, 1400), 1000 + 340 - 206)
end)

it("上方站不下（卡片顶离可用区顶不到她身高）：不坐", function()
  local x, why = seat({ x = 1000, y = 34 + 282 - 4 - 1, w = 340, h = 400 }, 1050)
  eq(x, nil); eq(why, "上方站不下")
  eq(seat({ x = 1000, y = 34 + 282 - 4, w = 340, h = 400 }, 1050), 1050)
end)

it("卡比她身子还窄：不坐", function()
  local x, why = seat({ x = 1000, y = 500, w = 150, h = 400 }, 1000)
  eq(x, nil); eq(why, "卡太窄")
end)

it("答案卡：先试右端；右端挡住选区就换别处，都挡就不坐", function()
  local card = { x = 200, y = 600, w = 480, h = 300 }
  eq(seat(card, 100, { prefer = "right" }), 200 + 480 - 206)
  -- 选区在卡片上方右半边：右端不行，原地（夹到左端）可以
  eq(seat(card, 100, { prefer = "right", avoid = { x = 500, y = 560, w = 300, h = 30 } }), 200 - 32)
  -- 选区横跨整张卡上方：哪都不行
  local x, why = seat(card, 100, { prefer = "right", avoid = { x = 150, y = 560, w = 600, h = 30 } })
  eq(x, nil); eq(why, "会挡住选区")
end)

T.section("站在窗口上沿")

-- 2 倍：身子 32–206（宽 174）；窗口左边 90、右边 20 不站
local function win(f) return { win = f, scr = SCR, k = 2, bh = 282, foot = 4 } end

it("能站的范围：身子在左边 + 90 到右边 − 20", function()
  local lo, hi = G.range(win({ x = 100, y = 500, w = 800, h = 400 }))
  eq(lo, 100 + 90 - 32); eq(hi, 100 + 800 - 20 - 206)
end)

it("窗口比她身子宽不了 110 点：站不下", function()
  eq(G.range(win({ x = 100, y = 500, w = 174 + 110, h = 400 })), 100 + 90 - 32)
  local lo, why = G.range(win({ x = 100, y = 500, w = 174 + 109, h = 400 }))
  eq(lo, nil); eq(why, "窗口太窄")
end)

it("窗口顶到菜单栏（最大化）：上方站不下", function()
  local lo, why = G.range(win({ x = 0, y = 34, w = 1512, h = 948 }))
  eq(lo, nil); eq(why, "上方站不下")
end)

it("窗口挪了：跟着平移；变窄了：夹回去；窄到站不下：nil", function()
  eq(G.follow(win({ x = 300, y = 500, w = 800, h = 400 }), 400), 700)
  eq(G.follow(win({ x = 300, y = 500, w = 500, h = 400 }), 400), 300 + 500 - 20 - 206)
  eq(G.follow(win({ x = 300, y = 500, w = 250, h = 400 }), 400), nil)
end)

it("拖太猛：速度过线、0.5 秒内来回换向两次都甩下来；慢慢拖不甩", function()
  local sh = G.shaker(3000, 0.5, 2)
  eq(sh.feed(0, 0, 0), nil)
  eq(sh.feed(20, 0, 1 / 60), nil)          -- 1200 点/秒
  eq(sh.feed(80, 0, 2 / 60), "太快")        -- 3600 点/秒
  sh.reset()
  eq(sh.feed(0, 0, 0), nil); eq(sh.feed(10, 0, 0.1), nil); eq(sh.feed(0, 0, 0.2), nil)
  eq(sh.feed(10, 0, 0.3), "来回晃")
  sh.reset()
  eq(sh.feed(0, 0, 0), nil); eq(sh.feed(10, 0, 0.1), nil); eq(sh.feed(0, 0, 0.2), nil)
  eq(sh.feed(10, 0, 0.9), nil)             -- 第二次换向隔太久：前一次过期了
end)

it("三次里说一次：第 1、4 次说", function()
  local say = G.every(3)
  eq(say(), true); eq(say(), false); eq(say(), false); eq(say(), true)
end)

T.section("在窗口间跳")

it("挑够得着的最近一段：别的窗口、横向 500 点、往上 400 往下 500 以内", function()
  local segs = {
    { id = 1, lo = 100, hi = 600, y = 500 },     -- 她脚下这个
    { id = 2, lo = 800, hi = 1100, y = 400 },    -- 右边高一点
    { id = 3, lo = 1300, hi = 1500, y = 300 },   -- 太远
    { id = 4, lo = 0, hi = 50, y = 1050 },       -- 太低
  }
  local s, x = G.hopTarget(segs, 550, 500, 1)
  eq(s.id, 2); eq(x, 800)
  eq(G.hopTarget(segs, 200, 500, 1), nil)      -- 离 2 号 600 点：够不着
end)

it("弧线：两头对得上，中间拱到比高的那头还高 h", function()
  local x, y = G.arc(0, 500, 100, 400, 0, 80); eq(x, 0); eq(y, 500)
  x, y = G.arc(0, 500, 100, 400, 1, 80); eq(x, 100); eq(y, 400)
  local lowest = 1e9
  for i = 0, 100 do local _, yy = G.arc(0, 500, 100, 400, i / 100, 80); lowest = math.min(lowest, yy) end
  T.ok(lowest < 400 - 40, "弧顶在高的那头上面")
end)

it("缓动两头对得上", function()
  eq(G.easeOut(0), 0); eq(G.easeOut(1), 1); eq(G.easeIn(0), 0); eq(G.easeIn(1), 1)
  T.ok(G.easeIn(0.5) < 0.5 and G.easeOut(0.5) > 0.5, "落下先慢后快、上去先快后慢")
end)

T.section("拖动落座")
local S = require("plugins.natsume.windowseat")

it("贴顶和 104 点用窗下坐席，105 点直接坐窗沿，窗下不足时回落", function()
  local scr = { x = 0, y = 30, w = 800, h = 600 }
  local w = { id = 1, x = 50, y = 30, w = 620, h = 510, stand = true }
  local function target(head, feet) return S.target({ w }, scr, 1, 340, head, feet) end
  local n = target(36, 170)
  eq(n.below, true); eq(n.y, 143)
  eq(target(52, 187).below, true)
  eq(target(53, 188), nil)
  w.y = 134; eq(target(133, 268).below, true)
  w.y = 135; eq(target(37, 180).below, false)
  w.y, w.h = 30, 160; eq(target(35, 170), nil)
end)

it("无边框全屏使用物理屏幕边界，普通最大化仍使用工作区", function()
  local full = { x = -1512, y = 0, w = 1512, h = 982 }
  local work = { x = -1512, y = 34, w = 1512, h = 948 }
  local screen = { frame = function() return work end, fullFrame = function() return full end }
  local rect = S.viewport(screen, { work })
  eq(rect.y, 34); eq(rect.fullscreen, false)
  rect = S.viewport(screen, { full })
  eq(rect.y, 0); eq(rect.fullscreen, true)
  local win = { id = 3, x = full.x, y = full.y, w = full.w, h = full.h, stand = true }
  local seat = S.target({ win }, rect, 1, -600, 5, 146)
  eq(seat.below, true); eq(seat.y, 113)
end)

it("座板两边有余量，前面的窗口遮住座板或窗沿就不触发", function()
  local scr = { x = -600, y = 0, w = 800, h = 640 }
  local w = { id = 1, x = -700, y = 0, w = 750, h = 500, stand = true }
  local cover = { id = 2, x = -230, y = 110, w = 100, h = 90 }
  eq(S.target({ cover, w }, scr, 1, -179, 9, 144), nil)
  eq(S.target({ cover, w }, scr, 1, -529, 9, 144).id, 1)
  eq(S.target({ cover, w }, scr, 1, -562, 9, 144), nil)
end)

it("停 150 毫秒才就绪，离开、移动超过 8 点、换窗口都重新计时", function()
  local win = { id = 1, pid = 9, y = 113, below = true, spanLo = 0, spanHi = 400 }
  local pointer = { x = 200, y = 10 }
  local n = S.confirm(nil, win, pointer, 0)
  eq(S.confirm(n, win, pointer, .149).ready, false)
  eq(S.confirm(n, win, { x = 208, y = 10 }, .15).ready, true)
  n = S.confirm(n, win, { x = 209, y = 10 }, .16)
  eq(n.ready, false)
  eq(S.confirm(n, nil, pointer, .32), nil)
  local other = { id = 2, pid = 9, y = 113, below = true, spanLo = 0, spanHi = 400 }
  eq(S.confirm(n, other, pointer, .33).ready, false)
  local trail = { { x = 0, y = 0, t = .01 }, { x = 6, y = 0, t = .03 } }
  T.ok(S.velocity(trail, .03) > 140)
  eq(S.velocity(trail, .18), 0)
end)

T.done()
