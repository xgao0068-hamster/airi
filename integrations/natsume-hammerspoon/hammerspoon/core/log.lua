-- 详细日志（2026-10-30 用户要的：查「连续打开应用偶尔失效」「空白内容替换不进去」）。
-- 一行一个事件：「2026-10-30 23:41:05.123 事件名 {JSON}」，人能直接读，也能用脚本筛。
-- 文件满 5 MB 改名成 .1（原来的 .1 变 .2），最多留 3 份。写之前把长得像密钥的串换成 ***。
-- 启动器（launcher.log）、问大模型（ask.log）和夏目各模块的 line 日志（voice / chat / roam / reminders / listen.log）共用。内容记全文：用户 10-30 定的，自己的机器。
-- 例外（#246）：core.log 和 launcher.log 写之前先过 core/redact.lua 去敏（只记类别和数字），这里的 J.new 不管。
-- 插件化重构 R1：从 launcher/jlog.lua 原样搬进 core（J.new 一字没改），只在末尾加了 J.open；R3 删了老的那份。

local J = {}

local MAX, KEEP = 5 * 1024 * 1024, 3

local ESC = { ['"'] = '\\"', ['\\'] = '\\\\', ['\n'] = '\\n', ['\r'] = '\\r', ['\t'] = '\\t' }
local function escChar(c) return ESC[c] or string.format("\\u%04x", c:byte()) end

-- 自己编 JSON，不用 hs.json.encode：那个碰到半个中文字（不合法的 UTF-8）会出错，键的顺序也乱；这里 id 排第一，其余按字母
local function enc(v, depth)
  local t = type(v)
  if t == "nil" then return "null" end
  if t == "boolean" then return tostring(v) end
  if t == "number" then
    if v ~= v or v == math.huge or v == -math.huge then return "null" end
    if math.type(v) == "integer" or (v == math.floor(v) and math.abs(v) < 1e15) then return string.format("%d", v) end
    local s = string.format("%.3f", v):gsub("0+$", ""):gsub("%.$", "")
    return s
  end
  if t == "string" then return '"' .. v:gsub('[%c"\\]', escChar) .. '"' end
  if t ~= "table" then return '"' .. tostring(v):gsub('[%c"\\]', escChar) .. '"' end
  if depth > 6 then return '"…"' end
  local n = #v
  if n > 0 then
    local isArr = true
    for k in pairs(v) do if math.type(k) ~= "integer" or k < 1 or k > n then isArr = false; break end end
    if isArr then
      local o = {}
      for i = 1, n do o[i] = enc(v[i], depth + 1) end
      return "[" .. table.concat(o, ",") .. "]"
    end
  end
  local keys = {}
  for k in pairs(v) do keys[#keys + 1] = tostring(k) end
  table.sort(keys, function(a, b)
    if a == "id" or b == "id" then return a == "id" and b ~= "id" end
    return a < b
  end)
  local o = {}
  for _, k in ipairs(keys) do
    local val = v[k]
    if val == nil then val = v[tonumber(k)] end
    o[#o + 1] = '"' .. k:gsub('[%c"\\]', escChar) .. '":' .. enc(val, depth + 1)
  end
  return "{" .. table.concat(o, ",") .. "}"
end
J.encode = function(v) return enc(v, 0) end

local function scrub(s)
  -- DeepSeek 一类的密钥：词首的 sk- 后面跟 16 个以上字母数字（「task-list」这种普通词不动）
  s = s:gsub("%f[%w]sk%-([%w%-_]+)", function(k) if #k >= 16 then return "sk-***" end end)
  s = s:gsub("([Bb]earer%s+)[^%s\"\\]+", "%1***")
  return s
end

local function stamp()
  local t = hs.timer.secondsSinceEpoch()
  return os.date("%Y-%m-%d %H:%M:%S", math.floor(t)) .. string.format(".%03d", math.floor((t % 1) * 1000))
end

-- 返回一个记日志的表：log(事件名, 字段表) 记一行事件；log.line(文字) 记一行普通文字（原来的简单日志）
-- log.last 是最后记过的事件名（主线程被卡时，slow 行用来对上卡在哪一步）
function J.new(dir, name)
  local path = dir .. "/" .. name
  local size
  local L = { last = nil }
  local function write(s)
    if not size then
      local acc = ""
      for part in dir:gmatch("[^/]+") do acc = acc .. "/" .. part; hs.fs.mkdir(acc) end
      size = hs.fs.attributes(path, "size") or 0
    end
    if size + #s > MAX then
      for i = KEEP - 2, 1, -1 do os.rename(path .. "." .. i, path .. "." .. (i + 1)) end
      os.rename(path, path .. ".1")
      size = 0
    end
    local f = io.open(path, "a")
    if not f then return end
    f:write(s); f:close()
    size = size + #s
  end
  function L.line(text) write(stamp() .. " " .. scrub(tostring(text)) .. "\n") end
  setmetatable(L, { __call = function(_, ev, fields)
    L.last = ev
    local ok, body = pcall(enc, fields or {}, 0)
    write(stamp() .. " " .. ev .. " " .. scrub(ok and body or ('{"encodeError":' .. enc(tostring(body), 0) .. '}')) .. "\n")
  end })
  L.path = path
  return L
end

-- 同一个文件只开一个写手（各自记 size 的话，两份写手会把轮转算错）。
-- dir 不带末尾斜杠；插件的 ctx.log 和 core 自己的 core.log 都从这里拿。
local opened = {}
function J.open(dir, name)
  local key = dir .. "/" .. name
  if not opened[key] then opened[key] = J.new(dir, name) end
  return opened[key]
end

return J
