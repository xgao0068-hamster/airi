-- 启动器 · 打开次数随时间变淡（需求 05 第 14 条）。存的照旧是 { [路径] = { n = 次数, t = 上次打开（秒） } }，
-- n 按半衰期 14 天衰减：n × 0.5^(天数 / 14)。打开时先衰减再加 1；打分时网页那边按现在再衰减一次（launcher.js 的 useN）。
-- 旧数据直接沿用（以前的 n 是整数，t 已经有）。封顶 20 在打分时（和以前一样）。

local Use = {}
Use.half = 14 * 86400

function Use.decayed(e, now)
  if type(e) ~= "table" then return tonumber(e) or 0 end
  local n, t = tonumber(e.n) or 0, tonumber(e.t) or now
  return n * 0.5 ^ (math.max(0, now - t) / Use.half)
end

-- 记一次打开：u 是整张表，改的是 u[path]，返回新的那条
function Use.bump(u, path, now)
  local n = Use.decayed(u[path], now) + 1
  n = math.floor(n * 1000 + 0.5) / 1000          -- 留三位小数，hs.settings 里好看
  u[path] = { n = math.tointeger(n) or n, t = now } -- 「/」在 Lua 5.4 里总是小数，整数换回整数（5 而不是 5.0）
  return u[path]
end

return Use
