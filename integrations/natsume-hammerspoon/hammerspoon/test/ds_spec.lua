-- core/ds.lua 的 D.call（11-07 晚：口令挑工具那份自己的 DeepSeek 请求并进来）：没密钥、正常、401 忘掉密钥下次重读、超时、回复不是 JSON。
-- D.stream（#156）：正常收到 data: [DONE] 才算成功；收到过字以后 curl 退出码不是 0、或者没收到 [DONE] 就结束，按断流（cut）出错，不当正常结束。
-- 钥匙串、hs.http、curl（hs.task）都是假的，不联网。
local T = dofile((debug.getinfo(1, "S").source:match("^@(.*/)") or "./") .. "framework.lua")
local it, eq, same, ok, has = T.it, T.eq, T.same, T.ok, T.has

local keyNow, reads = nil, 0
package.loaded["core.keychain"] = { read = function(_, cb) reads = reads + 1; cb(keyNow) end }
package.loaded["core.ds"] = nil
local D = require("core.ds")

local posts = {}
hs.http = { asyncPost = function(url, body, headers, cb) posts[#posts + 1] = { url = url, body = body, headers = headers, cb = cb } end }
local function call(body, opts)
  local got = {}
  D.call(body, function(j, err) got.j, got.err = j, err end, opts)
  return got
end

it("钥匙串里没有密钥：nokey，不发请求", function()
  keyNow = nil
  local got = call({ model = "m" })
  eq(got.err.kind, "nokey"); eq(#posts, 0)
end)

it("正常：密钥只在请求头、不流式；回整份 JSON", function()
  keyNow = "测试密钥"
  local got = call({ model = "m", stream = true }, { url = "https://x/chat" })
  local p = posts[#posts]
  eq(p.url, "https://x/chat"); eq(p.headers.Authorization, "Bearer 测试密钥")
  ok(not p.body:find("测试密钥", 1, true), "密钥不进请求体"); ok(not p.body:find("stream", 1, true), "不流式")
  p.cb(200, '{"choices":[{"message":{"tool_calls":[{"function":{"name":"open_app","arguments":"{}"}}]}}]}')
  eq(got.j.choices[1].message.tool_calls[1]["function"].name, "open_app"); eq(got.err, nil)
end)

it("401：auth，忘掉密钥，下次重读钥匙串", function()
  local before = reads
  local got = call({ model = "m" })
  posts[#posts].cb(401, '{"error":{"message":"bad key"}}')
  eq(got.err.kind, "auth"); eq(got.err.message, "bad key")
  call({ model = "m" })
  eq(reads, before + 1, "又读了一次钥匙串")
end)

it("超时：timeout；之后回来的不再回调", function()
  local n = 0
  D.call({ model = "m" }, function(j, err) n = n + 1; eq(err.kind, "timeout") end, { timeout = 4 })
  local fired = 0
  for _, t in ipairs(T.fake.timers) do if t.running and t.sec == 4 then t.running = false; t.fn(); fired = fired + 1 end end
  eq(fired, 1)
  posts[#posts].cb(200, "{}")
  eq(n, 1, "只回调一次")
end)

it("回复不是 JSON：http", function()
  local got = call({ model = "m" })
  posts[#posts].cb(200, "<html>")
  eq(got.err.kind, "http")
end)

-- 流式：curl 是假的 hs.task；它写的回复文件由测试来写，再替它回调退出码
D.config.cache = T.tmp .. "/ds"
-- 真 hs.task 的 setInput 不是当场写：只把数据存下、挂一个 writeabilityHandler，真正的 writeData 在之后主队列的一个块里做
-- （Hammerspoon extensions/task/libtask.m 的 task_setInput / writerBlock）。那时 curl 要是已经被 terminate 掉，
-- 往没人读的管道里写，Hammerspoon 收到 SIGPIPE 整个退出（#190 快速连发时退出过一次，runningboard 记 (0,0,13)）。
-- 这里在假 hs.task 外面包一层，按真机的样子记下「待写」，flushWrites() 模拟那个主队列块（不改 fake_hs.lua）
local pendingWrites = {}
local startFails = false                    -- true：start 返回 false；"throw"：start 抛错
local newThrows = false                     -- hs.task.new 抛错
local rawNew = hs.task.new
hs.task.new = function(...)
  if newThrows then error("测试：hs.task.new 抛错") end
  local t = rawNew(...)
  local set, start = t.setInput, t.start
  function t:setInput(x) set(self, x); pendingWrites[#pendingWrites + 1] = { task = self, data = x }; return self end
  function t:closeInput() self.inputClosed = true; return self end
  function t:start()
    if startFails == "throw" then error("测试：start 抛错") end
    if startFails then return false end
    return start(self)
  end
  return t
end
local function flushWrites()                -- 返回往已经终止的 task 写了几次（真机上每一次都是 SIGPIPE）
  local bad = 0
  for _, w in ipairs(pendingWrites) do if w.task.terminated then bad = bad + 1 end end
  pendingWrites = {}
  return bad
end
local function exists(p) local f = io.open(p, "rb"); if f then f:close() end; return f ~= nil end
local function perms(p) local f = io.popen("ls -l '" .. p .. "' 2>/dev/null"); local s = f:read("l") or ""; f:close(); return s:sub(1, 10) end
local function headerFile(t) for i, a in ipairs(t.args) do if a == "-K" then return t.args[i + 1] end end end
local function headersLeft()               -- 缓存目录里还剩几个头文件
  local f = io.popen("ls '" .. D.config.cache .. "' 2>/dev/null"); local s = f:read("a"); f:close()
  local n = 0
  for name in s:gmatch("[^\n]+") do if name:match("^hdr%-") then n = n + 1 end end
  return n
end
local function liveHeader(g)               -- 起流以后、curl 读之前：头文件在
  local hf = headerFile(g.task)
  ok(hf and hf ~= "-" and exists(hf), "-K 给的是一个现存的头文件（" .. tostring(hf) .. "）")
  return hf
end

local function stream()
  local got = { pieces = {} }
  local every = hs.timer.doEvery
  hs.timer.doEvery = function(sec, fn) got.poll = fn; return every(sec, fn) end   -- 0.05 秒读一次回复文件：测试里手动跑
  got.h = D.stream({ model = "m" }, function(p) got.pieces[#got.pieces + 1] = p end, function(err) got.done = true; got.err = err end)
  hs.timer.doEvery = every
  local t = T.fake.tasks[#T.fake.tasks]
  if not t then return got end
  local out
  for i, a in ipairs(t.args) do if a == "-o" then out = t.args[i + 1] end end
  got.write = function(body) local f = assert(io.open(out, "wb")); f:write(body); f:close() end
  got.task = t
  got.finish = function(body, code)
    local f = assert(io.open(out, "wb")); f:write(body); f:close()
    t.cb(code, "\n__HTTP__200\n")
  end
  return got
end
local function sse(text) return 'data: {"choices":[{"delta":{"content":"' .. text .. '"}}]}\n\n' end

it("流式正常：收到 data: [DONE] 才算成功", function()
  keyNow = "测试密钥"
  local g = stream()
  g.finish(sse("你好") .. sse("呀") .. "data: [DONE]\n\n", 0)
  same(g.pieces, { "你好", "呀" }); eq(g.err, nil); ok(g.done)
end)

it("收到几句以后 curl 退出码不是 0（断网）：按断流出错，带原因", function()
  keyNow = "测试密钥"
  local g = stream()
  g.finish(sse("说了一半"), 56)
  same(g.pieces, { "说了一半" }, "收到的字照样交出去")
  eq(g.err and g.err.kind, "cut")
  has(g.err.message, "56")
end)

it("收到字但没有 [DONE] 就结束（退出码 0）：也按断流出错", function()
  keyNow = "测试密钥"
  local g = stream()
  g.finish(sse("没说完"), 0)
  eq(g.err and g.err.kind, "cut")
  has(g.err.message, "结束标记")
end)

it("一个字都没收到就断了：照旧是连不上（net）", function()
  keyNow = "测试密钥"
  local g = stream()
  g.finish("", 7)
  eq(g.err and g.err.kind, "net")
end)

-- #190 Mac 实测要模拟「她回了几句以后断了」：只掐断这一条 DeepSeek 流，不能断整台机器的网（Mac 上的 agent 自己要联网）
it("测试入口 D.test.cutAfter：收到 N 个字后掐断这条 DeepSeek 流，走真的断流路径（cut），掐断后的字不再交出去；只管一次", function()
  keyNow = "测试密钥"
  D.test.cutAfter = 3
  local g = stream()
  g.write(sse("你好") .. sse("呀，今天") .. sse("天气不错"))
  g.poll()                                                -- 0.05 秒一次的读取跑一次
  ok(g.task.terminated, "掐断了这一条 curl")
  same(g.pieces, { "你好", "呀，今天" }, "到 3 个字那一段为止，后面的不再交出去")
  eq(D.test.cutAfter, nil, "只管一次：下一条照常")
  eq(g.done, nil, "curl 还没退出前不先报结束")
  g.task.cb(15, "")                                       -- 被 terminate 的 curl 退出
  eq(g.err and g.err.kind, "cut")
  has(g.err.message, "测试")
  local g2 = stream()
  g2.finish(sse("下一条") .. "data: [DONE]\n\n", 0)
  eq(g2.err, nil, "下一条不受影响")
end)

it("测试入口：正在进行的流里才设也算（已经收到的字数够了，下一段到时掐断）", function()
  keyNow = "测试密钥"
  local g = stream()
  g.write(sse("先说五个字"))
  g.poll()
  eq(#g.pieces, 1)
  D.test.cutAfter = 2
  g.write(sse("先说五个字") .. sse("再来"))
  g.poll()
  ok(g.task.terminated, "下一段到时掐断")
  g.task.cb(15, "")
  eq(g.err and g.err.kind, "cut")
end)

it("测试入口 cutAfter = 0：第一段数据交出去之前就掐断，一个字都不交，走「没收到字就断」那条路（#190 验收 9.5）", function()
  keyNow = "测试密钥"
  D.test.cutAfter = 0
  local g = stream()
  g.write(sse("第一段"))
  g.poll()
  ok(g.task.terminated, "一收到数据就掐断")
  eq(#g.pieces, 0, "一个字都不交出去")
  eq(D.test.cutAfter, nil, "只管一次")
  g.task.cb(15, "")
  ok(g.err and g.err.kind ~= "cut", "没收到字：不算断在半路，照旧按连不上处理（" .. tostring(g.err and g.err.kind) .. "）")
end)

-- #190 第六轮：首句前极快连发，新消息一来就 stop 上一条流（terminate 刚起的 curl）。Hammerspoon 退出过一次，疑似 SIGPIPE
it("起流后立刻 stop（#190 快速连发）：不会在 curl 被掐掉以后再往它的标准输入写（真 hs.task 的 setInput 是延后写的）", function()
  keyNow = "测试密钥"
  pendingWrites = {}
  local g = stream()
  g.h.stop()
  ok(g.task.terminated, "curl 掐掉了")
  eq(flushWrites(), 0, "stop 之后往已终止的 curl 写标准输入的次数（真机上每次都是 SIGPIPE）")
  g.task.cb(15, "")
  eq(g.done, nil, "stop 之后不再回调")
end)

it("密钥不在 curl 参数里，也不经标准输入：请求头写进权限 0600 的临时文件，用 -K <文件> 交给 curl", function()
  keyNow = "测试密钥"
  local g = stream()
  for _, a in ipairs(g.task.args) do ok(not a:find("测试密钥", 1, true), "参数里不能有密钥：" .. a) end
  eq(g.task.input, nil, "不往标准输入写")
  local hf = headerFile(g.task)
  ok(hf and hf ~= "-", "-K 给的是文件，不是标准输入（" .. tostring(hf) .. "）")
  ok(exists(hf), "curl 读之前头文件在")
  eq(perms(hf), "-rw-------", "头文件权限")
  local f = io.open(hf, "rb"); local body = f:read("a"); f:close()
  has(body, 'header = "Authorization: Bearer 测试密钥"')
  has(body, 'header = "Content-Type: application/json"')
  g.finish(sse("好") .. "data: [DONE]\n\n", 0)
end)

it("头文件：正常结束、出错、取消都删掉；取消当场删，不等 curl 退出", function()
  keyNow = "测试密钥"
  local g = stream(); local hf = liveHeader(g)
  g.finish(sse("你好") .. "data: [DONE]\n\n", 0)
  eq(g.err, nil); ok(not exists(hf), "正常结束后删了")
  g = stream(); hf = liveHeader(g)
  g.finish("", 7)
  eq(g.err and g.err.kind, "net"); ok(not exists(hf), "出错后删了")
  g = stream(); hf = liveHeader(g)
  g.h.stop()
  ok(not exists(hf), "stop 当场删了")
  g.task.cb(15, "")
  ok(not exists(hf), "curl 退出以后也没有")
end)

it("头文件用完就删：curl 有回复进来（它早已读完 -K）就删，不等整条回复结束", function()
  keyNow = "测试密钥"
  local g = stream(); local hf = liveHeader(g)
  g.write(sse("第一段"))
  g.poll()
  ok(not exists(hf), "第一段回复进来后删了")
  same(g.pieces, { "第一段" })
  g.finish(sse("第一段") .. "data: [DONE]\n\n", 0)
  eq(g.err, nil)
end)

it("curl 起不来：头文件、请求体文件都删掉，按连不上报", function()
  keyNow = "测试密钥"
  startFails = true
  local g = stream()
  startFails = false
  local hf = headerFile(g.task)
  ok(hf and hf ~= "-" and not exists(hf), "头文件删了（" .. tostring(hf) .. "）")
  eq(g.err and g.err.kind, "net")
end)

-- 验收复核 9fa1c4a3 的建议：头文件写好以后，后面哪一步抛错都不能把带 key 的头文件留在磁盘上
it("头文件写好以后请求体文件打不开：头文件照样删掉，按连不上报，不抛错", function()
  keyNow = "测试密钥"
  local before = headersLeft()
  local open = io.open
  io.open = function(p, m) if tostring(p):match("/req%-[^/]*$") and m == "w" then return nil, "测试：打不开" end; return open(p, m) end
  local okCall, g = pcall(stream)
  io.open = open
  ok(okCall, "D.stream 不往外抛错（" .. tostring(not okCall and g or "") .. "）")
  eq(headersLeft(), before, "没留下头文件")
  eq(okCall and g.err and g.err.kind, "net")
end)

it("hs.task.new 抛错、start 抛错：头文件、请求体都删掉，按连不上报，不抛错", function()
  keyNow = "测试密钥"
  local before = headersLeft()
  newThrows = true
  local okCall, g = pcall(stream)
  newThrows = false
  ok(okCall, "hs.task.new 抛错：D.stream 不往外抛（" .. tostring(not okCall and g or "") .. "）")
  eq(headersLeft(), before, "hs.task.new 抛错：没留下头文件")
  eq(okCall and g.err and g.err.kind, "net")
  startFails = "throw"
  okCall, g = pcall(stream)
  startFails = false
  ok(okCall, "start 抛错：D.stream 不往外抛（" .. tostring(not okCall and g or "") .. "）")
  eq(headersLeft(), before, "start 抛错：没留下头文件")
  eq(okCall and g.err and g.err.kind, "net")
end)

it("重载以后清掉上次留下的头文件（重载时旧回调不会再来）；请求体、回复文件不碰（可能是别的进程正在用的）", function()
  keyNow = "测试密钥"
  local dir = D.config.cache
  os.execute("mkdir -p '" .. dir .. "'")
  local stale = dir .. "/hdr-1-2.conf"
  local keepers = { dir .. "/req-1-2.json", dir .. "/resp-1-2.json", dir .. "/别的.txt" }
  for _, p in ipairs({ stale, table.unpack(keepers) }) do local f = io.open(p, "w"); f:write("x"); f:close() end
  ok(type(D.sweep) == "function", "有清理入口")
  D.sweep()
  ok(not exists(stale), "删了 " .. stale)
  for _, p in ipairs(keepers) do ok(exists(p), "不动 " .. p); os.remove(p) end
  -- 模块加载时就清一次（真机重载 = 重新 require）
  local listed = {}
  local dirFn = hs.fs.dir
  hs.fs.dir = function(p) listed[#listed + 1] = p; return dirFn(p) end
  package.loaded["core.ds"] = nil
  local D2 = require("core.ds")
  hs.fs.dir = dirFn
  package.loaded["core.ds"] = D
  local seen = false
  for _, p in ipairs(listed) do if p == D2.config.cache then seen = true end end
  ok(seen, "加载时清了默认缓存目录 " .. D2.config.cache)
end)

T.done()
