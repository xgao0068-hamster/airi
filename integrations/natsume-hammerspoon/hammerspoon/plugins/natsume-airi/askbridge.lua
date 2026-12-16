-- NatsumeAIRI 问话桥的客户端（PRO-855）：把一句问话经本机 Unix 套接字交给 NatsumeAIRI，一问一条连接，一行一条 JSON。
-- 发：{"v":1,"type":"ask","id":"…","session":"…（追问才带）","text":"…"}，取消发 {"v":1,"type":"cancel","id":"…"}
-- 收：{"v":1,"type":"accepted","id":"…","session":"…"}，然后一条 reply（带 text）或一条 error（带 code）。
-- 一问只回调一次结果。自己不重发，也不换别的服务发；重试由用户按回车，结果不明的沿用同一个 id（NatsumeAIRI 那边按 id 去重）。
local B = {}

B.CONNECT = 2          -- 秒：这么久没连上（hs.socket 没有连接失败的回调）
B.ACCEPT = 8           -- 秒：发出去以后这么久没说接了
B.REPLY = 120          -- 秒：接了以后这么久没结果（NatsumeAIRI 自己 100 秒先超时）
B.CHECK = 0.5          -- 秒：多久看一次连接断没断（hs.socket 没有断开回调）
B.LINGER = 1           -- 秒：取消那一行写出去以后再断开
B.MAX_LINE = 128 * 1024
B.MAX_ID = 128

-- 发出去了、不知道那边做没做完的几种：重试要用同一个 id
local UNKNOWN = { ["no-accept"] = true, lost = true, ["no-reply"] = true }

local function word(v) return type(v) == "string" and v ~= "" and #v <= B.MAX_ID end

-- deps: path()（nil 或空 = 关）、exists(路径)、socket(读回调)、decode、encode、after(秒, fn)、every(秒, fn)、
--       uuid()、disable()、log(文字)。after / every 返回带 stop 的对象。
function B.new(deps)
  local C = {}
  local live = {}       -- 还没结果的问话 → 让它失败的函数

  function C.enabled()
    local p = deps.path()
    return type(p) == "string" and p ~= ""
  end
  C.newId = deps.uuid
  C.disable = deps.disable

  -- req = { id, session, text }；on = { accepted(session), reply(text), fail(code, unknown) }。返回 { cancel() }
  function C.ask(req, on)
    local sock, done, sent, session = nil, false, false, req.session
    local timers = {}

    local function stopTimer(name)
      if timers[name] then timers[name]:stop(); timers[name] = nil end
    end
    local function finish()
      done = true
      live[req] = nil
      for name in pairs(timers) do stopTimer(name) end
    end
    local function close()
      local s = sock
      sock = nil
      if s then s:disconnect() end
    end
    local function fail(code)
      if done then return end
      finish()
      close()
      deps.log("问话没成：" .. code)
      on.fail(code, sent and UNKNOWN[code] == true)
    end

    local function receive(line)
      line = line:gsub("\r?\n$", "")
      local ok, m = false, nil
      if #line <= B.MAX_LINE then ok, m = pcall(deps.decode, line) end
      if not ok or type(m) ~= "table" or m.v ~= 1 then return deps.log("丢掉一条：不认识") end
      -- 这条连接上只有这一问：没带 id 的 error 是那边没读懂发过去的那行
      if m.id ~= req.id and not (m.type == "error" and m.id == nil) then return deps.log("丢掉一条：请求对不上") end
      if m.type == "error" then
        return fail(word(m.code) and m.code or "failed")
      end
      if not word(m.session) or (session and m.session ~= session) then return deps.log("丢掉一条：会话对不上") end
      if m.type == "accepted" then
        session = m.session
        stopTimer("accept")
        if not timers.reply then timers.reply = deps.after(B.REPLY, function() fail("no-reply") end) end
        if on.accepted then on.accepted(session) end
      elseif m.type == "reply" and session and type(m.text) == "string" and m.text ~= "" then
        finish()
        close()
        on.reply(m.text)
      else
        deps.log("丢掉一条：类型不认识")
      end
    end

    local function start()
      local path = deps.path()
      if not C.enabled() or not deps.exists(path) then return fail("connect") end
      local mine
      mine = deps.socket(function(data)
        if done or mine ~= sock or not data then return end
        receive(data)
        if not done and mine == sock then mine:read("\n") end
      end)
      if not mine then return fail("connect") end
      sock = mine
      timers.connect = deps.after(B.CONNECT, function() fail("connect") end)
      mine:connect(path, function()
        if done or mine ~= sock then return end
        stopTimer("connect")
        sent = true
        mine:write(deps.encode({ v = 1, type = "ask", id = req.id, session = req.session, text = req.text }) .. "\n")
        mine:read("\n")
        timers.accept = deps.after(B.ACCEPT, function() fail("no-accept") end)
        timers.check = deps.every(B.CHECK, function()
          if not mine:connected() then fail("lost") end
        end)
      end)
    end

    live[req] = fail
    start()

    return {
      cancel = function()
        if done then return end
        finish()
        local s = sock
        if not (s and sent) then return close() end
        sock = nil
        s:write(deps.encode({ v = 1, type = "cancel", id = req.id }) .. "\n")
        deps.after(B.LINGER, function() s:disconnect() end)
      end,
    }
  end

  -- 插件停下：还在等的问话都算断了
  function C.stop()
    local waiting = {}
    for _, fail in pairs(live) do waiting[#waiting + 1] = fail end
    for _, fail in ipairs(waiting) do fail("lost") end
  end

  return C
end

return B
