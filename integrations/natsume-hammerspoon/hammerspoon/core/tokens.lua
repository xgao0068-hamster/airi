-- 设计规范的值（设计规范/tokens.json）和画布颜色换算，只留这一份（计划 §3 第 10 条，§5）。
-- 以前 picker、roam、ask、listen 各读一次 tokens.json、各带一套读不到时的备用色；
-- 备用色还是各自的（它们本来就不一样，读不到时各自照旧），这里只管读和换算。
--
--   local tokens = require("core.tokens")
--   tokens.read()            整个 tokens.json 的表；读不到是 {}
--   tokens.dark()            color.dark 那一组；读不到是 {}
--   tokens.ok()              这次读到了没有
--   tokens.of("#1c1c1e", a)  sRGB 十六进制 → hs.canvas 要的 { red, green, blue, alpha }（出自 natsume/color.lua）

local paths = require("core.paths")

local T = {}

T.path = paths.design .. "/tokens.json"

local found = false

-- 每次现读：tokens.json 改了不用重载（老代码也是在要用时读）
function T.read()
  local ok, t = pcall(hs.json.read, T.path)
  found = ok and type(t) == "table"
  return found and t or {}
end

function T.dark()
  local t = T.read()
  local c = type(t.color) == "table" and t.color.dark
  if type(c) ~= "table" then found = false; return {} end
  return c
end

function T.ok() return found end

-- ---------------------------------------------------------------- 画布颜色
-- 为什么要换：hs.canvas 把 {hex=…} 当成 Generic RGB（伽马 1.8）来解释，不是 sRGB（伽马约 2.2），
-- 越暗的颜色被抬得越多：#1c1c1e 画出来约 #252528，墨绿发白（设计批评第五轮第 1 条）。
-- 换算：每个通道先按 sRGB 转成线性光，再取 1/1.8 次方，画布按 1.8 解回来正好是原来的 sRGB 值。

local function lin(c)                       -- sRGB 编码值 → 线性光
  if c <= 0.04045 then return c / 12.92 end
  return ((c + 0.055) / 1.055) ^ 2.4
end

-- 有彩色的还差一点（Generic RGB 的原色和 sRGB 不完全一样）：画布上用到的几个直接放校准好的值。
-- 校准：画一块、imageFromCanvas 导出、取色，按差值调，三轮后读回正好是规范值（10-25：墨绿 159,184,164）
local cache = {
  ["#9fb8a4"] = { 0.53438, 0.67367, 0.56811 },
}

-- T.of("#1c1c1e", 0.5) → { red, green, blue, alpha }
function T.of(h, a)
  h = tostring(h or "#000000"):lower()
  local base = cache[h]
  if not base then
    local s = h:gsub("^#", "")
    local r, g, b = tonumber(s:sub(1, 2), 16) or 0, tonumber(s:sub(3, 4), 16) or 0, tonumber(s:sub(5, 6), 16) or 0
    base = { lin(r / 255) ^ (1 / 1.8), lin(g / 255) ^ (1 / 1.8), lin(b / 255) ^ (1 / 1.8) }
    cache[h] = base
  end
  return { red = base[1], green = base[2], blue = base[3], alpha = a or 1 }
end

return T
