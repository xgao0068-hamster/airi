-- 夏目走动 · 探头：plugins/natsume-roam/peek.lua（被盖住又没露出处时，站到窗口边线上）
local T = dofile((debug.getinfo(1, "S").source:match("^@(.*/)") or "./") .. "../../test/framework.lua")
local it, eq = T.it, T.eq
local P = require("plugins.natsume-roam.peek")

-- 屏宽 1512，她 236 宽，离屏边留 24：左边缘能在 24 到 1252
local LO, HI, BW = 24, 1512 - 236 - 24, 236

T.section("P.at 探头站哪")

it("盖她的窗口两边线都行：挑近的那条", function()
  local front = { 300, 1100 }
  eq(P.at(900, BW, LO, HI, front, { front }), 1100 - 118)
  eq(P.at(400, BW, LO, HI, front, { front }), 300 - 118)
end)

it("边线外那半边又被别的窗口挡住：换另一条", function()
  local front = { 300, 1100 }
  local other = { 1050, 1400 }   -- 右边线外面全被挡
  eq(P.at(900, BW, LO, HI, front, { front, other }), 300 - 118)
end)

it("窗口铺满整屏宽（两条边线都在屏外）：探不了头", function()
  eq(P.at(900, BW, LO, HI, { 0, 1512 }, { { 0, 1512 } }), nil)
end)

it("两边都被挡：探不了头", function()
  local front = { 300, 1100 }
  eq(P.at(900, BW, LO, HI, front, { front, { 0, 320 }, { 1050, 1512 } }), nil)
end)

it("coverage 合并重叠的区间", function()
  eq(P.coverage(0, 100, { { 0, 50 }, { 25, 75 } }), 0.75)
  eq(P.coverage(0, 100, {}), 0)
end)

T.done()
