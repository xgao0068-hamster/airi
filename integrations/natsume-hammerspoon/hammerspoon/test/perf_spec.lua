-- core/perf.lua：性能日志例行采集（#222）。漫游、启动器的关键类别每段（跟 core.slow.stats 一样 10 分钟）记一行到
-- zhimo-core/perf.jsonl：样本数、P50、P95、最大值和计数桶，还有有效轮数、重复查询轮数、单轮最大查询次数这类计数；
-- 整段都低于慢日志门槛也照记。每段带时间窗、运行提交、场景。只记类别、数字和场景标识，按体积轮转。
-- 汇总脚本 core/perf_compare.py 读这些段、从桶重算合并后的分位数（这里有一条跨语言的用例直接跑它）。
local T = dofile((debug.getinfo(1, "S").source:match("^@(.*/)") or "./") .. "framework.lua")
local it, eq, same, ok = T.it, T.eq, T.same, T.ok

local okP, P = pcall(require, "core.perf")
if not okP then P = nil end
local S = require("core.slow")
local lines = {}
S.start(function(ev, f) lines[#lines + 1] = { ev = ev, f = f } end, { noPatch = true })

local function need() if not P then error("没有 core.perf") end return P end
local n = 0
-- 每条用例写自己的文件
local function fresh()
  need()
  P.flush()                                           -- 上一条留下的样本收掉
  n = n + 1
  P.file = T.tmp .. "/perf" .. n .. "/perf.jsonl"
  return P.file
end
local function fileLines(path)
  local o = {}
  local f = io.open(path, "r")
  if not f then return o end
  for l in f:lines() do o[#o + 1] = l end
  f:close()
  return o
end
local function q(s) return "'" .. tostring(s):gsub("'", "'\\''") .. "'" end

T.section("计数桶和分位数")

it("桶：每个桶装「大于上一个上沿、不超过这个上沿」的值，超过最后一个上沿进溢出桶", function()
  need()
  local E = P.EDGES
  ok(#E >= 20, "桶够细")
  for i = 2, #E do ok(E[i] > E[i - 1], "上沿递增") end
  eq(P.bucket(0), 1)
  eq(P.bucket(E[1]), 1, "正好等于上沿算这个桶")
  eq(P.bucket(E[1] + 0.001), 2)
  eq(P.bucket(E[#E]), #E)
  eq(P.bucket(E[#E] + 1), #E + 1, "溢出桶")
  eq(P.bucket(-3), 1, "负数（时钟回拨）算第一个桶")
end)

it("分位数从桶算（最近秩）：取那个桶的上沿，不超过最大值；落在溢出桶不给数，标「超过上限」（PR #238 验收 3）", function()
  fresh()
  for _ = 1, 20 do P.sample("roam.foreground-window", 2.6) end    -- 进 ≤3 的桶
  P.sample("roam.foreground-window", 7000)                         -- 进 ≤10000 的桶
  for _ = 1, 9 do P.sample("roam.window-enumeration", 45) end        -- ≤50
  P.sample("roam.window-enumeration", 20000)                        -- 溢出桶
  local seg = P.flush()
  ok(seg, "这一段写了")
  local h = seg.hist["roam.foreground-window"]
  eq(h.n, 21)
  eq(h.p50, 3, "第 11 个在 ≤3 的桶：取上沿 3")
  eq(h.p95, 3, "第 20 个也在 ≤3 的桶")
  eq(h.max, 7000)
  local b = seg.hist["roam.window-enumeration"]
  eq(b.n, 10)
  eq(b.p50, 50, "第 5 个在 ≤50 的桶：取上沿 50（最大值 20000 比它大）")
  eq(b.p95, nil, "第 10 个在溢出桶：不给具体数")
  eq(b.p95over, true, "标超过上限")
  eq(b.p50over, nil)
  -- 只有一个样本、上沿比它大：取最大值（不报一个比真实最大还大的数）
  fresh()
  P.sample("launcher.show", 41)
  local one = P.flush().hist["launcher.show"]
  eq(one.p50, 41); eq(one.p95, 41); eq(one.max, 41)
  -- 桶是满长的数组（只截掉末尾的 0），总数等于 n
  local sum = 0
  for _, c in ipairs(b.b) do sum = sum + c end
  eq(sum, 10)
end)

T.section("每段一行：低于门槛也照记")

it("整段都低于慢日志门槛：core.slow.stats 一行不记，性能段照样有前台窗口的样本数、P50、P95、最大值", function()
  local path = fresh()
  lines = {}
  for _ = 1, 10 do S.time("roam.foreground-window", function() T.fake.advance(2) end) end
  for _ = 1, 4 do S.time("roam.window-enumeration", function() T.fake.advance(5) end) end
  S.flush()
  for _, l in ipairs(lines) do ok(l.ev ~= "core.slow.stats", "都在 16 毫秒以下：core.slow.stats 不记") end
  local got = fileLines(path)
  eq(#got, 1, "性能段写了一行")
  local seg = P.last
  ok(seg, "P.last 是刚写的那段")
  eq(seg.hist["roam.foreground-window"].n, 10)
  eq(seg.hist["roam.foreground-window"].max, 2)
  eq(seg.hist["roam.window-enumeration"].n, 4)
  eq(seg.hist["roam.window-enumeration"].p95, 5)
  -- 关键类别这一段没样本也列出来（n = 0），计数都在（0）
  for _, c in ipairs(P.HIST) do ok(seg.hist[c], "关键类别都在：" .. c) end
  eq(seg.hist["launcher.show"].n, 0)
  for _, c in ipairs(P.COUNTS) do eq(seg.counts[c], 0, "计数都在：" .. c) end
  for _, c in ipairs(P.PEAKS) do eq(seg.peaks[c], 0, "峰值都在：" .. c) end
end)

it("这一段什么都没有：不写盘", function()
  local path = fresh()
  eq(P.flush(), nil)
  eq(#fileLines(path), 0)
end)

it("攒着写：记样本不碰文件，到点（S.flush）才写一行", function()
  local path = fresh()
  for i = 1, 1000 do P.sample("launcher.main-thread-delay", i % 7) end
  eq(io.open(path, "r"), nil, "还没写盘")
  S.flush()
  eq(#fileLines(path), 1)
end)

it("每段带时间窗、运行提交、场景、桶的上沿；载入后第一段标 boot", function()
  local path = fresh()
  local now = 1764460800
  local real = hs.timer.secondsSinceEpoch
  hs.timer.secondsSinceEpoch = function() return now end
  P.flush()                                          -- 时间窗从这里开始
  now = now + 600
  T.fake.advance(420 * 1000)                         -- 单调时钟只走了 420 秒（其余是睡眠）
  P.sample("roam.round", 12)
  local seg = P.flush()
  hs.timer.secondsSinceEpoch = real
  eq(seg.v, 1)
  eq(seg.t1 - seg.t0, 600, "时间窗 600 秒")
  eq(seg.awake, 420, "醒着的秒数按单调时钟（睡眠时不走）")
  eq(seg.from, os.date("%Y-%m-%d %H:%M:%S", 1764460800))
  eq(seg.to, os.date("%Y-%m-%d %H:%M:%S", 1764461400))
  ok(seg.commit == "unknown" or seg.commit:match("^[0-9a-f]+$"), "提交：" .. tostring(seg.commit))
  eq(seg.scene, "日用", "默认场景")
  eq(seg.scheme, P.SCHEME)
  same(seg.edges, P.EDGES)
  eq(seg.boot, nil, "不是载入后的第一段")
  ok(#fileLines(path) == 1)
end)

T.section("运行提交")

local function repo(files)
  n = n + 1
  local dir = T.tmp .. "/repo" .. n
  for name, text in pairs(files) do
    local p = dir .. "/" .. name
    os.execute("mkdir -p " .. q(p:match("^(.*)/")))
    T.write(p, text)
  end
  return dir
end

it("读 .git 拿短哈希：分离 HEAD、分支的散引用、packed-refs、git worktree（.git 是文件）；读不到写 unknown", function()
  need()
  local H = "11e17ba7c0ffee00112233445566778899aabbcc"
  eq(P.readCommit(repo({ [".git/HEAD"] = H .. "\n" })), "11e17ba7", "分离 HEAD")
  eq(P.readCommit(repo({ [".git/HEAD"] = "ref: refs/heads/dev\n", [".git/refs/heads/dev"] = H .. "\n" })), "11e17ba7", "散引用")
  eq(P.readCommit(repo({ [".git/HEAD"] = "ref: refs/heads/dev\n",
    [".git/packed-refs"] = "# pack-refs with: peeled fully-peeled sorted\n" .. ("a"):rep(40) .. " refs/heads/main\n" .. H .. " refs/heads/dev\n" })),
    "11e17ba7", "packed-refs")
  -- worktree：.git 是一行 gitdir:，HEAD 在那边，分支引用在 commondir 指的共同目录
  local main = repo({ [".git/refs/heads/claude/x"] = H .. "\n", [".git/worktrees/w/HEAD"] = "ref: refs/heads/claude/x\n",
    [".git/worktrees/w/commondir"] = "../..\n" })
  local wt = repo({ [".git"] = "gitdir: " .. main .. "/.git/worktrees/w\n" })
  eq(P.readCommit(wt), "11e17ba7", "worktree")
  eq(P.readCommit(T.tmp .. "/没有这个目录"), "unknown")
  eq(P.readCommit(repo({ [".git/HEAD"] = "ref: refs/heads/没有\n" })), "unknown", "分支引用找不到")
  eq(P.readCommit(repo({ [".git/HEAD"] = "随便什么 Safari\n" })), "unknown", "不像哈希的不写进去")
end)

T.section("场景")

it("场景只认 日用 / 双屏 / 冷重载 / 暂停前台；换场景先把这一段按旧场景写掉；记在 hs.settings（重载后还在）", function()
  local path = fresh()
  eq(P.scene(), "日用")
  P.sample("roam.foreground-window", 3)
  local okS = P.scene("暂停前台")
  ok(okS, "认得")
  eq(P.scene(), "暂停前台")
  local got = fileLines(path)
  eq(#got, 1, "换场景前那一段写掉了")
  ok(got[1]:find('"scene":"日用"', 1, true), "按旧场景记：" .. got[1])
  eq(hs.settings.get("zhimo.perf.scene"), "暂停前台", "记在 hs.settings")
  -- 重载：新载一份模块，从 hs.settings 读回来
  local saved = package.loaded["core.perf"]
  package.loaded["core.perf"] = nil
  local P2 = require("core.perf")
  package.loaded["core.perf"] = saved
  eq(P2.scene(), "暂停前台", "重载后还是这个场景")
  -- 不认的一律不收，场景不变
  local bad, why = P.scene("张三的工作 Safari")
  eq(bad, false)
  ok(type(why) == "string")
  eq(P.scene(), "暂停前台")
  eq(P.scene(123), false)
  -- hs.settings 里被写坏了：当日用
  hs.settings.set("zhimo.perf.scene", "乱写的")
  package.loaded["core.perf"] = nil
  local P3 = require("core.perf")
  package.loaded["core.perf"] = saved
  eq(P3.scene(), "日用")
  P.scene("日用")
  eq(hs.settings.get("zhimo.perf.scene"), nil, "回到日用就清掉")
end)

it("临时场景到点自己回日用：那一段照旧按旧场景记完，之后的是日用；重载时已经过点的也回日用", function()
  local path = fresh()
  local now = 1764460800
  local real = hs.timer.secondsSinceEpoch
  hs.timer.secondsSinceEpoch = function() return now end
  ok(P.scene("双屏", 60))
  ok(hs.settings.get("zhimo.perf.sceneUntil"), "到点时间也记着")
  P.sample("roam.round", 3)
  now = now + 30
  P.flush()
  eq(P.scene(), "双屏", "没到点")
  P.sample("roam.round", 3)
  now = now + 40
  local seg = P.flush()
  eq(seg.scene, "双屏", "跨过点的那段按旧场景记")
  eq(P.scene(), "日用", "到点回日用")
  eq(hs.settings.get("zhimo.perf.scene"), nil)
  P.sample("roam.round", 3)
  eq(P.flush().scene, "日用")
  -- 不给秒数：默认 sceneSec
  ok(P.scene("暂停前台"))
  eq(hs.settings.get("zhimo.perf.sceneUntil"), now + P.sceneSec)
  eq(P.scene("双屏", -1), false, "秒数不对不收")
  -- 存着的场景已经过点：重载后是日用
  now = now + P.sceneSec + 1
  local saved = package.loaded["core.perf"]
  package.loaded["core.perf"] = nil
  local P2 = require("core.perf")
  package.loaded["core.perf"] = saved
  eq(P2.scene(), "日用", "重载时过点了")
  hs.timer.secondsSinceEpoch = real
  P.scene("日用")
  ok(#fileLines(path) >= 3)
end)

T.section("去敏")

-- 允许出现在文件里的字符串：字段名、场景、类别名、桶方案、日期、十六进制提交、unknown
local function allowed()
  local a = {}
  for _, k in ipairs({ "v", "scheme", "edges", "from", "to", "t0", "t1", "awake", "commit", "scene", "boot", "hist", "counts", "peaks",
    "n", "sum", "max", "p50", "p95", "p50over", "p95over", "b", "host", "unknown" }) do a[k] = true end
  for _, l in ipairs({ P.SCENES, P.HIST, P.COUNTS, P.PEAKS }) do for _, k in ipairs(l) do a[k] = true end end
  a[P.SCHEME] = true
  return a
end
local function strangers(text)
  local a, bad = allowed(), {}
  local rest = text:gsub('"([^"]*)"', function(s)
    if a[s] or s:match("^%d%d%d%d%-%d%d%-%d%d %d%d:%d%d:%d%d$") or s:match("^[0-9a-f]+$") then return "" end
    bad[#bad + 1] = s
    return ""
  end)
  rest = rest:gsub("true", ""):gsub("false", ""):gsub("null", "")
  if not rest:match("^[%d%.%-%s%[%]{}:,e+]*$") then bad[#bad + 1] = "（引号外）" .. rest end
  return bad
end

it("应用名、窗口标题、进程号、输入、台词进不来：不认的类别、计数、场景一律丢；文件里只有允许的字段名、类别和数字", function()
  local path = fresh()
  -- 各个入口都塞一遍
  P.sample("Safari 我的简历.pdf", 9)
  P.sample("roam.foreground-window", "123")                       -- 数字以外的不收
  P.count("pid 4321", 1)
  P.count("roam.effective-rounds", "微信")
  P.peak("夏目说：你好", 3)
  P.scene("工作 - 微信")
  S.time("微信 聊天窗口", function() T.fake.advance(2) end)     -- 不在名单里的 S.time 类别不进性能段
  S.report("task Safari", "task Safari", "launcher.lua:1", 400)   -- 慢回调只记毫秒
  S.time("roam.foreground-window", function() T.fake.advance(3); return { title = "我的简历.pdf", pid = 4321 } end)
  P.sample("roam.window-enumeration", 4)
  P.count("roam.effective-rounds", 2)
  P.peak("roam.queries-per-round", 2)
  P.flush()
  local text = table.concat(fileLines(path), "\n")
  ok(#text > 0, "写了")
  local bad = strangers(text)
  eq(#bad, 0, "不该出现的：" .. table.concat(bad, " | "))
  for _, s in ipairs({ "Safari", "简历", "4321", "微信", "你好", "pid" }) do
    ok(not text:find(s, 1, true), "文件里没有 " .. s)
  end
  local seg = P.last
  eq(seg.hist["roam.foreground-window"].n, 1, "字符串样本不收")
  eq(seg.counts["roam.effective-rounds"], 2)
  eq(seg.hist["slowCallback"].n, 1, "慢回调记了毫秒")
end)

it("慢回调：所有 300 毫秒以上的单次进「慢回调」，启动器那几个插件的另进「启动器 慢回调」", function()
  fresh()
  local slow = S.decorate(function() T.fake.advance(450) end, "launcher-browser", "timer", "x.lua:1")
  slow()
  S.decorate(function() T.fake.advance(320) end, "natsume", "timer", "y.lua:1")()
  S.decorate(function() T.fake.advance(20) end, "launcher", "timer", "z.lua:1")()   -- 快的不算慢回调
  S.ipc({ adv = function() T.fake.advance(900) end }, "adv()")                     -- hs -c 敲的慢命令不算
  local seg = P.flush()
  eq(seg.hist["slowCallback"].n, 2)
  eq(seg.hist["slowCallback"].max, 450)
  eq(seg.hist["launcher.slow-callback"].n, 1)
  eq(seg.hist["launcher.slow-callback"].max, 450)
end)

T.section("轮转")

it("按体积轮转：写成功后到了上限改名 .1、.2、.3，最多留 4 份，每份最多比上限多一行", function()
  local path = fresh()
  local oldMax = P.maxBytes
  P.maxBytes = 3000
  for i = 1, 40 do P.sample("roam.round", i); P.flush() end
  P.sample("roam.round", 41); P.flush()                 -- 刚轮转过的话 perf.jsonl 不在，再写一段
  P.maxBytes = oldMax
  local one = #fileLines(path)[1]
  for _, suf in ipairs({ ".1", ".2", ".3" }) do
    local f = io.open(path .. suf, "r")
    ok(f, "有 " .. suf)
    local size = f:seek("end"); f:close()
    ok(size >= 3000 and size < 3000 + one + 1, suf .. " 到了上限才轮转、最多多一行：" .. size)
  end
  eq(io.open(path .. ".4", "r"), nil, "不留第 5 份")
  local got = fileLines(path)
  ok(#got >= 1 and got[#got]:find('"max":41', 1, true), "最新的在当前文件末尾")
  ok(T.read(path):sub(-1) == "\n", "整行结尾")
end)

T.section("汇总脚本（跨语言：Lua 写的段交给 core/perf_compare.py）")

local SCRIPT = T.root .. "/core/perf_compare.py"

it("两段合并：P95 从桶重算（不是两段 P95 取最大或平均）；样本少的标「样本不足以判定」；输出里没有路径", function()
  local path = fresh()
  for _ = 1, 90 do P.sample("roam.foreground-window", 2) end
  for _ = 1, 10 do P.sample("roam.foreground-window", 40) end
  local s1 = P.flush()
  eq(s1.hist["roam.foreground-window"].p95, 40)
  for _ = 1, 100 do P.sample("roam.foreground-window", 2) end
  P.sample("launcher.show", 30)
  local s2 = P.flush()
  eq(s2.hist["roam.foreground-window"].p95, 2)
  local dir = path:match("^(.*)/")
  local h = io.popen("python3 -I " .. q(SCRIPT) .. " --json " .. q(dir) .. " 2>&1")
  local out = h:read("a"); h:close()
  local p95 = out:match('"roam.foreground-window"%s*:%s*{[^}]-"p95"%s*:%s*([%d%.]+)')
  eq(tonumber(p95), 2, "合并 200 个样本：第 190 个在 ≤2 的桶（两段 P95 是 40 和 2）\n" .. out)
  ok(out:find('"n"%s*:%s*200'), "合并后 200 个样本")
  ok(out:find("样本不足以判定", 1, true), "启动器呼出只有 1 个样本")
  ok(not out:find(T.tmp, 1, true), "不回显路径")
  local h2 = io.popen("python3 -I " .. q(SCRIPT) .. " " .. q(dir) .. " 2>&1; echo 退出码=$?")
  local md = h2:read("a"); h2:close()
  ok(md:find("退出码=0", 1, true), md)
  ok(md:find("roam.foreground-window", 1, true), md)
  ok(not md:find(T.tmp, 1, true), "Markdown 也不回显路径")
end)

T.section("写盘失败、机器标识（PR #238 验收 1、2）")

it("写失败（磁盘满，写了半行）：报失败、不清桶、不先轮转删旧档；下次写成功时先补换行，半行不连累这一段", function()
  local path = fresh()
  local dir = path:match("^(.*)/")
  os.execute("mkdir -p " .. q(dir))
  local oldMax = P.maxBytes
  P.maxBytes = 2000
  T.write(path, ("x"):rep(1990) .. "\n")                -- 快满了：这一段写进去就要轮转
  for _, suf in ipairs({ ".1", ".2", ".3" }) do T.write(path .. suf, "旧" .. suf .. "\n") end
  for _ = 1, 5 do P.sample("roam.foreground-window", 2) end
  -- 磁盘满：追加时只写进去半行就报错
  P.open = function(p, mode)
    local f, e = io.open(p, mode)
    if not f or mode ~= "a" then return f, e end
    return { write = function(_, s) f:write(s:sub(1, #s // 2)); return nil, "No space left on device" end,
      close = function() f:close(); return true end }
  end
  local seg, err = P.flush()
  eq(seg, nil, "写失败不算写了")
  ok(type(err) == "string" and err:find("No space", 1, true), "报失败原因：" .. tostring(err))
  local msg = P.flushNow()
  ok(msg:find("失败", 1, true), "flushNow 也说失败：" .. msg)
  eq(T.read(path .. ".3"), "旧.3\n", "最旧的 .3 没被删")
  eq(T.read(path .. ".1"), "旧.1\n", "没轮转")
  P.open = nil
  for _ = 1, 3 do P.sample("roam.foreground-window", 2) end
  local ok2 = P.flush()
  ok(ok2, "磁盘好了：写成功")
  eq(ok2.hist["roam.foreground-window"].n, 8, "失败那次的 5 个样本留着，跟这次的 3 个一起写")
  P.maxBytes = oldMax
  -- 汇总脚本读得到这一段（半行自成一行被当坏行跳过，不连累它）
  local h = io.popen("python3 -I " .. q(T.root .. "/core/perf_compare.py") .. " --json " .. q(dir) .. " 2>&1")
  local out = h:read("a"); h:close()
  ok(out:find('"n"%s*:%s*8'), "这一段读出来了：\n" .. out)
end)

it("每段带机器标识：电脑名的短散列（8 位十六进制），不带明文；读不到写 unknown；载入后第一段标 boot", function()
  need()
  local saved, savedHost = package.loaded["core.perf"], hs.host
  hs.host = setmetatable({ localizedName = function() return "张三的 MacBook Pro" end }, { __index = savedHost })
  package.loaded["core.perf"] = nil
  local P2 = require("core.perf")
  package.loaded["core.perf"] = saved
  n = n + 1
  P2.file = T.tmp .. "/perf" .. n .. "/perf.jsonl"
  P2.sample("roam.round", 3)
  local s1 = P2.flush()
  ok(type(s1.host) == "string" and s1.host:match("^[0-9a-f]+$") and #s1.host == 8, "8 位十六进制：" .. tostring(s1.host))
  eq(s1.boot, true, "载入后第一段")
  P2.sample("roam.round", 3)
  eq(P2.flush().boot, nil)
  local text = T.read(P2.file)
  ok(text and #text > 0, "读到了文件")
  ok(not text:find("张三", 1, true) and not text:find("MacBook", 1, true), "不带明文电脑名")
  -- 另一台：散列不同
  hs.host = setmetatable({ localizedName = function() return "李四的 Mac Studio" end }, { __index = savedHost })
  package.loaded["core.perf"] = nil
  local P3 = require("core.perf")
  ok(P3.host ~= P2.host, "两台不一样")
  -- 读不到
  hs.host = setmetatable({ localizedName = function() error("没有") end }, { __index = savedHost })
  package.loaded["core.perf"] = nil
  eq(require("core.perf").host, "unknown")
  package.loaded["core.perf"] = saved
  hs.host = savedHost
end)

T.done()
