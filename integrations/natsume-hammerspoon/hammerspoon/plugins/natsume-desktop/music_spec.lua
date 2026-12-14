-- 音乐反应（#171 第 5 组 v1，watch/music.lua）：Apple Music 分发通知、网易云音乐轮询、3 秒合并、同一首 10 分钟、
-- 游戏 / 录音 / 开会 / 勿扰不动也不补、日志里没有歌名歌手专辑。跑：sh test/run.sh music
local T = dofile((debug.getinfo(1, "S").source:match("^@(.*/)") or "./") .. "../../test/framework.lua")
local it, eq, ok = T.it, T.eq, T.ok

local G = require("plugins.natsume-desktop.gate")
local A = require("plugins.natsume-desktop.act")
local L = require("plugins.natsume-desktop.lines")
local MODULE = "plugins.natsume-desktop.watch.music"

local SONG_A = { ["Player State"] = "Playing", Name = "秘密の歌A", Artist = "歌手甲乙", Album = "专辑丙丁", PersistentID = 1111 }
local SONG_B = { ["Player State"] = "Playing", Name = "秘密の歌B", Artist = "歌手戊己", Album = "专辑庚辛", PersistentID = 2222 }
local SONG_C = { ["Player State"] = "Playing", Name = "秘密の歌C", Artist = "歌手壬癸", Album = "专辑子丑", PersistentID = 3333 }
local function paused(s) local t = {}; for k, v in pairs(s) do t[k] = v end; t["Player State"] = "Paused"; return t end
local SECRETS = { "秘密の歌A", "歌手甲乙", "专辑丙丁", "秘密の歌B", "歌手戊己", "专辑庚辛", "秘密の歌C", "歌手壬癸", "专辑子丑" }

-- 假 D：真 gate、真 act.lua；时间手动拨，ctx.after 的计时器跟着时间走；夏目只记 feedback 和坐着做的动作
local function setup(opts)
  opts = opts or {}
  package.loaded[MODULE] = nil
  local Mu = require(MODULE)
  local status = {}
  local D = { now_ = 100000, gate = G.new(3), logs = {}, fed = {}, seatMoves = {}, cfg = {}, L = L, flags = {}, subs = {} }
  D.now = function() return D.now_ end
  D.status = function() return status end
  D.log = function(ev, f) D.logs[#D.logs + 1] = { ev, f } end
  D.on = function(ev, fn) D.subs[ev] = D.subs[ev] or {}; table.insert(D.subs[ev], fn) end
  local timers, ctxLogs = {}, {}
  local N = { feedback = function(name) D.fed[#D.fed + 1] = name; return true end,
    calm = function() return not opts.busyPet end, sitting = function() return opts.sitting == true end,
    seatReact = function(name)
      if opts.cannotSeatReact then return false end
      D.seatMoves[#D.seatMoves + 1] = name; return true
    end,
    watchHover = function() end }
  local services = { natsume = N, player = opts.player }
  D.ctx = {
    keep = function(x) return x end,
    after = function(sec, fn)
      local t = { at = D.now_ + sec, fn = fn, live = true }
      function t:stop() self.live = false end
      timers[#timers + 1] = t
      return t
    end,
    drop = function() end,
    on = function() end,
    use = function(s) return services[s] end,
    log = function(ev, f) ctxLogs[#ctxLogs + 1] = { ev, f } end,
  }
  A.install(D, function(s) return services[s] end)
  local realAct = D.act
  D.actCalls = 0                                     -- 叫了几次 D.act（不管 act 的 1 分钟门放没放）
  D.act = function(...) D.actCalls = D.actCalls + 1; return realAct(...) end
  local note, noteName
  local realN = hs.distributednotifications
  hs.distributednotifications = { new = function(fn, name)
    note, noteName = fn, name
    return { start = function(self) return self end, stop = function(self) return self end }
  end }
  Mu.start(D)
  hs.distributednotifications = realN
  local E = { D = D, Mu = Mu, status = status, ctxLogs = ctxLogs, noteName = function() return noteName end }
  function E.tick(sec)                               -- 时间往前拨 sec 秒，到点的计时器照先后跑
    local target = D.now_ + sec
    while true do
      local best
      for _, t in ipairs(timers) do if t.live and t.at <= target and (not best or t.at < best.at) then best = t end end
      if not best then break end
      best.live = false
      D.now_ = math.max(D.now_, best.at)
      best.fn()
    end
    D.now_ = target
  end
  function E.send(info)
    ok(note ~= nil, "没订阅 Apple Music 的通知")
    note(noteName, nil, info)
  end
  function E.emit(ev, ...) for _, fn in ipairs(D.subs[ev] or {}) do fn(...) end end
  function E.game(on)
    D.flags.game = on; status.game = on or nil
    E.emit("game", on)
  end
  function E.flag(k, on)                             -- 勿扰 focus、开会 meeting：flags、门、总线一起变
    D.flags[k] = on; status[k] = on or nil
    E.emit(k, on)
  end
  return E
end

local function count(D) local n = 0; for _, f in ipairs(D.fed) do if f == "music" then n = n + 1 end end; return n end

T.section("Apple Music 通知 → 一次轻点头")

it("订阅的是 com.apple.Music.playerInfo；开始放 3 秒后点一次头（反馈名 music）", function()
  local E = setup()
  eq(E.noteName(), "com.apple.Music.playerInfo")
  E.send(SONG_A)
  eq(count(E.D), 0, "3 秒合并窗口里先不动")
  E.tick(3)
  eq(count(E.D), 1)
  eq(E.D.fed[1], "music")
end)

it("播放再切歌（相隔 1 秒）只反应一次", function()
  local E = setup()
  E.send(SONG_A); E.tick(1); E.send(SONG_B); E.tick(5)
  eq(count(E.D), 1)
  eq(E.D.actCalls, 1, "只叫了一次 D.act（不是靠 act 的 1 分钟门挡掉第二次）")
  E.tick(120)
  eq(count(E.D), 1, "合并后不再补第二次")
end)

it("3 秒内开始又暂停：这次收掉不做；之后再放照常反应", function()
  local E = setup()
  E.send(SONG_A); E.tick(1); E.send(paused(SONG_A)); E.tick(5)
  eq(count(E.D), 0, "暂停收住")
  E.send(SONG_B); E.tick(3)
  eq(count(E.D), 1)
end)

it("同一首 10 分钟内再放不反应（隔开 act 的 1 分钟门）；换一首照常；过了 10 分钟同一首又能反应", function()
  local E = setup()
  E.send(SONG_A); E.tick(3); eq(count(E.D), 1)
  E.tick(120); E.send(paused(SONG_A)); E.tick(60); E.send(SONG_A); E.tick(3)
  eq(count(E.D), 1, "同一首 10 分钟内恢复：不动")
  E.tick(60); E.send(SONG_B); E.tick(3)
  eq(count(E.D), 2, "换歌照常")
  E.D.now_ = E.D.now_ + 600
  E.send(SONG_A); E.tick(3)
  eq(count(E.D), 3, "过了 10 分钟")
end)

T.section("游戏、录音、开会、勿扰：不动，也不补")

it("游戏中切歌不反应，游戏结束后不补", function()
  local E = setup()
  E.game(true)
  E.send(SONG_A); E.tick(1); E.send(SONG_B); E.tick(5)
  eq(count(E.D), 0, "游戏中")
  E.game(false); E.tick(120)
  eq(count(E.D), 0, "游戏结束后不补")
  E.send(SONG_C); E.tick(3)
  eq(count(E.D), 1, "结束后切到没错过的一首照常")
end)

it("合并窗口里游戏开始：那次丢掉，游戏结束也不补", function()
  local E = setup()
  E.send(SONG_A); E.tick(1); E.game(true); E.tick(5)
  E.game(false); E.tick(120)
  eq(count(E.D), 0)
  E.send(SONG_B); E.tick(3)
  eq(count(E.D), 1, "之后的切歌照常（证明不是根本没反应）")
end)

it("游戏中切到 A → 游戏结束后 A 的 Playing 再来一遍，不点头（#241 验收）", function()
  local E = setup()
  E.game(true); E.send(SONG_A); E.tick(5)
  E.game(false); E.tick(120)
  E.send(SONG_A); E.tick(5)
  eq(count(E.D), 0, "同一首被丢过：当作反应过")
  E.send(SONG_B); E.tick(5)
  eq(count(E.D), 1, "换一首照常")
end)

it("勿扰、开会中切到 A → 门开以后 A 的 Playing 再来，不点头", function()
  for _, k in ipairs({ "focus", "meeting" }) do
    local E = setup()
    E.flag(k, true); E.send(SONG_A); E.tick(5)
    E.flag(k, false); E.tick(120)
    E.send(SONG_A); E.tick(5)
    eq(count(E.D), 0, k)
    E.send(SONG_B); E.tick(5)
    eq(count(E.D), 1, k .. " 换一首照常")
  end
end)

it("合并的 3 秒里进出一次勿扰 / 开会：那次取消，到点不点头", function()
  for _, k in ipairs({ "focus", "meeting" }) do
    local E = setup()
    E.send(SONG_A); E.tick(1)
    E.flag(k, true); E.tick(1); E.flag(k, false); E.tick(5)
    eq(count(E.D), 0, k)
    eq(E.D.actCalls, 0, k .. " 没叫 D.act")
  end
end)

it("录音（在用）、开会、勿扰时来的切歌直接丢，恢复后不补", function()
  for _, k in ipairs({ "busy", "meeting", "focus" }) do
    local E = setup()
    E.status[k] = true
    E.send(SONG_A); E.tick(5)
    E.status[k] = nil; E.tick(120)
    eq(count(E.D), 0, k)
    E.send(SONG_B); E.tick(3)
    eq(count(E.D), 1, k .. " 结束后的新切歌照常")
  end
end)

it("她在忙（说话、走、拎着）时不动，站着坐着都一样", function()
  local E = setup({ busyPet = true })
  E.send(SONG_A); E.tick(5)
  eq(count(E.D), 0, "在忙")
  E = setup({ busyPet = true, sitting = true })
  E.send(SONG_A); E.tick(5)
  eq(#E.D.seatMoves, 0, "坐着、在忙")
  E = setup()
  E.send(SONG_A); E.tick(5)
  eq(count(E.D), 1, "对照：闲着时会点")
end)

T.section("PRO-667 坐在窗沿上：晃一下脚，不叫起来")

it("坐稳时放歌：做一次「坐沿晃脚」，不走反馈（走反馈会起身）", function()
  local E = setup({ sitting = true })
  E.send(SONG_A)
  eq(#E.D.seatMoves, 0, "3 秒合并窗口里先不动")
  E.tick(3)
  eq(#E.D.seatMoves, 1)
  eq(E.D.seatMoves[1], "坐沿晃脚")
  eq(#E.D.fed, 0, "没叫 feedback")
end)

it("坐着时同一种 1 分钟一次、同一首 10 分钟一次照旧", function()
  local E = setup({ sitting = true })
  E.send(SONG_A); E.tick(3); eq(#E.D.seatMoves, 1)
  E.tick(10); E.send(SONG_B); E.tick(3)
  eq(#E.D.seatMoves, 1, "1 分钟内换歌：不动")
  E.tick(120); E.send(SONG_A); E.tick(3)
  eq(#E.D.seatMoves, 1, "同一首 10 分钟内：不动")
  E.send(SONG_C); E.tick(3)
  eq(#E.D.seatMoves, 2, "过了 1 分钟换一首照常")
end)

it("坐着时录音（在用）、开会、勿扰照旧挡住，过后不补", function()
  for _, k in ipairs({ "busy", "meeting", "focus" }) do
    local E = setup({ sitting = true })
    E.status[k] = true
    E.send(SONG_A); E.tick(5)
    E.status[k] = nil; E.tick(120)
    eq(#E.D.seatMoves, 0, k)
    E.send(SONG_B); E.tick(3)
    eq(#E.D.seatMoves, 1, k .. " 结束后的新切歌照常")
  end
end)

it("坐着但做不了晃脚（她自己坐下的扶边坐、还没坐稳）：不动、不叫起来", function()
  local E = setup({ sitting = true, cannotSeatReact = true })
  E.send(SONG_A); E.tick(5)
  eq(#E.D.seatMoves, 0)
  eq(#E.D.fed, 0, "没叫 feedback")
  eq(E.D.actAt.music, nil, "没做成不占这 1 分钟")
end)

T.section("网易云音乐：60 秒轮询，只看在不在放")

it("第一次读到只记底；从不放到在放反应一次；一直在放不再反应", function()
  local reads = {}
  local P = { refresh = function(cb) reads[#reads + 1] = cb end }
  local realA = hs.application.applicationsForBundleID
  hs.application.applicationsForBundleID = function(bid) return bid == "com.netease.163music" and { {} } or {} end
  local E = setup({ player = P })
  local function read(on) E.Mu.look(); reads[#reads](({ target = "netease", playing = on, title = on and "秘密の歌A" or nil })) end
  read(true)
  E.tick(5); eq(count(E.D), 0, "开机时已经在放：只记底")
  read(false); read(true); E.tick(3)
  eq(count(E.D), 1, "从不放到在放")
  E.tick(60); read(true); E.tick(3)
  eq(count(E.D), 1, "一直在放")
  hs.application.applicationsForBundleID = realA
end)

T.section("去敏")

it("日志里没有歌名、歌手、专辑（反应了、被拦下、暂停都算）", function()
  local E = setup()
  E.send(SONG_A); E.tick(3)
  E.game(true); E.send(SONG_B); E.tick(3); E.game(false)
  E.send(paused(SONG_B)); E.send(SONG_A); E.tick(3)
  local acted = false
  for _, l in ipairs(E.D.logs) do if l[1] == "act" and l[2].kind == "music" and l[2].feedback == "music" then acted = true end end
  ok(acted, "有一条音乐反应的日志")
  local text = T.show(E.D.logs) .. T.show(E.ctxLogs)
  for _, s in ipairs(SECRETS) do eq(text:find(s, 1, true), nil, "日志里出现了「" .. s .. "」") end
end)

it("同一首的记号不带原文；悬停气泡和聊天照旧拿得到歌名", function()
  local E = setup()
  local k = E.Mu.key(SONG_A)
  ok(type(k) == "string" and not k:find("秘密", 1, true), "记号不带歌名")
  eq(E.Mu.key({ Name = "秘密の歌A", Artist = "歌手甲乙" }) ~= nil, true, "没有 PersistentID 时用歌名歌手散列")
  E.send(SONG_A)
  local cur = E.Mu.now()
  eq(cur and cur.title, "秘密の歌A")
  E.send(paused(SONG_A))
  eq(E.Mu.now(), nil, "暂停后不算在放")
end)

it("轮询读到的 Apple Music 歌名：暂停通知来了也清掉，悬停不再报", function()
  local reads = {}
  local P = { refresh = function(cb) reads[#reads + 1] = cb end }
  local realA = hs.application.applicationsForBundleID
  hs.application.applicationsForBundleID = function(bid) return bid == "com.apple.Music" and { {} } or {} end
  local E = setup({ player = P })
  E.Mu.look(); reads[#reads]({ target = "music", playing = true, title = "秘密の歌A", artist = "歌手甲乙" })
  eq(E.Mu.now() and E.Mu.now().title, "秘密の歌A")
  E.send(paused(SONG_A))
  eq(E.Mu.now(), nil)
  hs.application.applicationsForBundleID = realA
end)

T.section("feedbackTable")

it("feedback-table.json 有「音乐」一行：feedback music → 点头 / 歪头 / 脚尖轻点，三个都启用了（PRO-667）", function()
  local t = hs.json.read(T.root .. "/plugins/natsume/feedback-table.json")
  local row = t and t["feedback"]["music"]
  ok(row, "没有「音乐」这一行")
  eq(row["trigger"].feedback, "music")
  eq(#row["actions"], 3)
  eq(row["actions"][1], "点头")
  eq(row["actions"][2], "歪头")
  eq(row["actions"][3], "脚尖轻点")
  local on = {}
  for _, k in ipairs(hs.json.read(T.root .. "/plugins/natsume/enabled.json")["actions"]) do on[k] = true end
  ok(on["点头"] and on["歪头"] and on["脚尖轻点"], "enabled.json「动作」里要有这三个")
  ok(on["坐沿晃脚"], "坐着时做的坐沿晃脚也要启用")
end)

T.done()
