-- 报歌名（桌面互动第五批乙4，只做气泡）：启动器播放器那套「正在放」（服务 player.refresh）读得到歌名时，
-- 鼠标停在她身上 →「♪ 歌名 — 歌手」气泡（不出声，4 秒，点一下收）；换歌时她不主动说。
-- 读「正在放」要起 osascript，所以只在「音乐」或网易云音乐开着时 60 秒读一次；在放才请夏目核心看悬停（watchHover），不放就不看。
-- 打游戏时不读。聊天的「此刻」经服务 nowPlaying() 拿缓存的歌名（只在你找她聊天时）。
--
-- 音乐反应（#171 第 5 组 v1，11-30）：放歌时她轻轻点一下头、歪一下头或轻点两下脚尖（反馈表「音乐」→ 点头 / 歪头 / 脚尖轻点，不连着同一个），
--   拖到窗沿上坐稳时改成晃一下脚（坐沿晃脚，不起身，PRO-667）。不出声、不碰音量和播放。
--   Apple Music：听系统分发通知 com.apple.Music.playerInfo（Player State = Playing / Paused / Stopped），开始、恢复、切歌当场知道；
--   网易云音乐没有通知：照旧 60 秒读一次，只看「在不在放」，从不放变成在放算一次开始（开机、游戏结束、改设置后的第一次读只记底，不算）。
--   开始、恢复、切歌在 MERGE 秒内合成一次（停在最后一首上）；暂停、停止当场收掉没做的那次。同一首 REPEAT 秒内只反应一次：
--   做成了记，被丢掉的（门关着、在忙、坐着做不了）也记，当作已经反应过——门开以后同一首的 Playing 再来一遍不补点头（#241 验收）。
--   做不做走 D.act("music", "music")：开会、勿扰、游戏、录音（在用）、全屏、安静的应用……都不动，act.lua 另有同一种 1 分钟一次。
--   事件来的那一刻门就关着（游戏、录音……）直接丢，不排队；等着合并的那次遇上游戏、勿扰、开会、专注开始也丢，恢复后不补。
--   她在说话、在走、被拎着时不动。坐着时不走反馈表（那条路会把她叫起来）；只有拖到窗沿坐稳的能晃脚，她自己坐下的扶边坐照旧不动。
--   去敏：歌名、歌手、专辑只留在内存里给悬停气泡和聊天用；判断「同一首」只记一个散列数，日志只写来源和原因。
local Mu = {}
local U = require("core.util")

Mu.EVERY = 60
Mu.APPS = { "com.apple.Music", "com.netease.163music" }
Mu.NOTE = "com.apple.Music.playerInfo"
Mu.MERGE = 3                 -- 开始、恢复、切歌合并的窗口（秒）
Mu.REPEAT = 600              -- 同一首至少隔这么久才再反应（秒）
Mu.SEAT_MOVE = "坐沿晃脚"    -- 坐在窗沿上时做的那一个

-- 一首歌的记号：不留原文，只留散列数（djb2，够分辨「是不是同一首」）
function Mu.key(info)
  if type(info) ~= "table" then return nil end
  local raw = info.PersistentID or info["Persistent ID"]
  raw = raw ~= nil and ("id:" .. tostring(raw))
    or (type(info.Name) == "string" and info.Name ~= "" and ("t:" .. info.Name .. "\0" .. tostring(info.Artist or "")))
  if not raw then return nil end
  local h = 5381
  for i = 1, #raw do h = (h * 33 + raw:byte(i)) % 4294967296 end
  return "h" .. h
end

-- 通知里的播放状态：只认 Playing 是在放，缺字段当停了
function Mu.state(info)
  local s = type(info) == "table" and info["Player State"]
  if s == "Playing" then return "playing" end
  if s == "Paused" then return "paused" end
  return "stopped"
end

function Mu.start(D)
  local L, C, F = D.L, D.ctx, D.flags
  local cur = nil                      -- { title, artist }，在放才有
  local curFromNote = false            -- cur 是 Apple Music 通知给的（暂停通知来了就清掉）
  local lastTarget = nil               -- 上次轮询读到控的是哪家（music / netease / video …）

  local function setCur(v)
    local playing = v and v.playing and v.title and not v.video
    cur = playing and { title = v.title, artist = v.artist } or nil
    curFromNote = false
    local N = C.use("natsume")
    if N and N.watchHover then N.watchHover("music", cur ~= nil and D.cfg.nowPlaying ~= false) end
  end

  -- ---------------------------------------------------------------- 音乐反应
  local stamp = {}                     -- 记号 → 上次反应的时间
  local pending = nil                  -- 正在等合并的那次：{ key, src, timer }
  local neteaseWas = nil               -- 网易云音乐上次读到在不在放（nil = 还没记底）
  local function note(f) D.log("music", f) end   -- 只写 src / skip，不写歌

  -- 被丢掉的这首：记成反应过（只记散列），REPEAT 秒内同一首再来也不补
  local function seen(key) if key then stamp[key] = D.now() end end

  -- 收掉等合并的那次；被门拦下（游戏、勿扰、开会……）的记成反应过，暂停的不记（没错过什么）
  local function cancel(why, mark)
    if not pending then return end
    if pending.timer then pending.timer:stop(); C.drop(pending.timer) end
    if mark then seen(pending.key) end
    note({ src = pending.src, skip = why })
    pending = nil
  end

  -- 现在门开不开（事件来的那一刻问一次；分发通知不常来，现取 D.status 不贵）
  local function shut()
    if F.game then return "游戏" end
    local ok, why = D.gate:check("act", D.now(), D.status(), "music")
    if ok ~= true then return why or "在用" end
    return nil
  end

  local function fire()
    local p = pending
    pending = nil
    if not p then return end
    local last = stamp[p.key]
    if last and D.now() - last < Mu.REPEAT then return note({ src = p.src, skip = "同一首" }) end
    seen(p.key)                                              -- 这首轮到过了：做成、被拦下都算，之后不补
    if F.game then return note({ src = p.src, skip = "游戏" }) end
    local N = C.use("natsume")
    if N and N.calm and not N.calm() then return note({ src = p.src, skip = "在忙" }) end
    if N and N.sitting and N.sitting() then
      D.act("music", Mu.SEAT_MOVE, function(n) return n.seatReact ~= nil and n.seatReact(Mu.SEAT_MOVE) end)
      return
    end
    D.act("music", "music")
  end

  -- 开始 / 恢复 / 切歌：门关着就丢；MERGE 秒内再来只换成最新那首，到点做一次
  local function playing(src, key)
    local why = shut()
    if why then cancel(why, true); seen(key); return note({ src = src, skip = why }) end
    if pending then pending.key, pending.src = key, src; return end
    pending = { key = key, src = src }
    pending.timer = C.after(Mu.MERGE, fire)
  end

  local function onNote(_, _, info)
    if Mu.state(info) ~= "playing" then
      if pending and pending.src == "music" then cancel("暂停") end
      if curFromNote or lastTarget == "music" then setCur(nil) end   -- 轮询给的 Apple Music 歌名也清掉，暂停后悬停不再报
      return
    end
    if D.cfg.nowPlaying ~= false and not F.game and type(info.Name) == "string" and info.Name ~= "" then
      setCur({ playing = true, title = info.Name, artist = info.Artist })
      curFromNote = true
    end
    playing("music", Mu.key(info) or "music")
  end
  if hs.distributednotifications then
    C.keep(hs.distributednotifications.new(onNote, Mu.NOTE):start())
  end

  -- 网易云音乐：轮询读到的「在不在放」，从不放到在放算一次开始；第一次读只记底
  local function neteaseSeen(v)
    local on = (v and v.target == "netease" and v.playing == true) or false
    local was = neteaseWas
    neteaseWas = on
    if was == nil then return end
    if on and not was then playing("netease", "netease")
    elseif not on and was and pending and pending.src == "netease" then cancel("暂停") end
  end

  local function look()
    if D.cfg.nowPlaying == false or F.game then neteaseWas = nil; return setCur(nil) end
    local any = false
    for _, id in ipairs(Mu.APPS) do if U.running(id) then any = true end end
    if not any then neteaseWas = false; return setCur(nil) end
    local P = C.use("player")
    if P and P.refresh then P.refresh(function(v) lastTarget = v and v.target; setCur(v); neteaseSeen(v) end) end
  end
  Mu.look = look

  C.on("natsume.hover", function(on)
    if not (on and cur) or D.cfg.nowPlaying == false then return end
    if F.game or F.meeting or F.focus or F.locked then return end
    local N = C.use("natsume")
    if not (N and N.calm and N.calm()) then return end      -- 她在说话、在走：不打断
    if N.skipWhileEdge and N.skipWhileEdge("音乐反馈") then return end
    local text = L.songLine(cur)
    if not text then return end
    N.hush(text)
    N.say(text, { hold = 4000 })
    if N.claimClick then N.claimClick(4, function() N.clearBubble() end) end
  end)

  C.keep(hs.timer.doEvery(Mu.EVERY, look))
  C.after(5, look)
  D.on("game", function(on)
    if on then cancel("游戏", true); neteaseWas = nil; setCur(nil) else look() end
  end)
  -- 勿扰、开会、专注开始：等合并的那次也丢掉（不然 3 秒里进出一次勿扰，到点照样点头）
  D.on("focus", function(on) if on then cancel("勿扰", true) end end)
  D.on("meeting", function(on) if on then cancel("开会", true) end end)
  D.on("study", function(on) if on then cancel("专注", true) end end)
  C.on("settings.changed", function(k) if k == nil or k == "desktop.nowPlaying" then neteaseWas = nil; look() end end)

  function Mu.now() if D.cfg.nowPlaying == false then return nil end; return cur end
  Mu.test = {
    set = function(t, a) setCur(t and { playing = true, title = t, artist = a } or nil) end,
    note = function(info) onNote(Mu.NOTE, nil, info) end,                     -- 假装 Apple Music 发了一条 playerInfo
    netease = function(on) neteaseSeen({ target = "netease", playing = on }) end,   -- 假装轮询读到网易云音乐在不在放
  }
  return Mu
end

return Mu
