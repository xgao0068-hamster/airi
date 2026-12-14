-- 启动器 · 应用名的拼音（需求 05 第 3 条）：名字里有汉字的，生成「全拼 首字母」只拿来搜，不显示。
-- 哔哩哔哩 → "bilibili blbl"，Calculator 计算器 → "jisuanqi jsq"（只转汉字那部分）。
-- 转换是 core/pinyin.swift 编出来的小程序（macOS 自带的 CFStringTransform，不联网；11-07 晚搬到 core，口令按读音比也用它，
-- 编和跑见 core/pinyin.lua）。按名字缓存在本机状态目录：
-- 扫应用时只查缓存，没见过的名字攒起来，扫完一次性交给小程序，回来再补进列表；呼出时不算。
-- 用法：get(名字) 拿缓存（没有就记下要算）→ flush(做完了调的函数) 把记下的算掉。

local PY = {}
local P = require("core.paths")
local U = require("core.util")

local CP = require("core.pinyin")
PY.src, PY.bin = CP.src, CP.bin
PY.dir = P.state .. "/launcher"
PY.file = PY.dir .. "/pinyin.json"

local cache                 -- 名字 → "全拼 首字母"（没有汉字、转不出来的是 ""）
local pending = {}          -- 名字 → true：还没算的
local busy = false          -- 小程序正在跑（跑完再看 pending 里有没有新攒的）

-- 有没有汉字（CJK 统一表意文字和扩展 A、兼容表意文字）
function PY.hasHan(s)
  local ok, found = pcall(function()
    for _, c in utf8.codes(s or "") do
      if (c >= 0x3400 and c <= 0x9FFF) or (c >= 0xF900 and c <= 0xFAFF) then return true end
    end
    return false
  end)
  return ok and found
end

local function load()
  if cache then return end
  local file = PY.file
  if PY.dir == P.state .. "/launcher" then file = P.stateRead(file, "启动器/拼音.json") end
  local t = hs.fs.attributes(file) and hs.json.read(file)
  cache = type(t) == "table" and t or {}
end

local function save()
  U.mkdirs(PY.dir)
  local f = io.open(PY.file, "w")
  if f then f:write(hs.json.encode(cache)); f:close() end
end

-- 小程序的输出：一行「全拼<Tab>首字母」，和送进去的名字一行对一行
function PY.parse(out, names)
  local map, i = {}, 0
  for line in ((out or "") .. "\n"):gmatch("([^\n]*)\n") do
    i = i + 1
    if i > #names then break end
    local full, ini = line:match("^(%l*)\t(%l*)$")
    map[names[i]] = (full and full ~= "") and (full .. " " .. ini) or ""
  end
  return map
end

-- 缓存里的拼音；没有汉字返回 nil；没算过的先记下，返回 nil
function PY.get(name)
  if not PY.hasHan(name) then return nil end
  load()
  local v = cache[name]
  if v == nil then pending[name] = true; return nil end
  return v ~= "" and v or nil
end

local function task(path, args, cb)
  local t
  t = U.keep(hs.task.new(path, function(code, out, err) U.drop(t); cb(code, out, err) end, args))
  t:start()
  return t
end

-- 没有或比源码旧就现编（约 2 秒，只在第一次和改了 pinyin.swift 以后；core/pinyin.lua）
local function ensureBin(cb) CP.ensureBin(cb, PY.src, PY.bin) end

-- 把记下的名字算掉，算完调 done(算了几个, 出错原因)；没有要算的就不调
function PY.flush(done)
  if busy or not next(pending) then return end
  local names = {}
  for n in pairs(pending) do names[#names + 1] = n end
  table.sort(names)
  pending, busy = {}, true
  local function fail(why)
    busy = false
    for _, n in ipairs(names) do pending[n] = true end   -- 下次扫应用再试
    if done then done(0, why) end
  end
  ensureBin(function(ok)
    if not ok then return fail("编不出 pinyin") end
    U.mkdirs(PY.dir)
    local list = PY.dir .. "/pinyin-pending.txt"
    local f = io.open(list, "w")
    if not f then return fail("写不了待算列表") end
    f:write(table.concat(names, "\n"), "\n")
    f:close()
    task(PY.bin, { list }, function(code, out)
      os.remove(list)
      if code ~= 0 then return fail("pinyin 退出码 " .. tostring(code)) end
      busy = false
      load()
      for n, v in pairs(PY.parse(out, names)) do cache[n] = v end
      save()
      if done then done(#names) end
      if next(pending) then PY.flush(done) end   -- 跑的时候又攒了新的
    end)
  end)
end

-- 测试用：清掉内存里的缓存和待算
function PY.reset() cache, pending, busy = nil, {}, false end

return PY
