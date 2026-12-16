local here = debug.getinfo(1, "S").source:match("^@(.*/)") or "./"
local T = dofile(here .. "../../test/framework.lua")
local bubble = require("plugins.natsume-airi.bubble")

local SOCK = "/tmp/example/reply.sock"

local function line(over)
  local m = { v = 1, type = "reply", session = "s1", id = "t1", text = "你好" }
  for k, v in pairs(over or {}) do m[k] = v end
  return hs.json.encode(m) .. "\n"
end

-- 假的套接字、计时器和夏目
local function fixture(path, opts)
  opts = opts or {}
  local f = { sockets = {}, said = {}, hushed = {}, held = {}, logs = {}, up = true, visible = true, file = true }
  f.natsume = {
    visible = function() return f.visible end,
    hush = function(t) f.hushed[#f.hushed + 1] = t end,
    say = function(t) f.said[#f.said + 1] = t end,
    holdBubble = function(s) f.held[#f.held + 1] = s end,
  }
  f.client = bubble.new({
    path = path,
    exists = function() return f.file end,
    socket = function(fn)
      local s = { read_count = 0 }
      function s:connect(p, done) self.path = p; if f.up then self.on = true; done() end end
      function s:connected() return self.on == true end
      function s:read() self.read_count = self.read_count + 1 end
      function s:disconnect() self.on = false; self.closed = true end
      s.send = fn
      f.sockets[#f.sockets + 1] = s
      return s
    end,
    decode = hs.json.decode,
    every = function(_, fn)
      f.tick = fn
      return { stop = function() f.timerStopped = true end }
    end,
    natsume = function() if not opts.noNatsume then return f.natsume end end,
    log = function(t) f.logs[#f.logs + 1] = t end,
  })
  f.client.start()
  return f
end

T.it("默认关：没有设套接字路径就不连、不起计时器", function()
  for _, path in ipairs({ false, "" }) do
    local f = fixture(path or nil)
    T.eq(#f.sockets, 0)
    T.eq(f.tick, nil)
  end
end)

T.it("一条回复出一次气泡，只动嘴不出声，按字数留着", function()
  local f = fixture(SOCK)
  T.eq(f.sockets[1].path, SOCK)
  f.sockets[1].send(line())
  f.sockets[1].send(line())
  T.same(f.said, { "你好" })
  T.same(f.hushed, { "你好" })
  T.same(f.held, { 2.5 })
  T.eq(f.sockets[1].read_count, 3, "每收一行接着读")
end)

T.it("同一会话的下一轮、别的会话的同号轮次照常出", function()
  local f = fixture(SOCK)
  f.sockets[1].send(line())
  f.sockets[1].send(line({ id = "t2", text = "二" }))
  f.sockets[1].send(line({ session = "s2", text = "三" }))
  T.same(f.said, { "你好", "二", "三" })
end)

T.it("坏包、别的版本、空文本、超长、带控制字符的都丢掉，日志里没有内容", function()
  local f = fixture(SOCK)
  local bad = {
    "not json\n",
    "123\n",
    line({ v = 2 }),
    line({ type = "delta" }),
    line({ id = "" }),
    line({ session = 7 }),
    line({ id = string.rep("x", 129) }),
    line({ text = "" }),
    line({ text = string.rep("a", 201) }),
    line({ text = "秘密\n内容" }),
    line({ text = string.rep("a", 5000) }),
  }
  for _, l in ipairs(bad) do f.sockets[1].send(l) end
  T.same(f.said, {})
  T.eq(#f.logs, #bad)
  for _, l in ipairs(f.logs) do T.eq(l:find("秘密", 1, true), nil) end
  f.sockets[1].send(line({ text = string.rep("字", 200) }))
  T.eq(#f.said, 1, "刚好到上限的照出")
  T.eq(f.held[1], 10, "最多留 10 秒")
end)

T.it("她藏着或没起来：丢掉，回来以后也不补", function()
  local f = fixture(SOCK)
  f.visible = false
  f.sockets[1].send(line())
  f.visible = true
  f.sockets[1].send(line())
  T.same(f.said, {})
  local g = fixture(SOCK, { noNatsume = true })
  g.sockets[1].send(line())
  T.same(g.said, {})
end)

T.it("连不上、掉线就重连；连着时不动；旧连接迟到的数据不认", function()
  local f = fixture(SOCK)
  f.tick()
  T.eq(#f.sockets, 1)
  f.sockets[1].on = false
  f.up = false
  f.tick()
  T.eq(#f.sockets, 2)
  T.eq(f.sockets[1].closed, true)
  f.up = true
  f.tick()
  T.eq(#f.sockets, 3)
  T.eq(f.sockets[2].closed, true)
  f.sockets[1].send(line())
  T.same(f.said, {})
  f.sockets[3].send(line())
  T.same(f.said, { "你好" })
end)

T.it("套接字文件不在（应用没开）：不建连接，出现后下一次再连", function()
  local f = fixture(SOCK)
  f.sockets[1].on = false
  f.file = false
  f.tick()
  f.tick()
  T.eq(#f.sockets, 1)
  T.eq(f.sockets[1].closed, true)
  f.file = true
  f.tick()
  T.eq(#f.sockets, 2)
end)

T.it("关掉插件：停计时器、断开，之后到的数据不出", function()
  local f = fixture(SOCK)
  f.client.stop()
  T.eq(f.timerStopped, true)
  T.eq(f.sockets[1].closed, true)
  f.sockets[1].send(line())
  T.same(f.said, {})
end)

T.it("插件接线：用本机设置的路径，气泡走夏目服务", function()
  local made, said, timers = {}, {}, {}
  hs.socket = { new = function(fn)
    local s = { send = fn }
    function s:connect(p, done) self.path = p; done() end
    function s:connected() return true end
    function s:read() end
    function s:disconnect() self.closed = true end
    made[#made + 1] = s
    return s
  end }
  local plugin = require("plugins.natsume-airi")
  local attributes = hs.fs.attributes
  hs.fs.attributes = function(p) if p == SOCK then return { mode = "socket" } end; return attributes(p) end
  T.eq(plugin.name, "natsume-airi")
  T.same(plugin.deps, { "natsume" })
  local natsume = { visible = function() return true end, hush = function() end, holdBubble = function() end,
    say = function(t) said[#said + 1] = t end }
  local provided = {}
  plugin.start({
    state = function(key) T.eq(key, "socket"); return SOCK end,
    provide = function(name, service) provided[name] = service end,
    keep = function(o) timers[#timers + 1] = o; return o end,
    use = function(name) T.eq(name, "natsume"); return natsume end,
    log = { line = function() end },
  })
  T.eq(made[1].path, SOCK)
  T.eq(#timers, 1)
  T.ok(provided.airi, "问话桥的服务也挂上了")
  made[1].send(line())
  T.same(said, { "你好" })
  plugin.stop()
  T.eq(made[1].closed, true)
  hs.socket, hs.fs.attributes = nil, attributes
end)

T.done()
