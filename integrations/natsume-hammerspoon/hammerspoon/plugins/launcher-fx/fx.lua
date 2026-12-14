-- 纸墨启动器 · 汇率表（用户 10-25 要计算器能换汇率）。
-- 插件化重构 R6 从 launcher/fx.lua 搬进插件 launcher-fx，逻辑没改；别的插件经 ctx.use("fx") 拿（聊天的汇率卡）。
-- 只拉汇率表，不把用户打的金额发出去。一天拉一次，存在本机 ~/.local/state/natsume/launcher/exchange-rates.json；
-- 拉不到（离线）就用缓存，结果行上写着汇率日期。
-- 两个免费、不要密钥的接口：欧洲央行参考汇率（frankfurter，29 种，工作日更新）为主；
-- ExchangeRate-API（open.er-api.com，166 种，每天更新，条款要求注明来源）补欧洲央行没有的货币，结果行写明来源。

local M = {}

local paths = require("core.paths")
local dir = paths.state .. "/launcher"
local FILE = dir .. "/exchange-rates.json"
local SOURCES = {
  { name = "欧洲央行", url = "https://api.frankfurter.dev/v1/latest?base=EUR",
    parse = function(d) return d.base, d.rates, d.date end },
  { name = "ExchangeRate-API", url = "https://open.er-api.com/v6/latest/USD",
    parse = function(d)
      if d.result ~= "success" then return nil end
      return d.base_code, d.rates, os.date("!%Y-%m-%d", tonumber(d.time_last_update_unix) or os.time())
    end },
}
local MAX_AGE = 20 * 3600              -- 超过 20 小时就重拉（一天一次）

local cache = nil                      -- {fetched = 秒, sources = {{name, date, base, rates}}}
local busy = false

local function load()
  if cache then return cache end
  local source = paths.stateRead(FILE, "启动器/汇率.json")
  if hs.fs.attributes(source) then
    local ok, d = pcall(hs.json.read, source)
    if ok and type(d) == "table" and type(d.sources) == "table" then cache = d end
  end
  return cache
end

function M.get() return load() end

-- 需要时（缓存没有或太旧）在后台拉一次；拉到了 cb(表)
function M.refresh(cb)
  local c = load()
  if busy or (c and os.time() - (c.fetched or 0) < MAX_AGE) then return end
  busy = true
  local got, left = {}, #SOURCES
  local function finish()
    left = left - 1
    if left > 0 then return end
    busy = false
    local list = {}
    for _, s in ipairs(SOURCES) do if got[s.name] then list[#list + 1] = got[s.name] end end
    if #list == 0 then return end      -- 都没拉到：留着旧缓存
    cache = { fetched = os.time(), sources = list }
    require("core.util").mkdirs(dir)
    hs.json.write(cache, FILE, false, true)
    if cb then cb(cache) end
  end
  for _, s in ipairs(SOURCES) do
    hs.http.asyncGet(s.url, nil, function(code, body)
      if code == 200 and body then
        local ok, d = pcall(hs.json.decode, body)
        if ok and type(d) == "table" then
          local base, rates, date = s.parse(d)
          if base and type(rates) == "table" then got[s.name] = { name = s.name, base = base, rates = rates, date = date } end
        end
      end
      finish()
    end)
  end
end

return M
