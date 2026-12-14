-- 注意到你的状态（11-07 用户选定）：接线。怎么判断在 notice.lua（纯逻辑），台词在 lines.lua 的 notice.*，出声照 gate / say 的闸门。
--   很晚还连着用   init.lua 的 10 秒一跳（idle）算连续在用多久；过了半夜够 noticeLate 小时说一句，每晚一次
--   连着报错       zsh-hook.zsh 写 ~/Library/Caches/zhimo-natsume/fail.log（退出码、命令第一个词、tty），这里读新加的行；
--                  拿不到退出码的（不是 zsh 的命令行、IDE 里的编译）不做，不读屏幕
--   打字节奏       一个 keyDown 的 eventtap，回调里只数「按了一下、是不是删除键、隔了多久」，不留键码、不留字
--   聊天里的语气   总线 chat.said(你说的话)：按词表认一类，只记 { 哪天, 哪一类 }（本机状态 chatMood），话本身不留
-- 日志（desktop.log 的 notice）只记：哪个信号、触发了没、原因或台词键。催睡 / 久坐刚说过的不说（say.lua 发的 said）。
-- 自测：core.get("natsume-desktop").test.notice.*（init.lua 文末）
local No = {}

No.FAIL = os.getenv("HOME") .. "/Library/Caches/zhimo-natsume/fail.log"

function No.start(D)
  local L, C, F, cfg = D.L, D.ctx, D.flags, D.cfg
  local N = require("plugins.natsume-desktop.notice")
  local fails, typing = N.newFails(), N.newTyping()
  local runStart, said, greetAt = nil, {}, nil
  local stuckNow, lateTry, careTry = false, 0, 0

  local function on(sub)
    if cfg.notice == false then return false end
    local v = cfg[sub]
    if type(v) == "number" then return v > 0 end
    return v ~= false
  end
  local function note(signal, hit, why) D.log("notice", { signal = signal, hit = hit, why = why }) end

  D.on("said", function(kind)
    said[kind] = D.now()
    if kind == "greet" then greetAt = D.now() end
  end)

  local function crowded(signal)
    local k = N.crowded(said, D.now())
    if k then note(signal, false, "刚说过 " .. k) end
    return k
  end

  -- ---------------------------------------------------------------- 很晚还连着用
  local function checkLate(idle, force)
    if not on("noticeLate") or idle >= 60 or F.locked then return end
    if D.now() < lateTry then return end
    local night = L.dayKey(D.now(), 12)
    if C.state("lateNight") == night then return end
    local t = os.date("*t", D.now())
    local run = runStart and (D.now() - runStart) or 0
    local which = N.late({ min = force and 0 or (t.hour * 60 + t.min), run = run, hours = cfg.noticeLate, stuck = stuckNow and on("noticeTyping") })
    if not which then return end
    lateTry = D.now() + 5 * 60
    if crowded(which) then return end
    local text = which == "late" and L.T("notice.late", { ["时间"] = L.hm(D.now()), ["duration"] = L.duration(run) })
      or L.T("notice.lateStuck", { ["时间"] = L.hm(D.now()) })
    note(which, true, "notice." .. which)
    D.say(which, nil, text, { wait = 30, done = function(ok) if ok then C.state("lateNight", night) end end })
  end

  -- ---------------------------------------------------------------- 聊天里的语气
  local CARE_GAP = 2 * 86400       -- 关心过以后两天里不再关心（你天天说累也不天天问）
  local function careRecently() local a = C.state("careAt"); return type(a) == "number" and D.now() - a < CARE_GAP end
  local function cared(rec)
    rec.done = true
    C.state("chatMood", rec)
    C.state("careAt", D.now())
  end

  C.on("chat.said", function(text)
    if not on("noticeChat") then return end
    local kind = N.mood(text)
    D.log("notice", { signal = "chat", hit = kind ~= nil, kind = kind })   -- 不记原话
    if not kind then return end
    C.state("chatMood", { day = L.dayKey(D.now(), 4), kind = kind, t = D.now() })
  end)

  -- 第二天打过招呼 20 分钟以后、你停手的时候（停了 30 秒到 5 分钟），关心一句
  local function checkCare(idle, force)
    if not on("noticeChat") then return end
    local rec = C.state("chatMood")
    if type(rec) ~= "table" then return end
    local key, when = N.careDue(rec, L.dayKey(D.now(), 4))
    if not key then return end
    if not force then
      if D.now() < careTry or idle < 30 or idle >= 300 or careRecently() then return end
      if cfg.greet ~= false and C.state("greetDay") ~= L.dayKey(D.now(), 4) then return end    -- 今天还没打招呼
      if greetAt and D.now() - greetAt < 20 * 60 then return end
    end
    careTry = D.now() + 10 * 60
    if crowded("care") then return end
    note("care", true, key)
    D.say("care", nil, L.T(key, { ["whichDay"] = when }), { done = function(ok) if ok then cared(rec) end end })
  end

  -- 当天说过累 / 烦、过了半小时打字又像卡住了
  local function checkRough()
    if not (on("noticeChat") and on("noticeTyping")) then return end
    local rec = C.state("chatMood")
    if not N.roughDue(rec, L.dayKey(D.now(), 4), D.now(), stuckNow) or careRecently() then return end
    if D.now() < careTry then return end
    careTry = D.now() + 10 * 60
    if crowded("rough") then return end
    note("rough", true, "notice.rough")
    D.say("rough", nil, L.T("notice.rough"), { done = function(ok) if ok then cared(rec) end end })
  end

  -- ---------------------------------------------------------------- 打字节奏（只数数）
  local E = hs.eventtap.event
  local AUTO = E.properties and E.properties.keyboardEventAutorepeat
  local tap = C.keep(hs.eventtap.new({ E.types.keyDown }, function(e)
    if F.game then return false end                                -- 打游戏按的键不算打字
    if AUTO and e:getProperty(AUTO) ~= 0 then return false end     -- 按住不放的连发不算
    local f = e:getFlags()
    if f.cmd or f.ctrl then return false end                       -- 快捷键不算打字
    local kc = e:getKeyCode()
    N.key(typing, os.time(), kc == 51 or kc == 117)                -- 51 删除、117 向前删除；键码用完就丢
    return false
  end))
  local function apply()
    local want = on("noticeTyping")
    if want and not tap:isEnabled() then tap:start()
    elseif not want and tap:isEnabled() then tap:stop(); typing = N.newTyping(); stuckNow = false end
  end
  apply()
  C.on("settings.changed", function(k) if k == nil or tostring(k):find("^desktop%.notice") then apply() end end)

  local function evalTyping()
    if not on("noticeTyping") then stuckNow = false; return end
    local s = N.typingEval(typing, os.time())
    if s ~= stuckNow then note("typing", s) end                    -- 只记变了：像卡住了 / 不像了（不记数字以外的东西，数字也不记）
    stuckNow = s
  end

  -- ---------------------------------------------------------------- 连着报错
  local function onFail(e)
    if type(e) ~= "table" or not on("noticeErrors") then return end
    local info, why = N.failStep(fails, e, D.now(), { need = cfg.noticeErrors, stuck = stuckNow and on("noticeTyping") })
    if not info then
      if e.ev == "fail" then note("errors", false, why) end
      return
    end
    if crowded("stuck") then return end
    note("errors", true, "notice.stuck")
    D.say("stuck", nil, L.T("notice.stuck"), { claim = 10, onClick = function()
      local A = C.use("ask")
      if A and A.ask then A.ask(N.failPrompt(info), "命令行连着报错") end
    end, done = function(ok) if ok then N.failAsked(fails, info.tty, D.now()) end end })
  end
  local readNew = require("plugins.natsume-desktop.tail").new(No.FAIL, onFail)
  C.keep(hs.pathwatcher.new(No.FAIL:match("^(.*)/"), function(paths)
    for _, p in ipairs(paths) do if p:match("/fail%.log$") then return readNew() end end
  end):start())

  -- ---------------------------------------------------------------- 10 秒一跳
  D.on("tick", function(idle)
    runStart = N.runStep(runStart, D.now(), idle, F.locked)
    if cfg.notice == false then return end
    evalTyping()
    checkLate(idle)
    checkRough()
    checkCare(idle)
  end)

  No.test = {
    -- late(小时)：假装已经连着用了这么久，不管现在几点照「很晚」算
    late = function(h) runStart = D.now() - (h or 2) * 3600 - 60; lateTry = 0; C.state("lateNight", nil); checkLate(0, true) end,
    -- fail(次数, 命令, 退出码)：往同一个假窗口喂这么多行失败
    fail = function(n, cmd, code)
      fails = N.newFails()
      for _ = 1, n or 3 do onFail({ ev = "fail", cmd = cmd or "make", code = code or 2, tty = "test", t = D.now() }) end
    end,
    chat = function(text) C.emit("chat.said", text) end,           -- 走一遍总线（和聊天插件发的一样）
    -- care(类别, 几天前)：假装那天聊天说过，马上看该不该关心
    care = function(kind, ago)
      C.state("careAt", nil)
      C.state("chatMood", { day = L.dayKey(D.now() - (ago or 1) * 86400, 4), kind = kind or "tired", t = D.now() - (ago or 1) * 86400 })
      careTry = 0; checkCare(60, true)
    end,
    -- stuck()：往最近 10 分钟里塞「又打又删」的数（每分钟 30 下、删 12 下），再算一次
    stuck = function()
      local m = math.floor(os.time() / 60)
      for i = 0, 9 do typing.buckets[m - i] = { k = 30, d = 12, p = 0 } end
      evalTyping()
      return stuckNow
    end,
    rough = function(kind)
      C.state("careAt", nil)
      C.state("chatMood", { day = L.dayKey(D.now(), 4), kind = kind or "tired", t = D.now() - 3600 })
      careTry = 0; No.test.stuck(); checkRough()
    end,
    status = function()
      local _, s = N.typingEval(typing, os.time())
      local rec = C.state("chatMood")
      return { run = runStart and math.floor(D.now() - runStart) or nil, stuck = stuckNow, typing = s, base = typing.base,
        tap = tap:isEnabled(), mood = type(rec) == "table" and { day = rec.day, kind = rec.kind, done = rec.done } or nil }
    end,
  }
  return No
end

return No
