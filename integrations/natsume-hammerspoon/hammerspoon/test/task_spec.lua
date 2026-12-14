-- core.task（#269）：不给流式回调的外部命令，输出再大也收全、结束回调照样来；ctx.task 没给流回调的也走它。
-- 假 hs.task 照真的管道跑完（test/fake_pipe.lua）：直接起的输出超过 64 KB 就卡住不回调；经 core.task 起的真用 sh 跑那段脚本，
-- 程序换成吐出指定输出的假程序（Pipe.finish），或者不换、真跑（Pipe.run）。
local T = dofile((debug.getinfo(1, "S").source:match("^@(.*/)") or "./") .. "framework.lua")
local it, eq, ok, has, same = T.it, T.eq, T.ok, T.has, T.same
local Pipe = dofile(T.root .. "/test/fake_pipe.lua")(T.tmp)

local okK, K = pcall(require, "core.task")       -- 旧代码上没有：下面用到它的用例逐条失败，不连累 ctx.task 那几条
local function need() if not okK then error("没有 core.task：" .. tostring(K)) end; return K end

local Bus, Registry, plugin = require("core.bus"), require("core.registry"), require("core.plugin")
local function mkctx(name)
  local def = { name = name or "p", start = function() return {} end }
  return plugin.ctx(def, { bus = Bus.new(), registry = Registry.new(), paths = require("core.paths") })
end

-- 几百 KB、带中文的输出：每行编号，掉了哪段、换了哪个字都看得出
local function big(n, tag)
  local lines = {}
  for i = 1, n do lines[i] = string.format("%06d %s 夏目·纸墨 /Users/test/文稿/第%d份.txt", i, tag or "out", i) end
  return table.concat(lines, "\n") .. "\n"
end
local function exists(p) local f = p and io.open(p, "rb"); if f then f:close(); return true end; return false end

T.section("core.task：输出进临时文件，跑完读回来")

it("标准输出几百 KB（带中文）：结束回调照样来，内容一字不差", function()
  local Task = need()
  local out = big(6000)
  ok(#out > 4 * Pipe.PIPE, "比管道大得多：" .. #out)
  local got
  local t = Task.new("/bin/ps", function(code, so, se) got = { code = code, out = so, err = se } end, { "-axo", "pid=" })
  t:start()
  eq(Pipe.prog(t), "/bin/ps", "跑的还是原来的程序")
  same(Pipe.args(t), { "-axo", "pid=" }, "参数原样")
  ok(Pipe.finish(t, out), "结束回调来了（没卡在写管道上）")
  ok(got, "结束回调调了")
  eq(got.code, 0)
  eq(#got.out, #out, "字节数一样")
  ok(got.out == out, "内容一字不差")
  eq(got.err, "")
  same(t.argv, { "-axo", "pid=" }, "程序收到的参数原样")
end)

it("标准错误几百 KB（下载进度条那种）：一样收全，标准输出不受影响", function()
  local Task = need()
  local err = big(6000, "err")
  local got
  local t = Task.new("/usr/bin/python3", function(code, so, se) got = { code = code, out = so, err = se } end, { "-c", "pass" })
  t:start()
  ok(Pipe.finish(t, "{\"ok\":true}\n", err, 0), "结束回调来了")
  eq(got.out, "{\"ok\":true}\n")
  ok(got.err == err, "标准错误一字不差（" .. #got.err .. " / " .. #err .. "）")
end)

it("退出码、标准输出、标准错误照原样交给结束回调（三个参数，和 hs.task 一样）", function()
  local Task = need()
  local args
  local t = Task.new("/usr/bin/security", function(...) args = table.pack(...) end, { "find-generic-password" })
  t:start()
  ok(Pipe.finish(t, "a\n", "b\n", 44))
  eq(args.n, 3, "三个参数")
  eq(args[1], 44); eq(args[2], "a\n"); eq(args[3], "b\n")
end)

it("没给结束回调也行：跑完照样删临时文件", function()
  local Task = need()
  local t = Task.new("/usr/bin/open", nil, { "-g", "x" })
  t:start()
  local o, e = Pipe.files(t)
  ok(Pipe.finish(t, "x", "y"))
  ok(o and not exists(o) and not exists(e), "两个临时文件都删了")
end)

T.section("core.task：真用 sh 跑（引号、标准输入、程序不在）")

it("真跑 cat 一个几百 KB 的文件：收全；同一个文件直接起（旧写法）就卡住", function()
  local Task = need()
  local data = big(8000)
  local file = T.tmp .. "/大文件.txt"
  T.write(file, data)
  local got
  local t = Task.new("/bin/cat", function(code, so) got = { code = code, out = so } end, { file })
  t:start()
  ok(Pipe.run(t), "经 core.task：结束回调来了")
  eq(got.code, 0)
  ok(got.out == data, "内容一字不差（" .. #got.out .. " / " .. #data .. "）")
  local old = hs.task.new("/bin/cat", function() error("不该回调") end, { file })
  old:start()
  eq(Pipe.run(old), false, "直接起、没给流式回调：写满管道卡住（假管道照真的模拟）")
end)

it("参数里有空格、引号、$、反引号、换行、分号：原样交给程序，不当成脚本", function()
  local Task = need()
  local weird = { "a b", "'单引号'", "\"双引号\"", "$HOME", "`id`", "x\ny", "; rm -rf /tmp/不该跑", "-n" }
  local got
  local t = Task.new("/usr/bin/printf", function(code, so) got = { code = code, out = so } end, { "[%s]", table.unpack(weird) })
  t:start()
  ok(Pipe.run(t))
  eq(got.code, 0)
  local want = ""
  for _, w in ipairs(weird) do want = want .. "[" .. w .. "]" end
  eq(got.out, want)
end)

it("start 之前 setInput 给的照样送到程序（标准输入原样传下去）；core.task 自己不往输入写", function()
  local Task = need()
  local got
  local t = Task.new("/bin/cat", function(code, so) got = so end, {})
  eq(t.input, nil, "建好时没往输入写")
  t:setInput("密钥一行\n配置一行\n")
  t:start()
  ok(Pipe.run(t))
  eq(got, "密钥一行\n配置一行\n")
end)

it("程序不在：结束回调照样来，退出码不是 0，标准错误里有原因", function()
  local Task = need()
  local got
  local t = Task.new(T.tmp .. "/没有这个程序", function(code, so, se) got = { code = code, out = so, err = se } end, { "x" })
  t:start()
  ok(Pipe.run(t), "结束回调来了")
  ok(got.code ~= 0, "退出码不是 0：" .. tostring(got.code))
  eq(got.out, "")
  ok(got.err ~= "", "标准错误里说了原因")
  local o, e = Pipe.files(t)
  ok(not exists(o) and not exists(e), "临时文件也删了")
end)

T.section("core.task：临时文件不留、不用流式回调")

it("被掐掉（terminate）：结束回调来时读到已经写出的那些，两个临时文件都删", function()
  local Task = need()
  local got
  local t = Task.new("/usr/bin/mdfind", function(code, so) got = { code = code, out = so } end, { "-name", "re" })
  t:start()
  t:terminate()
  ok(Pipe.finish(t, "写了一半\n", "", 15), "掐掉以后结束回调照样来")
  eq(got.code, 15); eq(got.out, "写了一半\n")
  local o, e = Pipe.files(t)
  ok(o and e, "经 sh 起、有两个临时文件")
  ok(not exists(o) and not exists(e), "两个都删了")
end)

it("起不来（start 返回 false，结束回调不会来）：不留临时文件（文件由 sh 的重定向建，sh 没跑就没有）", function()
  local Task = need()
  local realNew = hs.task.new
  hs.task.new = function(...) local t = realNew(...); function t:start() return false end; return t end
  local t = Task.new("/bin/ps", function() error("不该回调") end, {})
  hs.task.new = realNew
  eq(t:start(), false)
  local o, e = Pipe.files(t)
  ok(o and not exists(o) and not exists(e), "没有临时文件")
end)

it("每次一对新的临时文件，放在 TMPDIR 下，名字带 zhimo-task", function()
  local Task = need()
  local a = Task.new("/bin/ps", nil, {})
  local b = Task.new("/bin/ps", nil, {})
  local ao, ae = Pipe.files(a)
  local bo, be = Pipe.files(b)
  ok(ao ~= bo and ae ~= be and ao ~= ae, "不重名")
  has(ao, "zhimo-task")
  local dir = os.getenv("TMPDIR") or "/tmp/"
  eq(ao:sub(1, #dir), dir, "在 TMPDIR 下")
end)

it("不给流式回调（流式回调的最后一段可能比结束回调晚到、中文字会被切丢，这条路不用它）", function()
  local Task = need()
  local t = Task.new("/bin/ps", function() end, {})
  eq(t.stream, nil, "没有流式回调")
  ok(Pipe.wrapped(t), "经 sh 起")
  eq(t.path, "/bin/sh")
end)

it("discard：不等结束回调当场删两个临时文件（插件停的时候用）", function()
  local Task = need()
  local _, fin, a, discard = Task.decorate("/bin/ps", function() end, {})
  T.write(a[4], "x"); T.write(a[5], "y")
  discard()
  ok(not exists(a[4]) and not exists(a[5]), "删了")
  fin(0, "", "")   -- 之后结束回调还是来了：读不到就当空，不出错
end)

T.section("ctx.task：没给流回调的也经 core.task 起")

it("ctx.task 不给流回调、输出几百 KB：结束回调照样来、内容全，跑完放掉", function()
  local ctx = mkctx()
  local out = big(6000)
  local got
  local t = ctx.task("/bin/zsh", function(code, so, se) got = { code = code, out = so, err = se } end, { "-lc", "git status --porcelain" })
  t:start()
  eq(ctx.owned(), 1)
  eq(Pipe.prog(t), "/bin/zsh", "跑的还是原来的程序")
  same(Pipe.args(t), { "-lc", "git status --porcelain" }, "参数原样")
  ok(Pipe.finish(t, out, "", 0), "结束回调来了（没卡在写管道上）")
  ok(got and got.out == out, "内容一字不差")
  eq(got and got.code, 0)
  eq(ctx.owned(), 0, "跑完不再占着")
end)

it("ctx.task 给了流回调：照旧直接起（路径、参数、流回调都不变）", function()
  local ctx = mkctx()
  local chunks, done = {}, nil
  local stream = function(_, so) chunks[#chunks + 1] = so; return true end
  local t = ctx.task("/bin/zsh", function(code) done = code end, stream, { "-lc", "工具" })
  t:start()
  eq(t.path, "/bin/zsh"); same(t.args, { "-lc", "工具" }); eq(t.stream ~= nil, true, "流回调还在")
  ok(Pipe.finish(t, "一段\n", "", 0))
  same(chunks, { "一段\n" }); eq(done, 0)
end)

it("插件停的时候：还在跑的掐掉，临时文件一起删（掐掉后任务可能先被回收、结束回调不来）", function()
  local ctx, cleanup = mkctx()
  local t = ctx.task("/usr/bin/mdfind", function() end, { "-name", "x" }):start()
  local o, e = Pipe.files(t)
  ok(o and e, "经 core.task 起")
  T.write(o, "跑了一半"); T.write(e, "")   -- 当作 sh 已经建了文件、程序正在写
  cleanup()
  ok(t.terminated, "掐掉了")
  ok(not exists(o) and not exists(e), "临时文件删了")
end)

T.done()
