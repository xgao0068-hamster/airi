-- 汉字转拼音（11-07 晚从启动器搬来的 pinyin.swift，macOS 自带的 CFStringTransform，本机做、不联网）。
-- 两种用法：
--   CP.run(一行一个的名字, cb(code, 输出))  整段转（多音字按上下文读）：启动器给应用名做「全拼 首字母」（plugins/launcher/pinyin.lua）
--   CP.romanize(话)                           同步、逐字查表：口令按读音比（唤醒词、应用名、快捷指令），「项目设置」≈「夏目设置」
--     字表是第一次用时把常用汉字（U+4E00–U+9FFF）整批交给小程序转一遍，存在本机缓存；没建好之前 romanize 只留字母数字。
-- 小程序和字表都不进 git，每台 Mac 第一次用时自己编、自己建（编约 2 秒，建字表约 1 秒）。
local CP = {}
local P = require("core.paths")
local U = require("core.util")

CP.src = P.core .. "/pinyin.swift"
CP.bin = P.cache .. "/zhimo-natsume/bin/pinyin"
CP.tableFile = P.cache .. "/zhimo-natsume/拼音字表.json"

local chars                 -- 字 → 拼音（不带声调）；nil = 还没读 / 没建
local building = false      -- 正在建的开始时间（秒）；建了 30 秒还没好就当卡住了，允许再来

local function task(path, args, cb)
  local t
  t = U.keep(hs.task.new(path, function(code, out, err) U.drop(t); cb(code, out, err) end, args))
  t:start()
  return t
end

-- 没有或比源码旧就现编（srcPath / binPath 不给就是上面那两个；启动器的测试会换成临时目录里的）
function CP.ensureBin(cb, srcPath, binPath)
  srcPath, binPath = srcPath or CP.src, binPath or CP.bin
  local src, bin = hs.fs.attributes(srcPath), hs.fs.attributes(binPath)
  if bin and src and (bin.modification or 0) >= (src.modification or 0) then return cb(true) end
  U.mkdirs(binPath:match("^(.*)/"))
  task("/usr/bin/xcrun", { "swiftc", "-O", srcPath, "-o", binPath }, function(code) cb(code == 0) end)
end

-- 整段转：lines 是一行一个的字符串列表，cb(code, 输出)；输出一行「全拼<Tab>首字母」，和送进去的一行对一行
function CP.run(lines, cb)
  CP.ensureBin(function(ok)
    if not ok then return cb(-1, nil, "编不出 pinyin") end
    local list = os.tmpname()
    local f = io.open(list, "w")
    if not f then return cb(-1, nil, "写不了待算列表") end
    f:write(table.concat(lines, "\n"), "\n")
    f:close()
    -- 结果写进文件再读：两万字的字表输出有 200 KB，直接走 hs.task 的输出管道会塞满、小程序卡住不退（11-07 晚实测）
    local res = list .. ".out"
    local q = function(s) return "'" .. s:gsub("'", "'\\''") .. "'" end
    task("/bin/sh", { "-c", "exec " .. q(CP.bin) .. " " .. q(list) .. " > " .. q(res) }, function(code, _, err)
      local g = io.open(res, "r")
      local out = g and g:read("a")
      if g then g:close() end
      os.remove(list); os.remove(res)
      cb(code, out, err)
    end)
  end)
end

local function readTable()
  local f = io.open(CP.tableFile, "r")
  if not f then return nil end
  local s = f:read("a"); f:close()
  local ok, j = pcall(hs.json.decode, s)
  return ok and type(j) == "table" and next(j) and j or nil
end

-- 字表：有就读进来；没有就建（异步，建好调 done(ok)）
function CP.prepare(done)
  if chars then return done and done(true) end
  chars = readTable()
  if chars then return done and done(true) end
  if building and hs.timer.secondsSinceEpoch() - building < 30 then return end
  building = hs.timer.secondsSinceEpoch()
  local list = {}
  for c = 0x4E00, 0x9FFF do list[#list + 1] = utf8.char(c) end
  CP.run(list, function(code, out)
    building = false
    if code ~= 0 or not out then return done and done(false) end
    local map, i = {}, 0
    for line in (out .. "\n"):gmatch("([^\n]*)\n") do
      i = i + 1
      if i > #list then break end
      local full = line:match("^(%l*)\t")
      if full and full ~= "" then map[list[i]] = full end
    end
    chars = map
    U.mkdirs(CP.tableFile:match("^(.*)/"))
    local f = io.open(CP.tableFile, "w")
    if f then f:write(hs.json.encode(map)); f:close() end
    if done then done(true) end
  end)
end

function CP.ready() return chars ~= nil end
-- 测试用：直接给一张字表
function CP.setTable(t) chars = t end

-- 一段话 → 读音：汉字换成拼音，英文字母、数字留着（小写），别的去掉。字表没建好时汉字也去掉
function CP.romanize(s)
  local out = {}
  for _, c in utf8.codes(s or "") do
    if c < 128 then
      local ch = string.char(c)
      if ch:match("%w") then out[#out + 1] = ch:lower() end
    elseif chars then
      local py = chars[utf8.char(c)]
      if py then out[#out + 1] = py end
    end
  end
  return table.concat(out)
end

-- 逐字的读音和字节位置：{ { r = 读音, e = 这个字最后一个字节的位置, h = 是不是汉字（非 ASCII） }, … }（按读音比开头一段时用）
function CP.spans(s)
  local out = {}
  s = s or ""
  for p, c in utf8.codes(s) do
    local e = (utf8.offset(s, 2, p) or (#s + 1)) - 1
    local r = ""
    if c < 128 then
      local ch = string.char(c)
      if ch:match("%w") then r = ch:lower() end
    elseif chars then r = chars[utf8.char(c)] or "" end
    out[#out + 1] = { r = r, e = e, h = c >= 128 }
  end
  return out
end

-- 两串差几步（编辑距离，按字节；相邻两个对调算 1 步）：按读音比用，两边先 romanize
function CP.lev(a, b)
  local la, lb = #a, #b
  if la == 0 then return lb end
  if lb == 0 then return la end
  local d = {}
  for i = 0, la do d[i] = { [0] = i } end
  for j = 0, lb do d[0][j] = j end
  for i = 1, la do
    for j = 1, lb do
      local cost = a:sub(i, i) == b:sub(j, j) and 0 or 1
      d[i][j] = math.min(d[i - 1][j] + 1, d[i][j - 1] + 1, d[i - 1][j - 1] + cost)
      if i > 1 and j > 1 and a:sub(i, i) == b:sub(j - 1, j - 1) and a:sub(i - 1, i - 1) == b:sub(j, j) then
        d[i][j] = math.min(d[i][j], d[i - 2][j - 2] + 1)
      end
    end
  end
  return d[la][lb]
end

-- 读音差多少算像：允许差「读音长度 × ratio」步（四舍五入）
function CP.near(a, b, ratio)
  local ra, rb = CP.romanize(a), CP.romanize(b)
  if ra == "" or rb == "" then return false, math.huge end
  local d = CP.lev(ra, rb)
  return d <= math.floor(#rb * ratio + 0.5), d
end

return CP
