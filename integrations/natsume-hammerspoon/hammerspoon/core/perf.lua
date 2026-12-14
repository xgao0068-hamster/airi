-- 性能日志例行采集（#222）：日用时就攒下漫游、启动器的关键指标，真机验收能直接拿已有的基线对照，不用再占着日用 Hammerspoon 专门采 30 分钟。
--
-- 记什么：固定的几个类别（下面 HIST / COUNTS / PEAKS，名字写死在代码里），别的一律不收。
--   HIST   耗时（毫秒）：样本数、总和、最大值，和按 EDGES 分的计数桶（P50、P95 从桶算，几段合并时把桶加起来重算）
--   COUNTS 计数：有效轮数、前台查询次数、重复查询轮数、延期次数……
--   PEAKS  一段里的最大值：单轮最多查了几次
-- 每段（S.flush 到点，10 分钟；换场景时也收一段）在 ~/Library/Logs/zhimo-core/perf.jsonl 记一行 JSON：时间窗、运行提交、场景、
-- 桶的上沿和上面三样。整段都低于慢日志门槛也照记（core.slow.stats 只列最大值到 16 毫秒的类别），关键类别没样本也列出来（n = 0）。
-- 什么都没攒到的一段不写。写成功以后文件到了 maxBytes 才改名 .1（.1 → .2 …），最多留 keep 份。
-- 写失败（磁盘满等）：不清这一段、不轮转、返回失败原因，下次到点连同新样本一起写；前一行是半行就先补换行。
-- 每段带机器标识（电脑名的 8 位散列，不是明文），几台的记录拷到一起时分得清。
--
-- 去敏：只有类别名（白名单）、数字、场景（白名单）、提交短哈希。应用名、窗口标题、进程号、输入、台词都进不来：
-- 不认的类别、不是数字的值、不认的场景一律丢。
--
-- 开销：记一个样本是一次表查找加二分找桶（36 个上沿，6 次比较），不碰文件；写盘一段一行。提交只在载入时读一次 .git（纯读文件，不起进程）。
--
-- 控制台：
--   hs -c 'return require("core.perf").scene("暂停前台")'   换场景（日用 / 双屏 / 冷重载 / 暂停前台；先把这一段按旧场景写掉）。
--                                                          是临时的：重载后还在（「冷重载」才标得上），默认 2 小时后自己回日用；
--                                                          scene("双屏", 秒数) 指定多久。回日用：scene("日用")
--   hs -c 'return require("core.perf").flushNow()'          现在就把这一段写掉（跑汇总之前）
--   hs -c 'return hs.inspect(require("core.perf").status())'
-- 汇总：python3 -I core/perf_compare.py（用法见那个文件开头）。

local store = require("core.store")        -- 本机设置（hs.settings）统一经这里，见 core/store.lua
local P = {}

P.SCHEME = "ms-v1"
-- 桶的上沿（毫秒）：第 i 个桶装 (EDGES[i-1], EDGES[i]]，大于最后一个的进溢出桶（#EDGES + 1）。相邻约差 1.25–1.5 倍
P.EDGES = { 0.5, 1, 1.5, 2, 3, 4, 5, 6, 8, 10, 12, 15, 20, 25, 30, 40, 50, 60, 80, 100, 120, 150, 200, 250, 300, 400,
  500, 600, 800, 1000, 1500, 2000, 3000, 5000, 7500, 10000 }
P.HIST = {
  "roam.foreground-window",        -- roam.lua frontWin 里 S.time 计的那次（core/slow.lua 的 S.time 按名字转过来）
  "roam.window-enumeration",        -- 同上，allBlocks
  "roam.round",            -- 一轮 decide / rethink 合计
  "launcher.show",          -- M.show 真亮出来那次，从进 show 到 wv:show() 之后
  "launcher.main-thread-delay",    -- 启动器卡顿检测的 0.1 秒计时器每跳比 100 毫秒晚了多少（launcher.log 的 slow 就是它超过 300）
  "launcher.slow-callback",        -- launcher* 插件里 300 毫秒以上的单个回调（core.slow 那一行）
  "slowCallback",               -- 所有插件 300 毫秒以上的单个回调
}
P.COUNTS = {
  "roam.effective-rounds",          -- round() 跑完的轮数（tick 走到 decide / rethink）
  "roam.foreground-queries",        -- 这些轮里真去查前台窗口的次数
  "roam.enumeration-queries",        -- 这些轮里枚举窗口的次数
  "roam.repeated-foreground-rounds",      -- 一轮里前台窗口查了不止一次的轮数（#169 PR-2 之后应为 0）
  "roam.slow-rounds",            -- 一轮超过 300 毫秒的
  "roam.deferred",            -- 前台查询太慢、把前台应用延期的次数
  "launcher.stalls",          -- 主线程延迟超过启动器 slowMs（300）的次数
}
P.PEAKS = {
  "roam.foreground-queries-per-round",
  "roam.enumerations-per-round",
  "roam.queries-per-round",        -- 前台 + 枚举
}
P.SCENES = { "日用", "双屏", "冷重载", "暂停前台" }
P.sceneSec = 2 * 3600                     -- 临时场景默认多久后自己回日用（忘了改回去也不会把之后的日用都标错）
P.maxBytes, P.keep = 1024 * 1024, 4      -- 一份 1 MB（一段约 1.5 KB，10 分钟一段：一份四五天），留 4 份
P.file = nil                              -- 写哪里；nil = core.paths 的 logs/zhimo-core/perf.jsonl（测试改这个）

local function set(list) local s = {} for _, k in ipairs(list) do s[k] = true end return s end
P.isHist, P.isCount, P.isPeak, P.isScene = set(P.HIST), set(P.COUNTS), set(P.PEAKS), set(P.SCENES)

local SCENE_KEY, UNTIL_KEY = "zhimo.perf.scene", "zhimo.perf.sceneUntil"
local function wall() return hs.timer.secondsSinceEpoch() end
-- 醒着的秒数用单调时钟（mach_absolute_time，睡眠时不走）；时间窗 t1 - t0 是墙上时间，合盖睡过去的也算在里面
local function mono() return hs.timer.absoluteTime() / 1e9 end

-- ---------------------------------------------------------------- 桶和分位数
local E, NE = P.EDGES, #P.EDGES
function P.bucket(ms)
  if ms > E[NE] then return NE + 1 end
  local lo, hi = 1, NE
  while lo < hi do
    local mid = (lo + hi) // 2
    if ms <= E[mid] then hi = mid else lo = mid + 1 end
  end
  return lo
end

local function r1(x) local v = math.floor(x * 10 + 0.5) / 10; return math.tointeger(v) or v end

-- 最近秩：第 ⌈q·n⌉ 个样本落在哪个桶，取那个桶的上沿；不超过最大值。
-- 落在溢出桶（超过最后一个上沿）返回 nil, true：只知道「超过上限」，不拿最大值充数（PR #238 验收 3：会误报变慢）
function P.quantile(b, n, max, q)
  if n <= 0 then return nil end
  local rank, cum = math.max(1, math.ceil(q * n)), 0
  for i = 1, NE do
    cum = cum + (b[i] or 0)
    if cum >= rank then return math.min(E[i], max) end
  end
  return nil, true
end

-- ---------------------------------------------------------------- 这一段
local cur                                 -- { t0, hist = { 类别 = { n, sum, max, b } }, counts, peaks, any }
local boot = true                         -- 载入后的第一段
local sceneName, sceneUntil

local function newSeg() cur = { t0 = wall(), m0 = mono(), hist = {}, counts = {}, peaks = {}, any = false } end
newSeg()

function P.sample(cat, ms)
  if not P.isHist[cat] or type(ms) ~= "number" or ms ~= ms then return end
  local h = cur.hist[cat]
  if not h then h = { n = 0, sum = 0, max = 0, b = {} }; cur.hist[cat] = h end
  h.n = h.n + 1
  h.sum = h.sum + ms
  if ms > h.max then h.max = ms end
  local i = P.bucket(ms)
  h.b[i] = (h.b[i] or 0) + 1
  cur.any = true
end

function P.count(cat, k)
  if not P.isCount[cat] then return end
  if k == nil then k = 1 end
  if math.type(k) ~= "integer" then return end
  cur.counts[cat] = (cur.counts[cat] or 0) + k
  cur.any = true
end

function P.peak(cat, v)
  if not P.isPeak[cat] or type(v) ~= "number" or v ~= v then return end
  if v > (cur.peaks[cat] or 0) then cur.peaks[cat] = v end
  cur.any = true
end

-- ---------------------------------------------------------------- 运行提交：载入时读一次 .git（不起 git 进程，不在主线程上等）
local function readFile(p)
  local f = io.open(p, "r")
  if not f then return nil end
  local s = f:read("a"); f:close()
  return s
end
local function trim(s) return s and (s:gsub("^%s+", ""):gsub("%s+$", "")) end
local function short(h) if h and h:match("^[0-9a-f]+$") and #h >= 7 and #h <= 64 then return h:sub(1, 8) end end

-- repo：仓库根（里面有 .git 目录，或 git worktree 的 .git 文件）。返回 8 位短哈希，读不到 "unknown"
function P.readCommit(repo)
  local ok, r = pcall(function()
    local gitdir = repo .. "/.git"
    local link = readFile(gitdir)                  -- worktree：.git 是一行「gitdir: …」（读目录会拿到 nil 或空）
    local g = link and link:match("^gitdir:%s*(.-)%s*$")
    if g then gitdir = g:sub(1, 1) == "/" and g or (repo .. "/" .. g) end
    local common = gitdir
    local cd = trim(readFile(gitdir .. "/commondir"))
    if cd and cd ~= "" then common = cd:sub(1, 1) == "/" and cd or (gitdir .. "/" .. cd) end
    local head = trim(readFile(gitdir .. "/HEAD"))
    if not head then return nil end
    local ref = head:match("^ref:%s*(%S+)$")
    if not ref then return short(head) end
    if ref:find("%.%.") then return nil end
    local h = trim(readFile(gitdir .. "/" .. ref)) or trim(readFile(common .. "/" .. ref))
    if h then return short(h) end
    local packed = readFile(common .. "/packed-refs") or ""
    for line in packed:gmatch("[^\n]+") do
      local hash, name = line:match("^(%x+) (%S+)$")
      if name == ref then return short(hash) end
    end
  end)
  return ok and r or "unknown"
end

do
  local okP, paths = pcall(require, "core.paths")
  P.commit = okP and paths.repo and P.readCommit(paths.repo) or "unknown"
end

-- ---------------------------------------------------------------- 机器标识（PR #238 验收 2）：几台的记录拷到一起时，同一时间窗的段要分得清是哪台的。
-- 电脑名（hs.host.localizedName，系统设置里的名字）取 FNV-1a 32 位散列，记 8 位十六进制，不记明文；读不到写 unknown
function P.hash(s)
  local h = 2166136261
  for i = 1, #s do h = ((h ~ s:byte(i)) * 16777619) & 0xffffffff end
  return string.format("%08x", h)
end
do
  local okH, name = pcall(function() return hs.host.localizedName() end)
  P.host = okH and type(name) == "string" and name ~= "" and P.hash("zhimo-perf:" .. name) or "unknown"
end

-- ---------------------------------------------------------------- 场景（记在 hs.settings：重载后还在，「冷重载」才标得上）
local function setScene(name, untilT)
  sceneName, sceneUntil = name, untilT
  if name == "日用" then store.clear(SCENE_KEY); store.clear(UNTIL_KEY)
  else store.set(SCENE_KEY, name); store.set(UNTIL_KEY, untilT) end
end
-- 临时场景到点了：回日用
local function expire()
  if sceneName ~= "日用" and not (type(sceneUntil) == "number" and wall() < sceneUntil) then setScene("日用") end
end
do
  local s = store.get(SCENE_KEY)
  local u = store.get(UNTIL_KEY)
  sceneName, sceneUntil = P.isScene[s] and s or "日用", u
  expire()
end

-- ---------------------------------------------------------------- 写盘（按体积轮转）
local function target()
  if P.file then return P.file end
  local okP, paths = pcall(require, "core.paths")
  return (okP and paths.logs or (os.getenv("HOME") .. "/Library/Logs")) .. "/zhimo-core/perf.jsonl"
end

P.open = nil                              -- 测试换掉（假装磁盘满）；nil = io.open
local function open(p, mode) return (P.open or io.open)(p, mode) end

-- 文件多大、最后一个字节是不是换行（不是：上次写了半行）
local function tail(p)
  local f = open(p, "rb")
  if not f then return 0, true end
  local n = f:seek("end") or 0
  local nl = true
  if n > 0 then f:seek("set", n - 1); nl = f:read(1) == "\n" end
  f:close()
  return n, nl
end

-- 追加一行：成功返回 true；失败返回 nil, 原因（调用方留着这一段的样本，下次再写）。
-- 前一行是半行（上次写到一半磁盘满了）就先补个换行，半行自成一行（汇总脚本当坏行跳过），不连累这一行。
-- 写成功以后才看要不要轮转（先轮转再写失败的话，最旧的那份就白删了）；所以一份最多比 maxBytes 多一行
local function append(path, line)
  local dir = path:match("^(.*)/[^/]*$")
  if dir and hs.fs and hs.fs.mkdir then
    local acc = ""
    for part in dir:gmatch("[^/]+") do acc = acc .. "/" .. part; hs.fs.mkdir(acc) end
  end
  local _, nl = tail(path)
  local f, e = open(path, "a")
  if not f then return nil, tostring(e or "打不开") end
  local okW, ew = f:write(nl and line or ("\n" .. line))
  local okC, ec = f:close()
  if not okW then return nil, tostring(ew or "写不进去") end
  if not okC then return nil, tostring(ec or "关不上") end
  if tail(path) >= P.maxBytes then
    os.remove(path .. "." .. (P.keep - 1))
    for i = P.keep - 2, 1, -1 do os.rename(path .. "." .. i, path .. "." .. (i + 1)) end
    os.rename(path, path .. ".1")
  end
  return true
end

local function stamp(t) return os.date("%Y-%m-%d %H:%M:%S", math.floor(t)) end

-- 收这一段：攒到东西就写一行，写成功返回那段（表）并开新的一段；什么都没攒到返回 nil（也开新的一段）。
-- 写失败（磁盘满……）返回 nil, 原因：这一段的样本留着接着攒，下次到点连同新样本一起写（PR #238 验收 1）
function P.flush()
  local c, wasBoot = cur, boot
  local t1, m1 = wall(), mono()
  if not c.any then
    newSeg()
    boot = false                          -- 只有时间窗从载入开始的那段标 boot（那段没攒到东西就没有）
    expire()
    return nil
  end
  local seg = { v = 1, scheme = P.SCHEME, edges = P.EDGES, t0 = math.floor(c.t0), t1 = math.floor(t1),
    awake = math.max(0, math.floor(m1 - c.m0)), host = P.host,
    from = stamp(c.t0), to = stamp(t1), commit = P.commit, scene = sceneName, boot = wasBoot or nil,
    hist = {}, counts = {}, peaks = {} }
  for _, cat in ipairs(P.HIST) do
    local h = c.hist[cat]
    if h then
      local b, last = {}, 0
      for i = 1, NE + 1 do b[i] = h.b[i] or 0; if b[i] > 0 then last = i end end
      for i = last + 1, NE + 1 do b[i] = nil end            -- 末尾的 0 截掉（还是数组）
      local p50, o50 = P.quantile(h.b, h.n, h.max, 0.5)
      local p95, o95 = P.quantile(h.b, h.n, h.max, 0.95)
      seg.hist[cat] = { n = h.n, sum = r1(h.sum), max = r1(h.max), b = b,
        p50 = p50 and r1(p50), p95 = p95 and r1(p95), p50over = o50, p95over = o95 }   -- 溢出桶：只标超过上限
    else
      seg.hist[cat] = { n = 0, sum = 0, max = 0 }
    end
  end
  for _, cat in ipairs(P.COUNTS) do seg.counts[cat] = c.counts[cat] or 0 end
  for _, cat in ipairs(P.PEAKS) do seg.peaks[cat] = c.peaks[cat] or 0 end
  local okE, line = pcall(require("core.log").encode, seg)
  local okA, done, why = false, nil, nil
  if okE then okA, done, why = pcall(append, target(), line .. "\n") else why = tostring(line) end
  if not (okA and done) then
    P.lastError = tostring(why or done or "写盘失败")
    return nil, P.lastError
  end
  P.last, P.lastError = seg, nil
  newSeg()
  boot = false
  expire()                                -- 这一段按旧场景记完，再看临时场景到没到点
  return seg
end

-- 控制台用：现在就写掉这一段，返回一句话
function P.flushNow()
  local seg, err = P.flush()
  if err then return "写盘失败（样本留着，下次再写）：" .. err end
  return seg and string.format("写了一段：%s – %s，场景 %s，提交 %s", seg.from, seg.to, seg.scene, seg.commit) or "这一段还没攒到东西"
end

-- 不带参数：返回当前场景。带参数：换场景（只认 SCENES 里的；先把这一段按旧场景写掉），sec 秒后（默认 sceneSec）自己回日用。
-- 返回 true / false, 说明
function P.scene(name, sec)
  if name == nil then return sceneName end
  if not P.isScene[name] then return false, "场景只认：" .. table.concat(P.SCENES, " / ") end
  if sec ~= nil and (type(sec) ~= "number" or sec ~= sec or sec <= 0) then return false, "秒数要是正数" end
  if name ~= sceneName then
    local _, err = P.flush()
    if err then return false, "这一段写盘失败，场景没换（不然留着的样本会记到新场景下）：" .. err end
  end
  if name == "日用" then setScene("日用"); return true, "场景：日用" end
  setScene(name, wall() + (sec or P.sceneSec))
  return true, string.format("场景：%s（%d 分钟后回日用）", name, math.floor((sec or P.sceneSec) / 60 + 0.5))
end

function P.status()
  local o = { scene = sceneName, sceneUntil = sceneUntil and stamp(sceneUntil) or nil, commit = P.commit, host = P.host,
    lastError = P.lastError, since = stamp(cur.t0), file = target(), hist = {}, counts = cur.counts, peaks = cur.peaks }
  for cat, h in pairs(cur.hist) do
    local p95, over = P.quantile(h.b, h.n, h.max, 0.95)
    o.hist[cat] = { n = h.n, max = r1(h.max), p95 = over and ("超过上限 >" .. E[NE]) or r1(p95) }
  end
  return o
end

return P
