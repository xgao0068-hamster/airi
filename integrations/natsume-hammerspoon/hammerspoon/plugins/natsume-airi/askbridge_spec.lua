local here = debug.getinfo(1, "S").source:match("^@(.*/)") or "./"
local T = dofile(here .. "../../test/framework.lua")
local askbridge = require("plugins.natsume-airi.askbridge")

local SOCK = "/tmp/example/ask.sock"

-- 假的套接字和计时器；回调结果记在 f.got
local function fixture()
  local f = { sockets = {}, timers = {}, got = {}, logs = {}, path = SOCK, file = true, up = true }
  local function timer(sec, fn)
    local t = { sec = sec, fn = fn }
    function t:stop() self.stopped = true end
    f.timers[#f.timers + 1] = t
    return t
  end
  f.client = askbridge.new({
    path = function() return f.path end,
    exists = function() return f.file end,
    socket = function(fn)
      local s = { lines = {}, send = fn }
      function s:connect(p, done)
        self.path, self.done = p, done
        if f.up then self.on = true; done() end
      end
      function s:connected() return self.on == true end
      function s:write(data) self.lines[#self.lines + 1] = data end
      function s:read() end
      function s:disconnect() self.on = false; self.closed = true end
      f.sockets[#f.sockets + 1] = s
      return s
    end,
    decode = hs.json.decode, encode = hs.json.encode,
    after = timer, every = timer,
    uuid = function() return "q1" end,
    disable = function() f.path = nil end,
    log = function(t) f.logs[#f.logs + 1] = t end,
  })
  function f.ask(session)
    return f.client.ask({ id = "q1", session = session, text = "现在几点" }, {
      accepted = function(s) f.got[#f.got + 1] = { "accepted", s } end,
      reply = function(t) f.got[#f.got + 1] = { "reply", t } end,
      fail = function(code, unknown) f.got[#f.got + 1] = { "fail", code, unknown } end,
    })
  end
  -- 到点：叫第一个还没停的这么多秒的计时器
  function f.fire(sec)
    for _, t in ipairs(f.timers) do
      if t.sec == sec and not t.stopped then return t.fn() end
    end
    error("没有等着的 " .. sec .. " 秒计时器")
  end
  function f.line(m) f.sockets[#f.sockets].send(hs.json.encode(m) .. "\n") end
  return f
end

local function msg(over)
  local m = { v = 1, type = "accepted", id = "q1", session = "s1" }
  for k, v in pairs(over or {}) do m[k] = v end
  return m
end

T.it("默认关：没有设套接字路径就不算开；关掉以后也一样", function()
  local f = fixture()
  T.eq(f.client.enabled(), true)
  f.client.disable()
  T.eq(f.client.enabled(), false)
  f.path = ""
  T.eq(f.client.enabled(), false)
end)

T.it("一问一答：只发问句和 id，先接后答，只回调一次", function()
  local f = fixture()
  f.ask()
  T.eq(f.sockets[1].path, SOCK)
  T.same(hs.json.decode((f.sockets[1].lines[1]:gsub("\n$", ""))), { v = 1, type = "ask", id = "q1", text = "现在几点" })
  f.line(msg())
  f.line(msg({ type = "reply", text = "三点" }))
  f.line(msg({ type = "reply", text = "又一条" }))
  T.same(f.got, { { "accepted", "s1" }, { "reply", "三点" } })
  T.eq(f.sockets[1].closed, true)
  for _, t in ipairs(f.timers) do T.eq(t.stopped, true, "计时器都停了") end
end)

T.it("追问带会话；请求或会话对不上的、版本不认识的回包丢掉", function()
  local f = fixture()
  f.ask("s1")
  T.has(f.sockets[1].lines[1], "s1")
  f.line(msg({ id = "q2" }))
  f.line(msg({ session = "s2" }))
  f.line(msg({ v = 2 }))
  f.line(msg({ type = "reply", id = "q2", text = "别人的" }))
  f.sockets[1].send("not json\n")
  T.same(f.got, {})
  f.line(msg())
  f.line(msg({ type = "reply", session = "s2", text = "别的会话" }))
  f.line(msg({ type = "reply", text = "这一条" }))
  T.same(f.got, { { "accepted", "s1" }, { "reply", "这一条" } })
end)

T.it("连不上（没有套接字文件、连不通）：当场或到点失败，什么都没发出去", function()
  local f = fixture()
  f.file = false
  f.ask()
  T.same(f.got, { { "fail", "connect", false } })
  T.eq(#f.sockets, 0)
  local g = fixture()
  g.up = false
  g.ask()
  g.fire(askbridge.CONNECT)
  T.same(g.got, { { "fail", "connect", false } })
  g.sockets[1].done()
  T.eq(#g.sockets[1].lines, 0, "迟到的连接不再发")
end)

T.it("发出去以后没人接、没结果、掉线：说结果不明，不重发", function()
  local cases = {
    { "no-accept", function(f) f.fire(askbridge.ACCEPT) end },
    { "no-reply", function(f) f.line(msg()); f.fire(askbridge.REPLY) end },
    { "lost", function(f) f.sockets[1].on = false; f.fire(askbridge.CHECK) end },
  }
  for _, case in ipairs(cases) do
    local f = fixture()
    f.ask()
    case[2](f)
    T.same(f.got[#f.got], { "fail", case[1], true })
    T.eq(#f.sockets, 1, "只连过一次")
    T.eq(#f.sockets[1].lines, 1, "只发过一次")
  end
end)

T.it("那边明说没成：带它的原因，结果是确定的", function()
  for _, code in ipairs({ "not-ready", "no-chat", "no-session", "busy", "failed", "timeout" }) do
    local f = fixture()
    f.ask()
    f.line({ v = 1, type = "error", id = "q1", code = code })
    T.same(f.got, { { "fail", code, false } })
  end
  local f = fixture()
  f.ask()
  f.line({ v = 1, type = "error", code = "invalid" })
  T.same(f.got, { { "fail", "invalid", false } })
end)

T.it("取消：写一行 cancel，过一会儿断开，之后的回包和计时器都不再回调", function()
  local f = fixture()
  local h = f.ask()
  f.line(msg())
  h.cancel()
  h.cancel()
  T.eq(#f.sockets[1].lines, 2)
  T.same(hs.json.decode((f.sockets[1].lines[2]:gsub("\n$", ""))), { v = 1, type = "cancel", id = "q1" })
  f.line(msg({ type = "reply", text = "迟到" }))
  T.same(f.got, { { "accepted", "s1" } })
  f.fire(askbridge.LINGER)
  T.eq(f.sockets[1].closed, true)
  local g = fixture()
  g.up = false
  g.ask().cancel()
  g.sockets[1].done()
  T.eq(#g.sockets[1].lines, 0, "还没连上就取消：什么都不发")
  T.same(g.got, {})
end)

T.it("插件停下：还在等的问话算断了，答过的不再回调", function()
  local f = fixture()
  f.ask()
  f.client.stop()
  f.client.stop()
  T.same(f.got, { { "fail", "lost", true } })
end)

T.done()
