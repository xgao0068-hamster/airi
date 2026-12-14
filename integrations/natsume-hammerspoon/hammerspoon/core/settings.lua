-- 统一设置（插件化重构 R12，接替 natsume/settings.lua）：可调项集中在 settings.json。#145 起放在共享偏好目录 ~/.local/state/纸墨/偏好（GitHub 的 prefs 分支），
-- 没迁移的机器还用 hammerspoon/settings.json（见 core/paths.lua 的 P.pref）。
-- 文件里只写和默认不一样的项；没写的用各插件代码里的默认值（声明时从插件的 config 读出来，不另抄一份）。
-- 设置面板改了马上生效；手改 settings.json 存盘也生效（文件监视）。键名照旧（"roam.toEvent" 这类），不随搬家改。
-- 每台 Mac 自己记的（夏目大小、位置、出声、藏起来）不在这里，在 hs.settings。
--
-- 插件在 start 里经 ctx.settings(项, config 表, 排位) 声明自己的可调项（core 登记，插件 stop 时撤掉）：
--   项：{ { key = "roam.mouse", path = { "mouse" }, kind = "bool" }, … }   path 是 config 里的位置，没写就是 key 最后一段
--   kind：num / int（min、max、unit）、bool、enum（values）、text（可以空着）、str（不能空着）、map（名字 → 一串字，空的那条去掉）
--   排位：写 settings.json 时按它排（同一插件里按声明的顺序），文件的样子不随插件起的先后变
-- 值变了（面板改、手改文件、声明时叠上去）在总线上发 settings.changed(键, 值)；整份重读时键是 nil。

local store = require("core.store")        -- 本机设置（hs.settings）统一经这里，见 core/store.lua
local paths = require("core.paths")
local atomicfile = require("core.atomicfile")
local U = require("core.util")

local S = {}
S.path = paths.settings

local items = {}      -- 键 → { owner, cfg, path, kind, min, max, values, unit, rank, n }
local defaults = {}   -- 键 → 声明时 config 里的原值
local saved = {}      -- 键 → settings.json 里合法的值（只有和默认不同的才在文件里）
local raw = {}        -- settings.json 读出来的全部（还没人声明的键也留着，写回时不丢）
local watcher, emit, diskText
local seq = 0

local function slot(it)
  local c = it.cfg
  for i = 1, #it.path - 1 do c = type(c) == "table" and c[it.path[i]] or nil end
  return c, it.path[#it.path]
end

function S.get(key)
  local it = items[key]
  if not it then return nil end
  local c, k = slot(it)
  if type(c) ~= "table" then return nil end
  return c[k]                                -- 不能写 a and b or nil：值是 false 时会变成 nil
end

local function apply(key, v)
  local c, k = slot(items[key])
  if type(c) == "table" then c[k] = v end
end

local function changed(key, v) if emit then emit("settings.changed", key, v) end end

-- 校验：返回 值 或 nil, 原因
function S.check(key, v)
  local it = items[key]
  if not it then return nil, "没有这一项" end
  if it.kind == "num" or it.kind == "int" then
    v = tonumber(v)
    if not v then return nil, "要填数字。" end
    if it.kind == "int" then v = math.floor(v + 0.5) end
    if v < it.min or v > it.max then
      return nil, string.format("要在 %s 到 %s %s之间。", tostring(it.min), tostring(it.max), it.unit or "")
    end
    return v
  elseif it.kind == "bool" then
    return v == true or v == "true" or v == "on"
  elseif it.kind == "text" then                  -- 可以空着
    return (tostring(v or ""):gsub("^%s+", ""):gsub("%s+$", ""))
  elseif it.kind == "map" then
    if type(v) ~= "table" then return nil, "要是「名字 → 内容」的一张表。" end
    local out = {}
    for k, x in pairs(v) do
      local name = tostring(k):gsub("^%s+", ""):gsub("%s+$", "")
      local text = tostring(x or ""):gsub("^%s+", ""):gsub("%s+$", "")
      if name ~= "" and text ~= "" then out[name] = text end
    end
    return out
  elseif it.kind == "enum" then
    for _, x in ipairs(it.values) do if x == v then return v end end
    return nil, "只能选 " .. table.concat(it.values, " / ")
  else
    v = tostring(v or ""):gsub("^%s+", ""):gsub("%s+$", "")
    if v == "" then return nil, "不能空着。" end
    return v
  end
end

-- 和默认一样吗（map 是表，要逐条比）
local function same(a, b)
  if type(a) ~= "table" or type(b) ~= "table" then return a == b end
  for k, x in pairs(a) do if not same(b[k], x) then return false end end
  for k in pairs(b) do if a[k] == nil then return false end end
  return true
end

local function enc(v) return (hs.json.encode({ v }):sub(2, -2):gsub("\\/", "/")) end

-- 写回：「说明」第一行；声明过的键按 排位、声明顺序；没人声明的键（别的 Mac 上才有的插件）排最后、照原样留着
local function write(candidate)
  local keys, rest = {}, {}
  for key in pairs(candidate) do
    if key ~= "description" then
      if items[key] then keys[#keys + 1] = key else rest[#rest + 1] = key end
    end
  end
  table.sort(keys, function(a, b)
    local x, y = items[a], items[b]
    if x.rank ~= y.rank then return x.rank < y.rank end
    return x.n < y.n
  end)
  table.sort(rest)
  for _, k in ipairs(rest) do keys[#keys + 1] = k end
  local lines = { "{", '  "description": ' .. enc(candidate.description or "夏目设置。只写和默认不一样的项，删掉一行就回到默认。设置面板（启动器「夏目设置」）改了会写这里，手改存盘也生效。") }
  for _, key in ipairs(keys) do
    lines[#lines] = lines[#lines] .. ","
    lines[#lines + 1] = "  " .. enc(key) .. ": " .. enc(candidate[key])
  end
  lines[#lines + 1] = "}"
  local text = table.concat(lines, "\n") .. "\n"
  local ok, why = atomicfile.write(S.path, text)
  if not ok then return nil, "保存设置失败：" .. tostring(why) end
  diskText = text
  return true
end

local function readFile()
  local f, err, code = io.open(paths.prefRead(S.path), "rb")
  if not f then
    if code == 2 then return {}, false end
    hs.printf("core: 读不了 settings.json：%s", tostring(err))
    return nil
  end
  local text = f:read("a"); f:close()
  local ok, d = pcall(hs.json.decode, text)
  if ok and type(d) == "table" and text:match("^%s*{") then
    if d.description == nil then d.description = d["说明"] end -- rename:keep-legacy
    d["说明"] = nil -- rename:keep-legacy
    return d, text
  end
  hs.printf("core: settings.json 格式不对，保留现有设置")
end

-- 一项按文件里的值叠上去（不合法、没写的回到默认）。不能写 a and b or c：值是 false 时会掉到默认
local function settle(key)
  local v = raw[key]
  local good = nil
  if v ~= nil then good = S.check(key, v) end
  saved[key] = good
  if good ~= nil then apply(key, good) else apply(key, defaults[key]) end
end

-- 声明（插件 start 里经 ctx.settings 调）。返回撤销的函数
function S.declare(owner, list, cfg, rank)
  assert(type(list) == "table" and type(cfg) == "table", "settings(项, config 表)")
  local mine = {}
  for _, d in ipairs(list) do
    seq = seq + 1
    local it = {}
    for k, v in pairs(d) do it[k] = v end
    it.owner, it.cfg, it.rank, it.n = owner, cfg, rank or 100, seq
    it.path = it.path or { d.key:match("[^.]+$") }
    items[d.key] = it
    mine[#mine + 1] = d.key
    defaults[d.key] = S.get(d.key)
    settle(d.key)
    if saved[d.key] ~= nil then changed(d.key, saved[d.key]) end
  end
  return function() S.withdraw(owner) end
end

function S.withdraw(owner)
  for key, it in pairs(items) do
    if it.owner == owner then items[key], defaults[key], saved[key] = nil, nil, nil end
  end
end

-- 读 settings.json，叠到各插件 config 上；文件里没有的项回到默认
function S.load(skipUnchanged)
  local nextRaw, text = readFile()
  if not nextRaw or (skipUnchanged and text == diskText) then return end
  raw, diskText = nextRaw, text
  for key in pairs(items) do settle(key) end
  changed(nil)
end

-- 面板打开时留一份基线。文件监视器重读后，已经开始编辑的项仍和打开时比。
function S.snapshot() return U.copy(raw) end

-- 未决草稿按设置文件隔离。把路径转义为 ASCII，旧键留给回滚。
local conflictPrefix = "zhimo.settings.conflicts."
local function conflictStore()
  return conflictPrefix .. S.path:gsub("[^A-Za-z0-9_.-]", function(c) return string.format("%%%02X", c:byte()) end)
end
local function oldConflicts()
  local oldPath = S.path:gsub("/settings%.json$", "/设置.json") -- rename:keep-legacy
  return store.get(conflictPrefix .. oldPath)
end
function S.conflicts()
  local key = conflictStore()
  local savedConflicts = store.get(key)
  if savedConflicts ~= nil then return savedConflicts end
  local old = oldConflicts()
  if old ~= nil then store.set(key, old) end
  return old or {}
end

local function openLock()
  -- 和 update.sh 共用 fcntl 整文件锁，锁文件独立于会被 rename 的 settings.json。
  local path = paths.settingsLock
  local f, err, code = io.open(path, "a")
  if not f and code == 2 then
    U.mkdirs(path:match("^(.*)/"))
    f, err = io.open(path, "a")
  end
  if not f then return nil, "保存设置失败：" .. tostring(err) end
  if hs.fs.lock(f, "w") then return f end
  f:close()
  return nil, "设置正在写入，请稍后再保存。"
end

-- 文件中缺少一项和显式写出它的默认值，运行时含义相同。
local function override(key, value)
  if not same(value, defaults[key]) then return value end
end

local function edit(key, v, baseline, choice, id)
  local external, wrote, conflict, good
  do
    local lock <close>, why = openLock()
    if not lock then return nil, why end
    local pending = S.conflicts()
    local prior = pending[key]
    local expected = (baseline or raw)[key]
    if choice then
      if not prior or prior.id ~= id then return nil, "冲突内容已更新，请重新选择。" end
      v, expected = prior.mine, prior.disk
    end
    if choice == "disk" then
      good = v  -- 即使声明这项的插件已停用，仍可丢弃本机草稿、保留磁盘原文。
    else
      good, why = S.check(key, v)
      if good == nil then return nil, why end
    end
    local disk, text = readFile()
    if not disk then return nil, "读不了最新的 settings.json，请检查文件后再保存。" end
    external = text ~= diskText

    local desired = override(key, good)
    local current = override(key, disk[key])
    local diskChanged = not same(current, override(key, expected))
    local matchesDisk = same(current, desired)
    -- 面板只送用户操作的键。即使选回打开时的值，也不能默默丢掉这次选择。
    if not matchesDisk and (diskChanged or (prior and not choice)) then
      conflict = true
      pending[key] = { id = hs.host.uuid(), mine = good, disk = disk[key] }
      store.set(conflictStore(), pending)
    elseif choice ~= "disk" then
      disk[key] = desired
      local ok
      ok, why = write(disk)
      if not ok then return nil, why end
      wrote = true
    end
    if not conflict and prior then
      pending[key] = nil
      if next(pending) or oldConflicts() then store.set(conflictStore(), pending) else store.clear(conflictStore()) end
    end
    if not wrote then diskText = text end
    raw = disk
    if external then
      for k in pairs(items) do settle(k) end
    elseif items[key] then
      settle(key)
    end
    if baseline and not conflict then baseline[key] = raw[key] end
  end
  -- 监听者可能再次调用 set（如桌面档位），通知前先释放锁。
  if external or conflict then changed(nil) end
  if conflict then return nil, "同一项设置有两个值，请选择保留哪一个。" end
  if wrote then changed(key, good); return good end
  return true
end

function S.set(key, v, baseline)
  return edit(key, v, baseline)
end

function S.resolve(key, id, choice, baseline)
  if choice ~= "disk" and choice ~= "mine" then return nil, "请选择要保留的值。" end
  return edit(key, nil, baseline, choice, id)
end

-- 声明过的项（面板、测试用）：键 → { owner, kind, min, max, values, unit, label, help, group, labels, rank, n }
-- label / help / group / labels 是给面板看的（11-07）：声明时写了 label，设置面板「更多」那页自动画出来，不用改面板；
-- labels = 选项的中文名（{ high = "灵敏", … }），group = 「更多」里的小标题（不写按插件名）
function S.items()
  local out = {}
  for key, it in pairs(items) do
    out[key] = { owner = it.owner, kind = it.kind, min = it.min, max = it.max, values = it.values, unit = it.unit,
      label = it.label, help = it.help, group = it.group, labels = it.labels, rank = it.rank, n = it.n,
      page = it.page, dim = it.dim, placeholder = it.placeholder, long = it.long }
  end
  return out
end
function S.defaults() return defaults end

-- core.boot 调：先读一遍文件（插件声明时就能叠上），再开文件监视。emitFn 是总线的 emit
function S.start(emitFn)
  emit = emitFn
  items, defaults, saved, seq = {}, {}, {}, 0
  raw, diskText = readFile()
  raw = raw or {}
  if watcher then watcher:stop() end
  watcher = hs.pathwatcher.new(S.path:match("^(.*)/"), function(pathsChanged)
    for _, path in ipairs(pathsChanged) do if path == S.path then return S.load(true) end end
  end):start()
  return S
end

function S.stop()
  if watcher then watcher:stop(); watcher = nil end
  emit = nil
end

return S
