-- 夏目聊天 · 记忆条目的规矩（纯逻辑，不碰 hs，单测直接跑）：稳定的 id、「待追问」的挑法、整理后把 id 和「问过了」接回去。
-- 一条：{ id, kind = fact / event / her, text, date = "YYYY-MM-DD", ask = 一句追问（可无）, asked = 问过的日期（可无） }
-- 桌面互动第三批乙「记得昨天的事」：整理记忆时模型给「还不知道结果」的 event 写 ask；早上打招呼后挑一条问，问过记 asked。
local M = {}

-- 没有 id 的补一个（第一次读到旧的 记忆.json、模型新写的条目）；gen() 给新 id
function M.ensureIds(items, gen)
  local used, n = {}, 0
  for _, it in ipairs(items) do if it.id then used[it.id] = true end end
  for _, it in ipairs(items) do
    if not it.id or it.id == "" then
      repeat it.id = gen() until not used[it.id]
      used[it.id] = true
      n = n + 1
    end
  end
  return n
end

-- 交给模型的样子：不带 asked（不让它改），带 id（让它原样留着）
function M.forModel(items)
  local o = {}
  for i, it in ipairs(items) do o[i] = { id = it.id, kind = it.kind, text = it.text, date = it.date, ask = it.ask } end
  return o
end

-- 模型整理完：按 id（找不到再按原文）把旧条目的 id、asked 接回去；ask 只留 20 字以内的一句
function M.carry(old, new)
  local byId, byText = {}, {}
  for _, it in ipairs(old) do
    if it.id then byId[it.id] = it end
    byText[it.text] = it
  end
  for _, it in ipairs(new) do
    local o = (it.id and byId[it.id]) or byText[it.text]
    if o then it.id = o.id; it.asked = o.asked else it.id = nil end   -- 模型编的 id 不认
    if type(it.ask) ~= "string" or it.ask:match("^%s*$") or utf8.len(it.ask) == nil or utf8.len(it.ask) > 30 or it.kind ~= "event" then
      it.ask = nil
    end
  end
  return new
end

local function days(a, b)   -- 日期 a 到 b 差几天（b - a）
  local y1, m1, d1 = tostring(a):match("^(%d+)-(%d+)-(%d+)")
  local y2, m2, d2 = tostring(b):match("^(%d+)-(%d+)-(%d+)")
  if not (y1 and y2) then return nil end
  local t1 = os.time({ year = tonumber(y1), month = tonumber(m1), day = tonumber(d1), hour = 12 })
  local t2 = os.time({ year = tonumber(y2), month = tonumber(m2), day = tonumber(d2), hour = 12 })
  return math.floor((t2 - t1) / 86400 + 0.5)
end
M.days = days

-- 一条可问的：event、有 ask、没问过、事情在今天或前 3 天内；取最近的。记忆关着（enabled == false）一律 nil
function M.followUp(items, today, enabled)
  if enabled == false then return nil end
  local best, bestD
  for _, it in ipairs(items or {}) do
    if it.kind == "event" and it.ask and not it.asked then
      local d = days(it.date, today)
      if d and d >= 0 and d <= 3 and (not bestD or d < bestD) then best, bestD = it, d end
    end
  end
  return best
end

return M
