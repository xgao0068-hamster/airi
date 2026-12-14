-- 启动器 · 搜文件的 Lua 那一块（#235）：mdfind 怎么起、什么时候掐、结果回来时主线程做多少事。
-- 启动器（L）是假的，记下送了什么；hs.fs.attributes 在这里换成按表查（假 hs 的那个每个路径起一次 shell，也没有 modification），
-- 想模拟「一次 stat 要 0.1 ms」时让它顺手把假时钟往前拨。不改 fake_hs.lua。
local T = dofile((debug.getinfo(1, "S").source:match("^@(.*/)") or "./") .. "../../test/framework.lua")
local it, eq, ok, same = T.it, T.eq, T.ok, T.same

local HOME = os.getenv("HOME")
local plugin = require("plugins.launcher-files.init")

-- ---------------------------------------------------------------- 假文件系统
local FS, statCost, stats = {}, 0, 0
local realAttributes = hs.fs.attributes
local function fakeAttributes(p, what)
  stats = stats + 1
  if statCost > 0 then T.fake.advance(statCost) end
  local e = FS[p]
  if not e then return nil end
  if what == "mode" then return e.mode end
  return { mode = e.mode, modification = e.t }
end

local function setup(o)
  o = o or {}
  plugin.stop()                         -- 上一个用例没跑完的 mdfind、没处理完的结果收掉（模块里的状态跨用例留着）
  hs.fs.attributes = fakeAttributes
  FS, statCost, stats = {}, 0, 0
  local L = { sent = {}, events = {}, visible = true }
  local part
  function L.register(p) part = p; return function() end end
  function L.arr(t) return #t > 0 and t or {} end
  function L.js(fn, arg) L.sent[#L.sent + 1] = { fn = fn, arg = arg } end
  function L.event(name, f) L.events[#L.events + 1] = { name = name, f = f } end
  local ctx = {
    here = "./",
    use = function() return setmetatable({ visible = function() return L.visible end }, { __index = L }) end,
    after = function(sec, fn) return hs.timer.doAfter(sec, fn) end,
    keep = function(x) return x end,
    drop = function() end,
  }
  plugin.start(ctx)
  local function send(msg) msg.type = msg.type or "files"; part.messages[msg.type](msg) end
  return L, send
end

-- 到点的计时器一直跑到没有为止（新代码把一大批结果分几拍处理；旧代码一拍做完，两边都能用）
local function settle()
  for _ = 1, 200 do T.fake.fire() end
end

-- mdfind 的任务：直接起的，或者经 /bin/sh -c 起、脚本里 exec mdfind 的（#264）
local function mdfinds()
  local out = {}
  for _, t in ipairs(T.fake.tasks) do
    if t.path == "/usr/bin/mdfind" or (t.path == "/bin/sh" and type(t.args) == "table" and tostring(t.args[2]):find("/usr/bin/mdfind", 1, true)) then
      out[#out + 1] = t
    end
  end
  return out
end

-- ---------------------------------------------------------------- 真 hs.task 的管道（#264）
-- 真 hs.task 没给流式回调时，进程跑着的时候没人读它的标准输出：只有进程退出后，terminationHandler 里才 readDataToEndOfFile
-- （Hammerspoon extensions/task/libtask.m；readInBackgroundAndNotify 只在给了流式回调时才开）。管道只装得下约 64 KB，
-- mdfind 写满就卡在 write 上、一直不退出，结束回调永远不来。假 hs 的任务不管这些，这里照真的补上：
--   finish(t, 输出[, 退出码]) 让 mdfind「跑完」，返回结束回调来没来。
--   直接起的 /usr/bin/mdfind：输出走管道，超过 PIPE 字节又没给流式回调就卡住（不调回调），否则输出交给结束回调。
--   经 /bin/sh -c 起的：真用 sh 跑那段脚本（参数原样当位置参数），只把 /usr/bin/mdfind 换成假的——记下自己收到的参数、
--   吐出给它的输出；sh 自己的标准输出照上面一样算管道。
local PIPE = 65536
local FAKE_MD, OUT_FIX, ARGV = T.tmp .. "/mdfind", T.tmp .. "/mdfind.out", T.tmp .. "/mdfind.argv"
do
  local f = assert(io.open(FAKE_MD, "w"))
  f:write("#!/bin/sh\n: > '" .. ARGV .. "'\nfor a in \"$@\"; do printf '%s\\0' \"$a\" >> '" .. ARGV .. "'; done\ncat '" .. OUT_FIX .. "'\n")
  f:close()
  os.execute("chmod +x '" .. FAKE_MD .. "'")
end
local function shq(s) return "'" .. (tostring(s):gsub("'", "'\\''")) .. "'" end
local function readAll(p) local f = io.open(p, "rb"); if not f then return nil end; local s = f:read("a"); f:close(); return s end

local function finish(t, out, code)
  local stdout = out
  if t.path == "/bin/sh" then
    eq(t.args[1], "-c", "经 sh 起只用 -c")
    local f = assert(io.open(OUT_FIX, "wb")); f:write(out); f:close()
    os.remove(ARGV)
    local script = t.args[2]:gsub("/usr/bin/mdfind", function() return FAKE_MD end)
    local cmd = "/bin/sh -c " .. shq(script)
    for i = 3, #t.args do cmd = cmd .. " " .. shq(t.args[i]) end
    local p = io.popen(cmd .. " 2>/dev/null")
    stdout = p:read("a")
    local _, _, rc = p:close()
    code = code or rc
    local argv = {}
    for a in (readAll(ARGV) or ""):gmatch("([^%z]*)%z") do argv[#argv + 1] = a end
    t.argv = argv
  else
    t.argv = t.args
  end
  if not t.stream and #stdout > PIPE then t.blocked = true; return false end   -- 卡在 write 上，不退出
  t.running = false
  if t.stream and #stdout > 0 then t.stream(t, stdout, ""); stdout = "" end
  t.cb(code or 0, stdout, "")
  return true
end

-- 这个任务的结果写进的临时文件（经 sh 起时脚本里 > "$3" 的那个；直接起的没有）
local function tmpOf(t) return t.path == "/bin/sh" and t.args[#t.args] or nil end

local function setFiles(L)
  local out = {}
  for _, s in ipairs(L.sent) do if s.fn == "setFiles" then out[#out + 1] = s.arg end end
  return out
end

-- 旧代码的处理（launcher-files/init.lua 在 #235 之前那段），用来对照「结果条数、顺序、字段一样」
local SKIP = { "/Library/", "/%.", "/node_modules/", "/__pycache__/", "/DerivedData/", "%.app/" }
local function oldList(out)
  local list, n = {}, 0
  for line in out:gmatch("[^\n]+") do
    if n >= 300 then break end
    local skip = false
    for _, pat in ipairs(SKIP) do if line:find(pat) then skip = true end end
    if line:match("%.app$") then skip = true end
    if not skip then
      local e = FS[line]
      if e then
        n = n + 1
        list[n] = { path = line, dir = e.mode == "directory", t = math.floor(e.t or 0) }
      end
    end
  end
  return list
end

-- 造一份 mdfind 输出：要跳过的、索引里有但文件已经没了的、文件夹、普通文件掺着，最后一行不带换行
local function bigOutput(count)
  local lines = {}
  for i = 1, count do
    local p
    if i % 7 == 0 then p = HOME .. "/Library/Caches/ab" .. i .. ".txt"
    elseif i % 11 == 0 then p = HOME .. "/.cache/ab" .. i
    elseif i % 13 == 0 then p = HOME .. "/Applications/Ab" .. i .. ".app"
    elseif i % 17 == 0 then p = HOME .. "/proj/node_modules/ab" .. i .. ".js"
    elseif i % 19 == 0 then p = HOME .. "/gone/ab" .. i .. ".pdf"          -- 不进 FS：stat 不到
    elseif i % 5 == 0 then p = HOME .. "/Documents/ab" .. i; FS[p] = { mode = "directory", t = 1700000000 + i + 0.7 }
    else p = HOME .. "/Documents/ab" .. i .. (i % 2 == 0 and ".PDF" or ".md"); FS[p] = { mode = "file", t = 1700000000 + i } end
    lines[#lines + 1] = p
  end
  return table.concat(lines, "\n")
end

T.section("守护：mdfind 的参数、结果条数和顺序不变")

it("起 mdfind：只找主目录、按文件名找；不往它的标准输入写任何东西（#190 的 SIGPIPE）", function()
  local _, send = setup()
  send({ q = "report", seq = 1 })
  local m = mdfinds()
  eq(#m, 1)
  ok(m[1].running, "起了")
  finish(m[1], "")
  same(m[1].argv, { "-onlyin", HOME, "-name", "report" }, "mdfind 收到的参数")
  eq(m[1].input, nil, "不 setInput")
end)

it("查询里有引号、空格、$( )：原样当一个参数交给 mdfind，不当命令跑", function()
  local _, send = setup()
  local mark = T.tmp .. "/pwned"
  local q = "a'b \"c\" $(touch " .. mark .. ") `touch " .. mark .. "` ; touch " .. mark
  send({ q = q, seq = 1 })
  local m = mdfinds()
  finish(m[1], "")
  same(m[1].argv, { "-onlyin", HOME, "-name", q })
  eq(io.open(mark) and "建了" or nil, nil, "没有跑查询里的命令")
end)

it("一大份结果（1000 行，跳过的、stat 不到的、文件夹掺着）：送进网页的和旧代码一字不差，最多 300 条", function()
  local L, send = setup()
  send({ q = "ab", seq = 7 })
  local out = bigOutput(1000)
  finish(mdfinds()[1], out)
  settle()
  local got = setFiles(L)
  eq(#got, 1, "只送一次")
  eq(got[1].seq, 7); eq(got[1].q, "ab")
  local want = oldList(out)
  eq(#want, 300)
  same(got[1].list, want)
end)

it("结果少（最后一行不带换行、有空行）：照样全收", function()
  local L, send = setup()
  FS[HOME .. "/a/ab.txt"] = { mode = "file", t = 5 }
  FS[HOME .. "/a/abc"] = { mode = "directory", t = 6.9 }
  send({ q = "ab", seq = 1 })
  finish(mdfinds()[1], HOME .. "/a/ab.txt\n\n" .. HOME .. "/a/abc")
  settle()
  same(setFiles(L)[1].list, { { path = HOME .. "/a/ab.txt", dir = false, t = 5 },
    { path = HOME .. "/a/abc", dir = true, t = 6 } })
end)

it("没有结果：送空表", function()
  local L, send = setup()
  send({ q = "zz", seq = 1 })
  finish(mdfinds()[1], "")
  settle()
  eq(#setFiles(L), 1)
  same(setFiles(L)[1].list, {})
end)

T.section("输出超过管道容量（#264：真机上 f re 4 秒没结果）")

-- 真机：两个字的查询（f re）主目录里能对上几万个文件，mdfind 吐出几 MB。标准输出走管道、又没人边跑边读时，
-- mdfind 写满约 64 KB 就卡住不退出，结束回调永远不来，网页一直「在找…」（finish 照真 hs.task 的样子模拟）
it("mdfind 吐出几百 KB（两个字的查询）：照样跑完、收全，送进网页的和旧代码一样", function()
  local L, send = setup()
  send({ q = "re", seq = 4 })
  local out = bigOutput(20000)
  ok(#out > 4 * PIPE, "输出比管道大得多：" .. #out)
  local m = mdfinds()
  ok(finish(m[1], out), "mdfind 跑完了、结束回调来了（没卡在写管道上）")
  settle()
  local got = setFiles(L)
  eq(#got, 1, "送了一次")
  if got[1] then eq(got[1].seq, 4); same(got[1].list, oldList(out)) end
  local ev
  for _, e in ipairs(L.events) do if e.name == "files" then ev = e.f end end
  eq(ev and ev.bytes, #out, "日志里的 bytes 是 mdfind 吐出的全部")
end)

it("刚好比管道大一点、结果全在后面（前面都是要跳过的）：也收得到", function()
  local L, send = setup()
  local lines = {}
  while #table.concat(lines, "\n") <= PIPE do lines[#lines + 1] = HOME .. "/Library/Caches/skip" .. #lines .. ".txt" end
  local tail = HOME .. "/Documents/re-last.txt"
  FS[tail] = { mode = "file", t = 9 }
  lines[#lines + 1] = tail
  send({ q = "re", seq = 1 })
  ok(finish(mdfinds()[1], table.concat(lines, "\n") .. "\n"), "结束回调来了")
  settle()
  eq(#setFiles(L), 1)
  same(setFiles(L)[1] and setFiles(L)[1].list, { { path = tail, dir = false, t = 9 } })
end)

it("结果写到的临时文件用完就删：收下的、被掐掉作废的都删", function()
  local _, send = setup()
  FS[HOME .. "/ab.txt"] = { mode = "file", t = 1 }
  send({ q = "ab", seq = 1 })
  send({ q = "abc", seq = 2 })
  local m = mdfinds()
  eq(#m, 2)
  local t1, t2 = tmpOf(m[1]), tmpOf(m[2])
  ok(t1 and t2 and t1 ~= t2, "每次查询各用一个临时文件")
  finish(m[1], HOME .. "/ab.txt\n", 15)      -- 掐掉的那个回调晚到
  finish(m[2], HOME .. "/ab.txt\n")
  settle()
  eq(t1 and io.open(t1) and "还在" or nil, nil, "作废的那次也删了")
  eq(t2 and io.open(t2) and "还在" or nil, nil, "收下的那次删了")
end)

it("mdfind（经 sh）起不来：当场回一个空结果（网页显示「没有找到」，不停在「在找…」），记一行日志；下一次照常问", function()
  local L, send = setup()
  FS[HOME .. "/ab.txt"] = { mode = "file", t = 1 }
  local realNew = hs.task.new
  hs.task.new = function(...)                     -- 真 hs.task:start() 起不来时返回 false，结束回调不会来
    local t = realNew(...)
    function t:start() return false end
    return t
  end
  send({ q = "ab", seq = 1, wait = 30 })
  hs.task.new = realNew
  settle()
  local got = setFiles(L)
  eq(#got, 1, "当场回了一次")
  if got[1] then eq(got[1].seq, 1); eq(got[1].q, "ab"); same(got[1].list, {}) end
  local ev
  for _, e in ipairs(L.events) do if e.name == "files" then ev = e.f end end
  eq(ev and ev.failed, "start", "日志记了起不来")
  eq(ev and ev.q, nil, "不记查的是什么")
  local m = mdfinds()
  local t1 = tmpOf(m[1])
  eq(t1 and io.open(t1) and "还在" or nil, nil, "没留临时文件")
  send({ q = "abc", seq = 2 })
  m = mdfinds()
  eq(#m, 2, "下一次照常起")
  ok(finish(m[2], HOME .. "/ab.txt\n"))
  settle()
  got = setFiles(L)
  eq(#got, 2, "下一次的结果照常送")
  if got[2] then eq(got[2].seq, 2); eq(#got[2].list, 1) end
end)

T.section("新查询掐掉旧的，旧的迟到结果作废")

it("连着来两次查询：第一个 mdfind 掐掉，它的退出回调晚到也不处理、不送", function()
  local L, send = setup()
  FS[HOME .. "/ab.txt"] = { mode = "file", t = 1 }
  send({ q = "ab", seq = 1 })
  send({ q = "abc", seq = 2 })
  local m = mdfinds()
  eq(#m, 2)
  ok(m[1].terminated, "旧的掐掉")
  finish(m[1], HOME .. "/ab.txt\n", 15)
  settle()
  eq(#setFiles(L), 0, "旧的不送")
  eq(stats, 0, "旧的结果不 stat")
end)

it("网页说不找了（退出文件屏、删到不够两个字、又打了字）：掐掉在跑的 mdfind，它的结果作废", function()
  local L, send = setup()
  FS[HOME .. "/ab.txt"] = { mode = "file", t = 1 }
  send({ q = "ab", seq = 1 })
  send({ cancel = true, seq = 1 })
  local m = mdfinds()
  eq(#m, 1, "不再起新的")
  ok(m[1].terminated, "掐掉")
  finish(m[1], HOME .. "/ab.txt\n", 15)
  settle()
  eq(#setFiles(L), 0)
  eq(stats, 0)
end)

it("结果回来时启动器已经收起：照样送（没做成事收起的 30 秒内再呼出，网页放回这一屏，要有结果可看）", function()
  local L, send = setup()
  FS[HOME .. "/ab.txt"] = { mode = "file", t = 1 }
  send({ q = "ab", seq = 1 })
  L.visible = false
  finish(mdfinds()[1], HOME .. "/ab.txt\n")
  settle()
  eq(#setFiles(L), 1)
  eq(#setFiles(L)[1].list, 1)
end)

it("插件停掉：在跑的 mdfind 掐掉", function()
  local _, send = setup()
  send({ q = "ab", seq = 1 })
  plugin.stop()
  ok(mdfinds()[1].terminated)
end)

T.section("结果回来时主线程不一口气做完")

it("一份 300 条的结果、每次 stat 0.1 ms：每一拍不超过约 10 ms，分几拍做完，结果和一拍做完一样", function()
  local L, send = setup()
  send({ q = "ab", seq = 3 })
  local out = bigOutput(1000)
  statCost = 0.1
  local t0 = hs.timer.absoluteTime()
  finish(mdfinds()[1], out)
  local first = (hs.timer.absoluteTime() - t0) / 1e6
  ok(first <= 10, string.format("退出回调里一口气做了 %.1f ms", first))
  local worst = first
  for _ = 1, 100 do
    local t1 = hs.timer.absoluteTime()
    T.fake.fire()
    worst = math.max(worst, (hs.timer.absoluteTime() - t1) / 1e6)
  end
  ok(worst <= 10, string.format("最长的一拍 %.1f ms", worst))
  eq(#setFiles(L), 1)
  same(setFiles(L)[1].list, oldList(out))
end)

it("分拍处理到一半来了新查询：旧的那批不再接着 stat、不送", function()
  local L, send = setup()
  send({ q = "ab", seq = 1 })
  statCost = 0.1
  finish(mdfinds()[1], bigOutput(1000))
  local before = stats
  send({ q = "abc", seq = 2 })
  for _ = 1, 100 do T.fake.fire() end
  eq(stats, before, "新查询来了以后旧的一条都不再 stat")
  eq(#setFiles(L), 0)
end)

T.section("每次搜索记一行日志（Mac 上看时间花在哪）")

it("送出结果时记 launcher.log：mdfind 用时、输出多大、看了几行、留下几条、stat / 送网页各几毫秒", function()
  local L, send = setup()
  send({ q = "ab", seq = 1, wait = 30 })
  T.fake.advance(400)
  local out = bigOutput(50)
  finish(mdfinds()[1], out)
  settle()
  local ev
  for _, e in ipairs(L.events) do if e.name == "files" then ev = e.f end end
  ok(ev, "有一行 files")
  eq(ev.mdfindMs, 400)
  eq(ev.read, 50, "看了几行")
  eq(ev.bytes, #out)
  eq(ev.kept, #setFiles(L)[1].list)
  eq(ev.wait, 30)
  eq(ev.qLen, 2, "只记查询多长，不记查的是什么")
  eq(ev.q, nil)
  ok(ev.statMs and ev.pushMs and ev.mdfindMs and ev.totalMs, "分项用时")
  eq(ev.iconMs, nil)
end)

hs.fs.attributes = realAttributes
T.done()
