-- 夏目走动 · 探头（需求单丁4，站在窗口上第一步一起做，11-02）：桌面层时被当前窗口盖住、这块屏底边又没有整个人露得出来的地方，
-- 就不走开了，站到盖她那个窗口的左边线或右边线上，让窗口自然挡住她半边（她在桌面层，本来就在所有窗口下面）。只在 Dock 上沿那一条。
-- 纯逻辑，不碰 hs；单测 peek_spec.lua。区间都是屏幕点的 { 左, 右 }。

local P = {}

P.maxCover = 0.6   -- 站到边线上后，被所有窗口挡住的比例不超过这么多才算「探得出头」（前面那个窗口本来就挡一半）

-- 区间 [a, a+w] 被 blocks 盖住的比例
function P.coverage(a, w, blocks)
  local segs = {}
  for _, b in ipairs(blocks) do
    local l, r = math.max(a, b[1]), math.min(a + w, b[2])
    if r > l then segs[#segs + 1] = { l, r } end
  end
  table.sort(segs, function(p, q) return p[1] < q[1] end)
  local sum, cl, cr = 0, nil, nil
  for _, sg in ipairs(segs) do
    if cr and sg[1] <= cr then cr = math.max(cr, sg[2])
    else if cr then sum = sum + cr - cl end; cl, cr = sg[1], sg[2] end
  end
  if cr then sum = sum + cr - cl end
  return sum / w
end

-- x = 她左边缘，bw = 她宽，lo / hi = 她左边缘能到的范围（屏幕两边留了空），front = 盖她那个窗口的区间，blocks = 这一条上所有窗口的区间。
-- 返回离她最近的边线位置（她左边缘的 x），没有就 nil
function P.at(x, bw, lo, hi, front, blocks)
  local best
  for _, c in ipairs({ front[1] - bw / 2, front[2] - bw / 2 }) do
    if c >= lo and c <= hi and P.coverage(c, bw, blocks) <= P.maxCover
      and (not best or math.abs(c - x) < math.abs(best - x)) then best = c end
  end
  return best
end

return P
