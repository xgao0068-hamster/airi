-- 天气播报的句子（纯逻辑，不碰 hs，单测直接跑）：天气数据（natsume-chat/weather.lua 的 W.get 给的）→ 中文气泡 + 日语声音。
-- 说法都在 plugins/natsume/japanese-lines.json 的「天气」那段，每类几种、轮着挑（ja.pick）；这里只管挑哪几类、把数字填进去。
--   Fc.report(data, which, now)  口令「今天 / 明天天气怎么样」：which = "today"（现在 + 今天 + 一句叮嘱）/ "tomorrow"（明天 + 叮嘱）
--   Fc.fail(now)                 没取到
--   Fc.greetJa(day, ev, now)     早上打招呼的日语（气泡照旧是 lines.lua 的 L.greet）：早上好 + 今天天气 + 叮嘱 + 第一个日程几点
local Fc = {}

-- ja（夏目的日语对照）用到时再取，经夏目服务 natsume.ja 现查（11-07 架构检查：插件之间不直接 require）：
-- 单独重载夏目（core.reload("natsume")）会换掉 plugins.natsume.* 模块，存旧的会读到旧配置。
-- natsume-desktop 起来时 Fc.jaFrom(取法) 设好；单测里设成直接 require。取不到时当没有说法（各类都挑不到）
local getJa = function() return nil end
function Fc.jaFrom(fn) getJa = fn end
local NOJA = { data = {}, pick = function() return nil end }
local function J() return getJa() or NOJA end

local function W() return J().data["weather"] or {} end
local function r(x) return math.floor((tonumber(x) or 0) + 0.5) end
local function zhNum(x) local n = r(x); return n < 0 and ("零下 " .. -n) or tostring(n) end
local function jaNum(x) local n = r(x); return n < 0 and ("マイナス" .. -n) or tostring(n) end

-- 中文天气说法（weather.lua 的「雷阵雨」这类）→ 日语；表里没有就原样（Fish 照汉字念）
function Fc.word(zh) local m = W()["phrasing"] or {}; return m[zh] or zh end

local function fill(s, vars) return (tostring(s or ""):gsub("{(.-)}", function(k) local v = vars[k]; return v ~= nil and tostring(v) or "" end)) end

-- 一类里挑一句，按语言填好：{ zh, ja }（这类没写、这会儿挑不到 → nil）
local function part(name, vars, now)
  local it = J().pick(W()[name], "天气." .. name, now)
  if type(it) == "string" then return { ja = fill(it, vars.ja) } end
  if type(it) ~= "table" then return nil end
  return { zh = it["chinese"] and fill(it["chinese"], vars.zh) or nil, ja = it["japanese"] and fill(it["japanese"], vars.ja) or nil }
end

local function varsFor(data, day)
  local zh, ja = { ["places"] = data and data.place or "" }, { ["places"] = data and data.place or "" }
  if day then
    zh["weather"], ja["weather"] = day.text, Fc.word(day.text)
    zh["minimum"], ja["minimum"] = zhNum(day.min), jaNum(day.min)
    zh["maximum"], ja["maximum"] = zhNum(day.max), jaNum(day.max)
    zh["rainfall"], ja["rainfall"] = r(day.rain), r(day.rain)
  end
  local now = data and data.now
  if now then
    zh["now"], ja["now"] = zhNum(now.temp), jaNum(now.temp)
    zh["currentWeather"], ja["currentWeather"] = now.text, Fc.word(now.text)
  end
  return { zh = zh, ja = ja }
end

-- 要不要带伞：天气里有「雨」，或降雨概率 ≥ 60%（和 lines.lua 的 L.rainy 一样）
function Fc.rainy(day) return day ~= nil and ((tostring(day.text or ""):find("雨") ~= nil) or (tonumber(day.rain) or 0) >= 60) end

-- 一句叮嘱挑哪类：带伞 > 热 > 冷 > 晴；都不是 → nil
function Fc.tip(day)
  if not day then return nil end
  local th = W()["thresholds"] or {}
  if Fc.rainy(day) then return "umbrella" end
  if tonumber(day.max) and day.max >= (tonumber(th["hot"]) or 34) then return "hot" end
  if tonumber(day.max) and day.max <= (tonumber(th["cold"]) or 12) then return "cold" end
  if day.text == "晴" or day.text == "大致晴" then return "clear" end
  return nil
end

local function join(parts, key)
  local out = {}
  for _, p in ipairs(parts) do if p and p[key] and p[key] ~= "" then out[#out + 1] = p[key] end end
  return table.concat(out, key == "zh" and "" or "")
end

-- 口令播报：返回 中文, 日语；数据不全返回 nil
function Fc.report(data, which, now)
  local days = data and data.days
  local day = days and days[which == "tomorrow" and 2 or 1]
  if not (day and day.text) then return nil end
  local v = varsFor(data, day)
  local parts = {}
  if which ~= "tomorrow" and data.now and data.now.temp then parts[#parts + 1] = part("now", v, now) end
  parts[#parts + 1] = part(which == "tomorrow" and "tomorrow" or "today", v, now)
  local tip = Fc.tip(day)
  if tip then parts[#parts + 1] = part(tip, v, now) end
  local zh, ja = join(parts, "zh"), join(parts, "ja")
  if zh == "" then return nil end
  return zh, ja ~= "" and ja or nil
end

function Fc.fail(now)
  local p = part("unavailableValue", { zh = {}, ja = {} }, now)
  return p and p.zh or "天气没取到。", p and p.ja or nil
end

-- 「9時」「9時半」「9時15分」
function Fc.jaClock(t)
  local d = os.date("*t", t)
  if d.min == 0 then return d.hour .. "時" end
  if d.min == 30 then return d.hour .. "時半" end
  return d.hour .. "時" .. d.min .. "分"
end

-- 早上打招呼的日语：day = 今天的天气或 nil；ev = 今天第一个日程或 nil（只念几点，日程名是中文、不念）
function Fc.greetJa(day, ev, now)
  local out = {}
  local function add(p) if p and p.ja and p.ja ~= "" then out[#out + 1] = p.ja end end
  add(part("goodMorning", { zh = {}, ja = {} }, now))
  if day and day.text then
    local v = varsFor(nil, day)
    add(part("morningWeather", v, now))
    local tip = Fc.tip(day)
    if tip then add(part(tip, v, now)) end
  end
  if ev and tonumber(ev.start) then add(part("firstThing", { zh = {}, ja = { ["时间"] = Fc.jaClock(ev.start) } }, now))
  else add(part("noSchedule", { zh = {}, ja = {} }, now)) end
  if #out == 0 then return nil end
  return table.concat(out, "")
end

return Fc
