-- 天气：聊天卡的天气卡、聊天「此刻」里的一句（方案：~/.claude/plans/drifting-imagining-newell.md）
-- 用 Open-Meteo（免费、不要密钥）：城市名 → 经纬度（geocoding），再取当前和今天、明天的天气；缓存 30 分钟。
-- 城市在设置「02 聊天 › 天气城市」里填（chat.config.city）；空着就按这台 Mac 的定位（11-03 用户：根据定位）：
-- hs.location 拿经纬度（第一次会弹系统的定位权限，没给就说一句、不取），地名用系统的反查（不联网到别处）；定位 3 小时内复用。
-- 对外：
--   W.get(city, cb)  → cb({ place, now = {temp, text}, days = { {date, text, max, min, rain} ×2 } }) 或 cb(nil, 出错的一句)
--   W.peek(city)     上次取到的（不管多旧，没有是 nil）：聊天拼提示词时同步要用

local W = {}

local cache = {}               -- city → { at, data }
local coords = {}              -- city → { lat, lon, place }
local MAX_AGE = 30 * 60

-- WMO 天气代码 → 中文
local CODE = {
  [0] = "晴", [1] = "大致晴", [2] = "多云", [3] = "阴",
  [45] = "雾", [48] = "雾凇",
  [51] = "毛毛雨", [53] = "毛毛雨", [55] = "毛毛雨", [56] = "冻毛毛雨", [57] = "冻毛毛雨",
  [61] = "小雨", [63] = "中雨", [65] = "大雨", [66] = "冻雨", [67] = "冻雨",
  [71] = "小雪", [73] = "中雪", [75] = "大雪", [77] = "雪粒",
  [80] = "阵雨", [81] = "阵雨", [82] = "强阵雨", [85] = "阵雪", [86] = "强阵雪",
  [95] = "雷阵雨", [96] = "雷阵雨伴冰雹", [99] = "雷阵雨伴冰雹",
}
local function text(code) return CODE[tonumber(code) or -1] or "—" end

local function getJSON(url, cb)
  hs.http.asyncGet(url, nil, function(code, body)
    if code ~= 200 or not body then return cb(nil, code) end
    local ok, j = pcall(hs.json.decode, body)
    cb(ok and type(j) == "table" and j or nil, code)
  end)
end

local function locate(city, cb)
  if coords[city] then return cb(coords[city]) end
  local url = "https://geocoding-api.open-meteo.com/v1/search?count=1&language=zh&format=json&name=" .. hs.http.encodeForQuery(city)
  getJSON(url, function(j)
    local r = j and j.results and j.results[1]
    if not r then return cb(nil) end
    coords[city] = { lat = r.latitude, lon = r.longitude, place = r.name or city }
    cb(coords[city])
  end)
end

-- 定位：{ lat, lon, place, at }；拿到一次就停（不一直开着定位）
local here = nil
local HERE_AGE = 3 * 3600
local HERE = "@定位"            -- 缓存里按定位取的那份的键
local function locateHere(cb)
  if here and os.time() - here.at < HERE_AGE then return cb(here) end
  if not hs.location.servicesEnabled() then return cb(here, "系统的定位服务关着：设置 › 隐私与安全性 › 定位服务") end
  local st = hs.location.authorizationStatus()
  if st == "denied" or st == "restricted" then return cb(here, "没给 Hammerspoon 定位权限：设置 › 隐私与安全性 › 定位服务") end
  local done, timer = false, nil
  local function finish(loc)
    if done then return end
    done = true
    if timer then timer:stop() end
    hs.location.unregister("zhimo.weather")
    hs.location.stop()
    if not (loc and loc.latitude) then return cb(here, "定位没拿到（第一次要在系统弹窗里允许 Hammerspoon 使用定位）") end
    local p = { lat = loc.latitude, lon = loc.longitude, place = "这里", at = os.time() }
    local ok = pcall(hs.location.geocoder.lookupLocation, loc, function(good, res)
      local r = good and type(res) == "table" and res[1]
      if r then p.place = r.locality or r.subAdministrativeArea or r.administrativeArea or p.place end
      here = p
      cb(p)
    end)
    if not ok then here = p; cb(p) end
  end
  hs.location.register("zhimo.weather", function(loc) finish(loc) end)
  hs.location.start()
  local now = hs.location.get()
  if now and now.latitude and now.timestamp and os.time() - now.timestamp < HERE_AGE then return finish(now) end
  timer = hs.timer.doAfter(15, function() finish(hs.location.get()) end)
end
W.locateHere = locateHere

function W.peek(city)
  city = (city or ""):gsub("^%s+", ""):gsub("%s+$", "")
  local c = cache[city == "" and HERE or city]
  return c and c.data or nil
end

function W.get(city, cb)
  city = (city or ""):gsub("^%s+", ""):gsub("%s+$", "")
  local key = city == "" and HERE or city
  local c = cache[key]
  if c and os.time() - c.at < MAX_AGE then return cb(c.data) end
  local where = city == "" and locateHere or function(f) locate(city, f) end
  where(function(p, why)
    if not p then return cb(c and c.data or nil, c and nil or why or ("找不到这个城市：" .. city)) end
    local url = string.format("https://api.open-meteo.com/v1/forecast?latitude=%s&longitude=%s"
      .. "&current=temperature_2m,weather_code&daily=weather_code,temperature_2m_max,temperature_2m_min,precipitation_probability_max"
      .. "&timezone=auto&forecast_days=2", p.lat, p.lon)
    getJSON(url, function(j)
      local d = j and j.daily
      if not d or not d.time then return cb(c and c.data or nil, c and nil or "天气没取到（网络？）") end
      local data = { place = p.place, days = {} }
      if j.current then data.now = { temp = j.current.temperature_2m, text = text(j.current.weather_code) } end
      for i = 1, #d.time do
        data.days[i] = { date = d.time[i], text = text(d.weather_code[i]),
          max = d.temperature_2m_max[i], min = d.temperature_2m_min[i], rain = d.precipitation_probability_max and d.precipitation_probability_max[i] }
      end
      cache[key] = { at = os.time(), data = data }
      cb(data)
    end)
  end)
end

-- 一行写法：「今天 · 雷阵雨 24–32°，降雨 80%」
function W.line(day, label)
  if not day then return "" end
  local s = string.format("%s · %s %d–%d°", label or day.date, day.text, math.floor((day.min or 0) + 0.5), math.floor((day.max or 0) + 0.5))
  if day.rain then s = s .. string.format("，降雨 %d%%", day.rain) end
  return s
end

return W
