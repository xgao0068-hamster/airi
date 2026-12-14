-- 夏目最小物理：plugins/natsume/physics.lua（地面线段、下落、丢出去、被窗口挤开）
local T = dofile((debug.getinfo(1, "S").source:match("^@(.*/)") or "./") .. "../../test/framework.lua")
local it, eq = T.it, T.eq
local P = require("plugins.natsume.physics")

-- 2 倍：框 236×282，脚下空 4，身子在框里 32–206；上沿左边 90、右边 20 不站
local O = { k = 2, bh = 282, foot = 4, fig = { l = 16, r = 103 }, left = 90, right = 20 }
local WORLD = { left = 24, right = 1512 - 236 - 24, top = 34, bh = 282, floor = 982 }
local function win(id, x, y, w, h) return { id = id, x = x, y = y, w = w, h = h, top = 34 } end
local function fly(b, segs)
  local acc, r = 0, nil
  for _ = 1, 600 do
    r, acc = P.advance(b, acc, 1 / 60, WORLD, segs)
    if r then return r end
  end
end

T.section("地面线段（露出来的上沿）")

it("一个窗口：上沿去掉左 90、右 20，换成她左边缘的范围", function()
  local s = P.segments({ win(1, 100, 500, 800, 400) }, O)
  eq(#s, 1)
  eq(s[1].lo, 100 + 90 - 32); eq(s[1].hi, 100 + 800 - 20 - 206); eq(s[1].y, 504); eq(s[1].id, 1)
end)

it("后面的窗口：被前面窗口挡住她身子那块的部分挖掉，两边露出来的还能站", function()
  local front = win(1, 500, 300, 300, 600)        -- 盖住后面那个窗口上沿的中间一段
  local back = win(2, 100, 500, 1100, 300)
  local s = P.segments({ front, back }, O)
  local mine = {}
  for _, x in ipairs(s) do if x.id == 2 then mine[#mine + 1] = x end end
  eq(#mine, 2)
  eq(mine[1].hi, 500 - 206)                        -- 左边那段：身子右边到前面窗口左边为止
  eq(mine[2].lo, 800 - 32)                         -- 右边那段：身子左边从前面窗口右边起
end)

it("前面窗口在她头顶上方够远（不挡身子那块）：不挖", function()
  local front = win(1, 500, 34, 300, 100)          -- 底边 134，她站在后面窗口上时头顶在 504-282=222
  local s = P.segments({ front, win(2, 100, 504, 1100, 300) }, O)
  local n = 0
  for _, x in ipairs(s) do if x.id == 2 then n = n + 1 end end
  eq(n, 1)
end)

it("上方站不下（顶到菜单栏）、露出来的太窄：没有线段", function()
  eq(#P.segments({ win(1, 0, 34, 1512, 948) }, O), 0)
  eq(#P.segments({ win(1, 100, 500, 200, 300) }, O), 0)
end)

it("身子被前面窗口盖住了吗", function()
  local wins = { win(1, 500, 300, 300, 600), win(2, 100, 500, 1100, 300) }
  eq(P.covered(P.body(250, 504, O), wins, 2), false)
  eq(P.covered(P.body(400, 504, O), wins, 2), true)
end)

T.section("下落、丢出去")

it("固定步长：一样的丢法，定时器快慢不同也落在同一个地方", function()
  local segs = P.segments({ win(1, 100, 600, 1200, 300) }, O)
  local a = { x = 300, y = 400, vx = 900, vy = -1200 }
  local b = { x = 300, y = 400, vx = 900, vy = -1200 }
  fly(a, segs)
  local acc, r = 0, nil
  for _ = 1, 400 do r, acc = P.advance(b, acc, 1 / 37, WORLD, segs); if r then break end end
  T.ok(math.abs(a.x - b.x) < 0.001 and a.y == b.y, "落点一样")
end)

it("拿高了松手：直直往下掉，落在下面那个窗口的上沿；横向不在范围里就落到 Dock 上沿", function()
  local segs = P.segments({ win(1, 100, 500, 800, 400) }, O)
  local b = { x = 400, y = 300, vx = 0, vy = 0 }
  eq(fly(b, segs), segs[1]); eq(b.y, 504)
  local c = { x = 1100, y = 300, vx = 0, vy = 0 }
  T.ok(fly(c, segs).floor, "落到 Dock 上沿"); eq(c.y, 982)
end)

it("丢得很快也不穿过上沿（扫掠）", function()
  local segs = P.segments({ win(1, 100, 500, 800, 400) }, O)
  local b = { x = 400, y = 470, vx = 0, vy = 2600 }        -- 一帧走 43 点，比上沿那条线厚得多
  eq(fly(b, segs), segs[1])
end)

it("往上丢：从窗口下面穿上去（单向平台），落下来时接住；顶到屏幕顶就停住往下掉", function()
  local segs = P.segments({ win(1, 100, 500, 800, 400) }, O)
  local b = { x = 400, y = 900, vx = 0, vy = -3500 }
  eq(fly(b, segs), segs[1])
  local up = { x = 400, y = 700, vx = 0, vy = -3500 }
  local acc = 0
  for _ = 1, 30 do
    local _, nextAcc = P.advance(up, acc, 1 / 60, WORLD, {})
    acc = nextAcc
  end
  T.ok(up.y - WORLD.bh >= WORLD.top, "没飞出屏幕顶")
end)

it("落地不弹不滑（11-12 用户：落地站稳交给落地动作）：砸得再重也不往上弹，带着横向速度落下就停在落点", function()
  local segs = P.segments({ win(1, 100, 500, 800, 400) }, O)
  local b = { x = 400, y = 100, vx = 0, vy = 0 }
  local acc, r, hopped = 0, nil, false
  for _ = 1, 600 do
    r, acc = P.advance(b, acc, 1 / 60, WORLD, segs)
    if b.vy < 0 then hopped = true end
    if r then break end
  end
  T.ok(not hopped, "没有弹起来"); eq(r, segs[1]); eq(b.vx, 0); eq(b.vy, 0)
  local c = { x = 500, y = 480, vx = 900, vy = 100 }          -- 带着横向速度落到窗口上（空中飞到约 590 落下）：停在落点，以前会接着滑出这段的右头（674）掉下去
  local acc2, r2, xl = 0, nil, nil
  for _ = 1, 600 do r2, acc2 = P.advance(c, acc2, 1 / 60, WORLD, segs); if r2 then break end end
  eq(r2, segs[1], "停在窗口上，不滑出去掉下来"); eq(c.vx, 0); T.ok(c.x < 674, "停在落点")
end)

it("往旁边甩：碰到屏幕边弹回来一点，不出屏", function()
  local b = { x = 1200, y = 600, vx = 3000, vy = -200 }
  local acc = 0
  for _ = 1, 10 do
    local _, nextAcc = P.advance(b, acc, 1 / 60, WORLD, {})
    acc = nextAcc
  end
  T.ok(b.x <= WORLD.right and b.vx <= 0, "弹回来")
end)

it("松手速度：取最近这段的平均，太快的夹住", function()
  local vx, vy = P.velocity({ { x = 0, y = 0, t = 0 }, { x = 100, y = -50, t = 0.1 } })
  eq(math.floor(vx + 0.5), 1000); eq(math.floor(vy + 0.5), -500)
  vx = P.velocity({ { x = 0, y = 0, t = 0 }, { x = 1000, y = 0, t = 0.1 } })
  eq(math.floor(vx + 0.5), P.K.maxV)
end)

it("松手时脚就在上沿附近：直接站上去（上 24、下 60 点以内）；正下侧第一段（落点影子）", function()
  local segs = P.segments({ win(1, 100, 500, 800, 400), win(2, 950, 700, 500, 200) }, O)
  eq(P.snap(segs, 400, 504 + 50), segs[1])
  eq(P.snap(segs, 400, 504 - 30), nil)
  eq(P.below(segs, 400, 300).id, 1)
  eq(P.below(segs, 1100, 300).id, 2)
  eq(P.below(segs, 400, 600), nil)
end)

T.section("被窗口挤开")

it("窗口右边从左边扫进她身子：往右推；左边从右边扫进：往左推；上下不重叠、本来就盖着：不推", function()
  local body = P.body(500, 982, O)                 -- 身子 532–706
  eq(P.push(body, { x = 100, y = 700, w = 400, h = 300 }, { x = 160, y = 700, w = 400, h = 300 }), 560 - 532)
  eq(P.push(body, { x = 720, y = 700, w = 400, h = 300 }, { x = 690, y = 700, w = 400, h = 300 }), 690 - 706)
  eq(P.push(body, { x = 100, y = 100, w = 400, h = 200 }, { x = 160, y = 100, w = 400, h = 200 }), 0)
  eq(P.push(body, { x = 520, y = 700, w = 400, h = 300 }, { x = 540, y = 700, w = 400, h = 300 }), 0)
end)

T.done()
