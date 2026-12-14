-- 打游戏（用户 11-02 定的底线「不要影响我打游戏」）：osu! 这类游戏在前台的整段时间里（选歌、结算也算），
-- 她不出气泡、不发通知、不出声、不动、不联网。游戏表和判断在 gate.lua（G.GAMES、G.isGame）。
-- 前台变了（hs.application.watcher activated）就重新判断；进出时总线发 desktop.game(on) 和 desktop.quiet：
-- 走动（roam）整个停、夏目核心不托腮、提醒事项攒着；这边被「游戏」拦下的话由 say.lua 攒进 D.backlog，
-- 切出去 2 秒后按优先级补说（日程、电量 10% 先），过期的丢掉；补说之间隔 6 秒，免得气泡互相顶掉。
-- 一口气最多连说 MAX 句，没轮到的留在队列里，歇 REST 秒再补下一批：每条有效的都补一次（#160 #162，以前超过 2 句的当场丢掉）。
-- 补到一半又切回游戏：没说的留着，下次切出来再补，每条只补一次（#160）。
-- 聊天卡开着等过 1 分钟的也攒在这里（say.lua，#223）：卡开着时不补（10 秒一跳也不起），关卡（chat.closed）2 秒后补。
-- 聊天卡攒下的（b.why == "chat"）不占一批的 MAX 句：关卡后约 GAP 秒一条放完，不歇 REST（三场同时到点时第三场别等 30 多秒、过期）。
-- 补报只出话、不带动作（#171）：攒下时记着的动作（b.pose）补报时不用，过时的动作不补演；当场说的照旧带动作。
local Ga = {}

Ga.MAX, Ga.REST = 2, 30
Ga.GAP = require("plugins.natsume-desktop.say").GAP   -- 补报之间隔多久：和 say.lua 两句之间的间隔是同一个数（#223），补报不会再多等一轮
Ga.STUCK = 70   -- 一条交给 say 以后这么久还没回话（说了 / 不说了）就不等了，接着排下一条（say 最多等 60 秒 + 现读 5 秒）

function Ga.start(D)
  local C, F = D.ctx, D.flags
  local cur = nil                                          -- 现在前台的那个游戏（切出去时知道是从哪个出来的）
  D.backlog = {}

  local function front()
    local app = hs.application.frontmostApplication()
    local bid = app and app:bundleID()
    return D.G.isGame(bid, D.category(bid)), bid
  end

  -- 补说（#160）：挑中的几条留在 D.backlog 里，一条条到点才摘下来说；中途又切回游戏（或微信、专注、安静的应用）就停下，
  -- 没说的留着，下次切出来再补。正在补的时候再调 flush（10 秒一跳、切走微信 / 安静的应用都会调）不另起一串，每条只说一次。
  local run = nil                                          -- 正在补的这一串（nil = 没在补）
  local restUntil = 0                                      -- 刚连说完一批：这之前不起下一批（10 秒一跳也会调 flush）
  -- 现在不补的原因（nil = 可以补）：进日志，查补报为什么没出来（#258 第 5 步）
  local function quiet()
    if F.game then return "游戏" end
    if F.wechat then return "微信" end
    if F.studying then return "专注" end
    if F.appQuiet then return "应用" end
    local c = C.use("chat")                                -- 聊天卡开着：先不补，关上再补（#223）
    if c and c.visible and c.visible() then return "聊天" end
    return nil
  end
  -- 有攒着的话却补不了（安静、正在补、刚歇着）：记一行 backlog {wait = 原因}。同一个原因只记一次（10 秒一跳也会调 flush），
  -- 起了一批以后清掉。#258 第 5 步：点「完成」后连 backlog 那行都没有，以前查不到是哪一条挡着
  local held = nil
  local function holdLog(why)
    if held == why or #D.backlog == 0 then return end
    held = why
    D.log("backlog", { wait = why, n = #D.backlog })
  end
  local function take(b)                                   -- 从队列里摘下这条；已经不在了（日历刷新拿掉了）返回 false
    for i = #D.backlog, 1, -1 do if D.backlog[i] == b then table.remove(D.backlog, i); return true end end
    return false
  end

  local function flush()
    local q = quiet()
    if q then return holdLog(q) end                        -- 还在游戏里 / 微信前台 / 专注 / 安静的应用 / 聊天卡开着：等全结束
    if run then return holdLog("在补") end
    if D.now() < restUntil then return holdLog("歇着") end
    held = nil
    local all = D.G.pickBacklog(D.backlog, D.now(), #D.backlog)   -- 过期的丢掉，其余按先后排好（日程、电量 10% 在前）
    for i = #D.backlog, 1, -1 do D.backlog[i] = nil end   -- 都放回去，说出口才摘（同一张表：osu.lua、calendar.lua 拿着它）
    for i, b in ipairs(all) do D.backlog[i] = b end
    local list = {}
    local n = 0                                           -- 这一批：聊天卡攒下的都放进来，别的最多 MAX 句；后面的留着等下一批
    for _, b in ipairs(all) do
      if b.why == "chat" then list[#list + 1] = b
      elseif n < Ga.MAX then n = n + 1; list[#list + 1] = b end
    end
    D.log("backlog", { n = #list, left = #all - #list })
    if #list == 0 then return end
    local my = {}
    run = my
    local function step(i, wait)
      C.after(wait, function()
        if run ~= my then return end
        local q = quiet()
        if q then run = nil; held = q; D.log("backlog", { stop = q }); return end   -- 又切回去了：停下，这条和后面的留着（记原因，#258 第 5 步）
        local b = list[i]
        local live = take(b) and (b.expire or math.huge) > D.now()   -- 等的这阵里过期了、被拿掉了的不说
        -- 下一条等这一条有了结果（说出来了 / 决定不说）再排，间隔从那一刻算：日程开口前要现读日历（最多 5 秒）、
        -- 碰上聊天卡还要等，按派出时刻排会把它的气泡顶掉，甚至后一条先说（Codex / 验收 7215352229）。
        -- 只接一次；说的时候出错、say 一直没回话，STUCK 秒后也接着排，不卡住整串
        local nexted, stuck = false, nil
        local function nxt(spoke)
          if nexted then return end
          nexted = true
          if stuck then stuck:stop(); C.drop(stuck); stuck = nil end
          if run ~= my then return end                     -- 这一串已经停了（又切回游戏）或换了新的一串
          if list[i + 1] then step(i + 1, spoke and Ga.GAP or 0)
          else
            run = nil
            if #D.backlog > 0 then                         -- 还有没轮到的：歇一会儿再补下一批
              restUntil = D.now() + Ga.REST
              C.after(Ga.REST, flush)
            end
          end
        end
        if not live then return nxt(false) end
        local o = b.opts or {}
        local done = o.done
        -- 包一层：不改原来的 opts（日历刷新、osu.lua 还拿着它）；say 又攒回去时沿用原来的过期时间，不续命
        local mine = setmetatable({ expire = o.expire or b.expire, done = function(ok, why)
          if done then done(ok, why) end
          nxt(ok == true)
        end }, { __index = o })
        stuck = C.after(Ga.STUCK, function() stuck = nil; nxt(true) end)
        -- 动作传 nil（#171 共用验收「恢复时不补播已过时的动作」）：补报只出话（气泡，设置开了照常念），不补反应、不补动作。
        -- 下载完成、插电这些动作是当时那一刻的回应，打完游戏 / 关了聊天卡才补演就过时了；话照常补。当场说的不走这里，动作照旧
        local okSay, err = pcall(D.say, b.kind, nil, b.text, mine)
        if not okSay then D.log("error", { where = "补说", err = tostring(err) }); nxt(false) end
      end)
    end
    step(1, 2)
  end

  D.flushBacklog = flush
  C.on("chat.closed", function() C.after(2, flush) end)   -- 关卡后补说（#223）；正在补、刚歇着的照旧由 flush 自己挡

  local function update()
    local on, bid = front()
    if on == F.game then return end
    F.game = on
    if on then restUntil = 0 end                           -- 又进游戏：下次切出来马上补，不接着歇
    local prev = cur
    cur = on and bid or nil
    D.log("game", { on = on, app = bid })
    C.emit("desktop.game", on)
    D.emit("game", on)
    if not on then
      local osu = D.w and D.w.osu                          -- 切出 osu!：先交给 watch/osu.lua（收工小结、手腕），它整理完再调 flush
      if osu and osu.leaving and osu.owns(prev) then osu.leaving(flush) else flush() end
    end
  end
  Ga.update = update

  C.keep(hs.application.watcher.new(function(_, ev)
    if ev == hs.application.watcher.activated or ev == hs.application.watcher.terminated then update() end
  end):start())
  F.game = false
  update()

  Ga.test = { set = function(on) F.game = not on; local f = front; front = function() return on, "test" end; update(); front = f end }
  return Ga
end

return Ga
